//
//  GitHubUploadItem.swift
//  Grim
//
//  Created by rs on 22/11/2026.
//


//
//  GitHubUploadQueue.swift
//  Grim
//
//  GitHub tool: batch release-asset uploads with live progress and Cancel.
//
//  • GitHubUploadQueue (@MainActor, shared): takes several picked files, copies them out of the
//    Files sandbox, resolves the release for the tag once (or creates it), then uploads the
//    files one after another with byte-level progress. It keeps running if you leave the
//    GitHub screen.
//  • Before uploading, names already attached to the release, or repeated in the batch, are
//    marked as failed, so no bandwidth is spent on an upload GitHub would reject.
//  • Cancel stops the current upload immediately and skips the rest. A half-uploaded asset
//    (GitHub leaves it in "starter" state, which blocks that name) is deleted afterwards.
//  • Retry Failed re-uploads only the files that failed or were cancelled, to the same release.
//  • GitHubUploadProgressDelegate: per-task URLSession delegate reporting bytes sent,
//    throttled to ~10 updates a second.
//

import SwiftUI
import os

// MARK: - Item

struct GitHubUploadItem: Identifiable, Equatable {
    enum State: Equatable {
        case queued
        case uploading
        case done(url: String)
        case failed(String)
        case cancelled
    }

    let id = UUID()
    let name: String
    let fileURL: URL        // temp copy (deleted when finished)
    let size: Int64
    var sent: Int64 = 0
    var state: State = .queued

    var fraction: Double {
        if case .done = state { return 1 }
        return size > 0 ? min(1, Double(sent) / Double(size)) : 0
    }

    var isFinished: Bool {
        switch state {
        case .done, .failed, .cancelled: return true
        default: return false
        }
    }

    var canRetry: Bool {
        switch state {
        case .failed, .cancelled: return FileManager.default.fileExists(atPath: fileURL.path)
        default: return false
        }
    }
}

// MARK: - Queue

@MainActor
final class GitHubUploadQueue: ObservableObject {
    static let shared = GitHubUploadQueue()

    @Published private(set) var items: [GitHubUploadItem] = []
    @Published private(set) var isRunning = false
    /// "Preparing files…", "Checking release…", "Creating release…" (nil while uploading).
    @Published private(set) var stage: String?
    @Published private(set) var batchError: String?
    @Published private(set) var target: String = ""     // "owner/repo @ tag"
    @Published private(set) var wasCancelled = false

    private var task: Task<Void, Never>?
    private var config: Config?
    private var currentID: UUID?

    private struct Config {
        let owner: String
        let repo: String
        let tag: String
        let token: String
        let onUploaded: @MainActor (GitHubUploadRecord) -> Void
    }

    private struct Release {
        let id: Int
        let uploadURL: String
        let assetNames: Set<String>
    }

    private init() {}

    // MARK: Derived

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }
    var sentBytes: Int64 {
        items.reduce(0) { total, item in
            if case .done = item.state { return total + item.size }
            return total + item.sent
        }
    }
    var overallFraction: Double { totalBytes > 0 ? min(1, Double(sentBytes) / Double(totalBytes)) : 0 }
    var doneCount: Int { items.filter { if case .done = $0.state { return true }; return false }.count }
    var failedCount: Int { items.filter { if case .failed = $0.state { return true }; return false }.count }
    var cancelledCount: Int { items.filter { $0.state == .cancelled }.count }
    var canRetry: Bool { !isRunning && config != nil && items.contains(where: \.canRetry) }
    var currentItem: GitHubUploadItem? { items.first { $0.id == currentID } }

    // MARK: Start / cancel

    /// Copies the picked files (security-scoped) to a temp folder, then uploads them in order.
    func start(urls: [URL], owner: String, repo: String, tag: String, token: String,
               onUploaded: @escaping @MainActor (GitHubUploadRecord) -> Void) {
        guard !isRunning, !urls.isEmpty, !owner.isEmpty, !repo.isEmpty, !tag.isEmpty, !token.isEmpty else { return }
        discardTempFiles()
        items = []
        batchError = nil
        wasCancelled = false
        target = "\(owner)/\(repo) @ \(tag)"
        config = Config(owner: owner, repo: repo, tag: tag, token: token, onUploaded: onUploaded)
        isRunning = true
        stage = urls.count == 1 ? "Preparing file…" : "Preparing \(urls.count) files…"

        task = Task {
            let copies = await Task.detached(priority: .userInitiated) { Self.copyToTemp(urls) }.value
            if Task.isCancelled { finish(cancelled: true); return }
            items = copies.map { GitHubUploadItem(name: $0.name, fileURL: $0.url, size: $0.size,
                                                  state: $0.error.map { .failed($0) } ?? .queued) }
            await runQueued()
        }
    }

    /// Re-uploads files that failed or were cancelled, to the same repo and tag.
    func retryFailed() {
        guard canRetry else { return }
        for i in items.indices where items[i].canRetry {
            items[i].state = .queued
            items[i].sent = 0
        }
        batchError = nil
        wasCancelled = false
        isRunning = true
        task = Task { await runQueued() }
    }

    func cancel() {
        guard isRunning else { return }
        task?.cancel()
    }

    /// Clears a finished batch from the screen and deletes its temp copies.
    func clear() {
        guard !isRunning else { return }
        discardTempFiles()
        items = []
        batchError = nil
        stage = nil
        wasCancelled = false
        config = nil
        target = ""
    }

    // MARK: Run

    private func runQueued() async {
        guard let config else { finish(cancelled: false); return }

        // 1. Release for the tag: fetch, or create.
        let release: Release
        do {
            stage = "Checking release…"
            if let existing = try await fetchRelease(config) {
                release = existing
            } else {
                if Task.isCancelled { finish(cancelled: true); return }
                stage = "Creating release \(config.tag)…"
                release = try await createRelease(config)
            }
        } catch is CancellationError {
            finish(cancelled: true); return
        } catch {
            if Task.isCancelled { finish(cancelled: true); return }
            batchError = Self.message(error)
            for i in items.indices where items[i].state == .queued { items[i].state = .failed("Not uploaded: release unavailable.") }
            finish(cancelled: false)
            return
        }
        stage = nil

        // 2. Names GitHub would reject.
        var taken = release.assetNames
        for i in items.indices where items[i].state == .queued {
            if taken.contains(items[i].name) {
                items[i].state = .failed("“\(items[i].name)” is already attached to \(config.tag). Delete it in Releases or rename the file.")
            } else {
                taken.insert(items[i].name)
            }
        }

        // 3. Upload one by one.
        for i in items.indices where items[i].state == .queued {
            if Task.isCancelled { break }
            let item = items[i]
            currentID = item.id
            items[i].state = .uploading
            items[i].sent = 0
            do {
                let url = try await upload(item, to: release, config)
                if let j = index(of: item.id) {
                    items[j].state = .done(url: url)
                    items[j].sent = items[j].size
                }
                try? FileManager.default.removeItem(at: item.fileURL)
                config.onUploaded(GitHubUploadRecord(fileName: item.name, downloadURL: url, tagName: config.tag))
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
                if let j = index(of: item.id) { items[j].state = cancelled ? .cancelled : .failed(Self.message(error)) }
                if cancelled {
                    await deletePartialAsset(named: item.name, release: release, config)
                    break
                }
            }
        }
        finish(cancelled: Task.isCancelled)
    }

    private func finish(cancelled: Bool) {
        if cancelled {
            wasCancelled = true
            for i in items.indices where items[i].state == .queued || items[i].state == .uploading {
                items[i].state = .cancelled
            }
        }
        currentID = nil
        stage = nil
        isRunning = false
        task = nil
        if items.allSatisfy({ if case .done = $0.state { return true }; return false }) {
            discardTempFiles()
        }
    }

    private func index(of id: UUID) -> Int? { items.firstIndex { $0.id == id } }

    private func setSent(_ id: UUID, _ sent: Int64) {
        guard let i = index(of: id), items[i].state == .uploading else { return }
        items[i].sent = min(sent, items[i].size)
    }

    // MARK: Files

    nonisolated private struct Copy: Sendable {
        let name: String
        let url: URL
        let size: Int64
        let error: String?
    }

    nonisolated private static var tempRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("GitHubUpload", isDirectory: true)
    }

    nonisolated private static func copyToTemp(_ urls: [URL]) -> [Copy] {
        let fm = FileManager.default
        let dir = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var out: [Copy] = []
        for (n, src) in urls.enumerated() {
            let name = src.lastPathComponent
            // One sub-folder per file, so two picked files with the same name don't overwrite each other.
            let slot = dir.appendingPathComponent("\(n)", isDirectory: true)
            let dest = slot.appendingPathComponent(name)
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            do {
                let isDir = (try? src.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir { throw CocoaError(.fileReadUnsupportedScheme) }
                try fm.createDirectory(at: slot, withIntermediateDirectories: true)
                var coordError: NSError?
                var copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: src, options: [], error: &coordError) { r in
                    do { try fm.copyItem(at: r, to: dest) } catch { copyError = error }
                }
                if let e = coordError ?? copyError { throw e }
                let size = Int64((try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                out.append(Copy(name: name, url: dest, size: size, error: nil))
            } catch {
                let isFolder = (error as? CocoaError)?.code == .fileReadUnsupportedScheme
                out.append(Copy(name: name, url: dest, size: 0,
                                error: isFolder ? "Folders can't be uploaded. Zip it first (Library ▸ Zip)."
                                                : "Couldn't read the file: \(error.localizedDescription)"))
            }
        }
        return out
    }

    private func discardTempFiles() {
        try? FileManager.default.removeItem(at: Self.tempRoot)
    }

    // MARK: GitHub API

    private func request(_ url: URL, _ c: Config, method: String = "GET") -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(c.token)",            forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json",  forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28",                   forHTTPHeaderField: "X-GitHub-Api-Version")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        return req
    }

    private static func parseRelease(_ data: Data) -> Release? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = json["id"] as? Int,
              let upload = json["upload_url"] as? String else { return nil }
        let names = ((json["assets"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        return Release(id: id, uploadURL: upload, assetNames: Set(names))
    }

    private func fetchRelease(_ c: Config) async throws -> Release? {
        let tag = c.tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? c.tag
        guard let url = URL(string: "https://api.github.com/repos/\(c.owner)/\(c.repo)/releases/tags/\(tag)") else {
            throw GitHubAPIError.invalidURL
        }
        let (data, response) = try await URLSession.shared.data(for: request(url, c))
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.invalidResponse }
        switch http.statusCode {
        case 200:
            guard let r = Self.parseRelease(data) else { throw GitHubAPIError.missingField("upload_url") }
            return r
        case 404:
            return nil
        default:
            throw GitHubAPIError.httpError(http.statusCode, "fetching release by tag")
        }
    }

    private func createRelease(_ c: Config) async throws -> Release {
        guard let url = URL(string: "https://api.github.com/repos/\(c.owner)/\(c.repo)/releases") else {
            throw GitHubAPIError.invalidURL
        }
        var req = request(url, c, method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "tag_name": c.tag,
            "name":     "Release \(c.tag)",
            "body":     "Uploaded via iOS App"
        ])
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.invalidResponse }
        guard http.statusCode == 201 else { throw GitHubAPIError.httpError(http.statusCode, "creating release") }
        guard let r = Self.parseRelease(data) else { throw GitHubAPIError.missingField("upload_url") }
        return r
    }

    /// Uploads one file with progress. Returns its browser_download_url.
    private func upload(_ item: GitHubUploadItem, to release: Release, _ c: Config) async throws -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        let encodedName = item.name.addingPercentEncoding(withAllowedCharacters: allowed) ?? item.name
        let base = release.uploadURL.replacingOccurrences(of: "{?name,label}", with: "")
        guard let url = URL(string: base + "?name=\(encodedName)") else { throw GitHubAPIError.invalidURL }

        var req = request(url, c, method: "POST")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 600

        let id = item.id
        let delegate = GitHubUploadProgressDelegate { sent in
            Task { @MainActor in GitHubUploadQueue.shared.setSent(id, sent) }
        }
        let (data, response) = try await URLSession.shared.upload(for: req, fromFile: item.fileURL, delegate: delegate)
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.invalidResponse }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if http.statusCode == 201 {
            return json?["browser_download_url"] as? String
                ?? "https://github.com/\(c.owner)/\(c.repo)/releases/tag/\(c.tag)"
        }
        if http.statusCode == 422 {
            throw UploadFailure("“\(item.name)” already exists in \(c.tag).")
        }
        let reason = json?["message"] as? String
        throw UploadFailure("Upload failed (HTTP \(http.statusCode))" + (reason.map { ": \($0)" } ?? "."))
    }

    /// A cancelled upload can leave a "starter" asset that blocks the name; remove it (best effort).
    private func deletePartialAsset(named name: String, release: Release, _ c: Config) async {
        guard let url = URL(string: "https://api.github.com/repos/\(c.owner)/\(c.repo)/releases/\(release.id)/assets?per_page=100"),
              let listed = try? await URLSession.shared.data(for: request(url, c)),
              let assets = (try? JSONSerialization.jsonObject(with: listed.0)) as? [[String: Any]],
              let asset = assets.first(where: { ($0["name"] as? String) == name && ($0["state"] as? String) != "uploaded" }),
              let assetID = asset["id"] as? Int,
              let del = URL(string: "https://api.github.com/repos/\(c.owner)/\(c.repo)/releases/assets/\(assetID)")
        else { return }
        _ = try? await URLSession.shared.data(for: request(del, c, method: "DELETE"))
    }

    nonisolated private struct UploadFailure: LocalizedError {
        let text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    private static func message(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet: return "No internet connection."
            case .timedOut:               return "The upload timed out. Try again on a faster connection."
            case .networkConnectionLost:  return "The connection dropped during the upload."
            default: break
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

// MARK: - Progress delegate

/// Reports bytes sent for one upload task. Callbacks arrive on URLSession's queue, so this
/// type is nonisolated (the project defaults to MainActor) and throttles to ~10 Hz.
nonisolated final class GitHubUploadProgressDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let onProgress: @Sendable (Int64) -> Void
    private let last = OSAllocatedUnfairLock(initialState: Date.distantPast)

    init(onProgress: @escaping @Sendable (Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        let now = Date()
        let finished = totalBytesExpectedToSend > 0 && totalBytesSent >= totalBytesExpectedToSend
        let emit = last.withLock { previous -> Bool in
            guard finished || now.timeIntervalSince(previous) >= 0.1 else { return false }
            previous = now
            return true
        }
        if emit { onProgress(totalBytesSent) }
    }
}