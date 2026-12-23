//
//  DownloadRecord.swift
//  Grim
//
//  Created by rs on 21/11/2026.
//


//
//  DownloadManager.swift
//  Grim
//
//  Offline downloads of stream episodes / movies.
//
//  • A background URLSession: downloads keep going with the app closed and survive relaunches.
//  • Direct files only (mp4 / mkv / …). HLS playlists can't be saved as one file, so they're not offered.
//  • The stream's request headers (User-Agent / Referer / Cookie the add-on asked for) are sent.
//  • Files go to Documents/Grim Downloads (visible in the Files app and the Library file manager).
//  • Pause / resume use URLSession resume data; a failed download can be retried from where it stopped.
//  • Records live in GrimStore (`StoreKey.downloads`), keyed like watch progress (add-on + episode id), so a
//    downloaded episode shares its resume point and watched flag with the online one.
//  • PlaybackEngine plays the downloaded file first (offline included), then falls back to streaming.
//
//  For downloads that finish while the app is suspended, forward the system wake-up from your app delegate:
//      func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
//                       completionHandler: @escaping () -> Void) {
//          DownloadManager.handleBackgroundEvents(identifier: identifier, completion: completionHandler)
//      }
//  (Without it, finished downloads are still picked up the next time Grim opens.)
//

import Foundation
import Observation
import UIKit

// MARK: - Record

struct DownloadRecord: Codable, Identifiable, Hashable, Sendable {
    enum State: String, Codable, Sendable { case downloading, paused, done, failed }

    /// `ProgressStore.key(addonID, episodeID)`.
    var id: String
    var episodeID: String
    var mediaID: String
    var type: String
    var title: String
    var season: Int
    var number: Int
    var showName: String
    var poster: URL?
    var thumbnail: URL?
    var addonID: String
    var server: String
    var sourceURL: URL
    var headers: [String: String]
    /// File name inside the downloads folder once finished.
    var fileName: String?
    var state: State
    var bytes: Int64
    var total: Int64
    var error: String?
    var created: Date

    var isMovie: Bool { episodeID == mediaID }
    var fraction: Double { total > 0 ? min(Double(bytes) / Double(total), 1) : 0 }

    var episode: Episode {
        Episode(id: episodeID, mediaID: mediaID, type: type, title: title, season: season, number: number,
                thumbnail: thumbnail, overview: nil)
    }

    /// "Show · S1E2" / "Movie".
    var displayName: String { isMovie ? showName : "\(showName) · S\(season)E\(number)" }
}

// MARK: - Files

enum DownloadFiles {
    static let folderName = "Grim Downloads"

    static var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var dir = docs.appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Videos can be downloaded again: keep gigabytes of them out of the iCloud / computer backup.
        if (try? dir.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup != true {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        return dir
    }

    static var resumeDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appendingPathComponent("GrimDownloadResume", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func url(_ fileName: String) -> URL { directory.appendingPathComponent(fileName) }

    static func resumeURL(id: String) -> URL { resumeDirectory.appendingPathComponent("\(AddonDiskCache.fnv(id)).data") }

    /// "Show - S01E02 - Title-1a2b3c.mkv": readable in the Files app, unique per record.
    static func fileName(niceName: String, id: String, ext: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines).union(.controlCharacters)
        var base = niceName.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.count > 80 { base = String(base.prefix(80)) }
        if base.isEmpty { base = "Video" }
        let tag = String(AddonDiskCache.fnv(id).prefix(6))
        return "\(base)-\(tag).\(ext.isEmpty ? "mp4" : ext)"
    }

    static func freeSpace() -> Int64? {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

// MARK: - Local files (Library tab)

/// Plays a video from the Library file manager (Documents or a mounted folder) through the same player as
/// Downloads. The episode id encodes the file: "localfile:~/<path inside Documents>" or "localfile:<absolute path>",
/// so watch progress survives app updates (the container path changes, the Documents-relative path doesn't).
enum LocalMediaPlayback {
    static let scope = "local-file"
    private static let prefix = "localfile:"
    /// Played with AVPlayer; everything else (mkv, avi, webm…) goes to VLC.
    private static let avExtensions: Set<String> = ["mp4", "m4v", "mov"]

    private static var documentsPath: String {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath().path
    }

    static func episodeID(for url: URL) -> String {
        let full = url.resolvingSymlinksInPath().path
        let base = documentsPath
        if full.hasPrefix(base + "/") { return prefix + "~/" + String(full.dropFirst(base.count + 1)) }
        return prefix + full
    }

    static func fileURL(episodeID: String) -> URL? {
        guard episodeID.hasPrefix(prefix) else { return nil }
        let rest = String(episodeID.dropFirst(prefix.count))
        if rest.hasPrefix("~/") {
            return URL(fileURLWithPath: documentsPath).appendingPathComponent(String(rest.dropFirst(2)))
        }
        return URL(fileURLWithPath: rest)
    }

    /// The file as a source the player can open (nil when the id isn't a local file or the file is gone).
    static func source(episodeID: String) -> StreamSource? {
        guard let url = fileURL(episodeID: episodeID), FileManager.default.fileExists(atPath: url.path) else { return nil }
        let name = url.lastPathComponent
        return StreamSource(
            addonID: scope, addonName: "Library", server: "On This Device",
            detail: name, kind: .direct, url: url, headers: [:], subtitles: [],
            quality: StreamSource.parseQuality(name),
            avFriendly: avExtensions.contains(url.pathExtension.lowercased()), audio: nil
        )
    }
}

// MARK: - Manager

@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()
    static let sessionIdentifier = "com.RS.Grim.downloads"
    static let cellularKey = "grim.downloads.allowCellular"

    /// Every download, by `DownloadRecord.id`.
    private(set) var records: [String: DownloadRecord] = [:]

    /// Newest first.
    var list: [DownloadRecord] { records.values.sorted { $0.created > $1.created } }

    var activeCount: Int { records.values.filter { $0.state == .downloading }.count }

    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private let delegate = DownloadSessionDelegate()
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    /// Paused tasks still handing over their resume data: record id -> task identifier.
    @ObservationIgnored private var stopping: [String: Int] = [:]
    /// Resume was pressed before that data arrived: start as soon as it does, not from zero.
    @ObservationIgnored private var resumeWhenStopped: Set<String> = []
    /// Record ids renamed this session (add-on link changed): a callback already on its way may carry the old one.
    @ObservationIgnored private var renamed: [String: String] = [:]
    @ObservationIgnored private var lastProgressSave = Date.distantPast
    @ObservationIgnored private var backgroundCompletion: (() -> Void)?
    /// Keep this much free space (bytes) after a download.
    private static let spareSpace: Int64 = 500 * 1024 * 1024

    private init() {
        records = GrimStore.shared.load([String: DownloadRecord].self, .downloads) ?? [:]
        let cfg = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        cfg.sessionSendsLaunchEvents = true
        cfg.isDiscretionary = false
        cfg.allowsCellularAccess = true   // narrowed per request by the Wi-Fi only setting
        session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        reconcile()
    }

    /// Forward from `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    static func handleBackgroundEvents(identifier: String, completion: @escaping () -> Void) {
        guard identifier == sessionIdentifier else { completion(); return }
        shared.backgroundCompletion = completion   // touching `shared` also recreates the session
    }

    var allowsCellular: Bool {
        get { UserDefaults.standard.bool(forKey: Self.cellularKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.cellularKey) }
    }

    // MARK: Queries

    /// Only plain files can be saved; HLS playlists, local files and custom links to them are not offered.
    static func canDownload(_ s: StreamSource) -> Bool {
        guard !s.url.isFileURL, let scheme = s.url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        guard s.kind == .direct else { return false }
        return !s.url.absoluteString.lowercased().contains(".m3u8")
    }

    func record(scope: String, episodeID: String) -> DownloadRecord? {
        records[ProgressStore.key(scope, episodeID)]
    }

    /// The finished file of this episode, as a source the player can open (nil when not downloaded).
    func localSource(scope: String, episodeID: String) -> StreamSource? {
        if let file = LocalMediaPlayback.source(episodeID: episodeID) { return file }   // Library tab video
        guard let r = record(scope: scope, episodeID: episodeID), r.state == .done, let name = r.fileName else { return nil }
        let url = DownloadFiles.url(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return StreamSource(
            addonID: "download", addonName: "Downloads", server: "Downloaded",
            detail: name, kind: .direct, url: url, headers: [:], subtitles: [],
            quality: StreamSource.parseQuality(name), avFriendly: true, audio: nil
        )
    }

    /// Bytes used by finished downloads.
    var usedBytes: Int64 { records.values.filter { $0.state == .done }.reduce(0) { $0 + max($1.total, $1.bytes) } }

    // MARK: Actions

    /// Starts (or resumes) downloading this episode from `source`.
    func start(_ episode: Episode, source: StreamSource, scope: String, showName: String,
               poster: URL?, thumbnail: URL?) {
        guard Self.canDownload(source) else { return }
        let id = ProgressStore.key(scope, episode.id)
        if let r = records[id] {
            switch r.state {
            case .done, .downloading: return
            case .paused, .failed:
                if r.sourceURL == source.url { resume(id); return }
                cancelTask(id)   // a different server than before: start over with it
                forgetStop(id)   // its resume data belongs to the old server
            }
        }
        let record = DownloadRecord(
            id: id, episodeID: episode.id, mediaID: episode.mediaID, type: episode.type, title: episode.title,
            season: episode.season, number: episode.number, showName: showName.isEmpty ? episode.title : showName,
            poster: poster, thumbnail: thumbnail ?? episode.thumbnail, addonID: scope, server: source.server,
            sourceURL: source.url, headers: source.headers, fileName: nil, state: .downloading,
            bytes: 0, total: 0, error: nil, created: Date()
        )
        try? FileManager.default.removeItem(at: DownloadFiles.resumeURL(id: id))
        records[id] = record
        save()
        launch(record, resumeData: nil)
    }

    func pause(_ id: String) {
        guard var r = records[id], r.state == .downloading else { return }
        r.state = .paused
        records[id] = r
        save()
        resumeWhenStopped.remove(id)
        guard let task = tasks.removeValue(forKey: id) else { return }
        let taskID = task.taskIdentifier
        stopping[id] = taskID
        task.cancel(byProducingResumeData: { data in
            Task { @MainActor in DownloadManager.shared.didStop(id: id, taskID: taskID, resumeData: data) }
        })
    }

    /// A paused task handed over its resume data (or has none).
    private func didStop(id original: String, taskID: Int, resumeData: Data?) {
        let id = renamed[original] ?? original
        guard stopping[id] == taskID else { return }   // deleted, or started over with another server
        stopping[id] = nil
        if let resumeData { try? resumeData.write(to: DownloadFiles.resumeURL(id: id), options: .atomic) }
        guard resumeWhenStopped.remove(id) != nil, let r = records[id], r.state == .downloading else { return }
        launchFromSavedData(r)
    }

    private func forgetStop(_ id: String) {
        stopping[id] = nil
        resumeWhenStopped.remove(id)
    }

    func resume(_ id: String) {
        guard var r = records[id], r.state == .paused || r.state == .failed else { return }
        r.state = .downloading
        r.error = nil
        records[id] = r
        save()
        if stopping[id] != nil { resumeWhenStopped.insert(id); return }   // the pause is still finishing
        launchFromSavedData(r)
    }

    private func launchFromSavedData(_ r: DownloadRecord) {
        let resumeURL = DownloadFiles.resumeURL(id: r.id)
        let data = try? Data(contentsOf: resumeURL)
        try? FileManager.default.removeItem(at: resumeURL)
        launch(r, resumeData: data)
    }

    /// Removes the record and its file (or stops the download).
    func delete(_ id: String) {
        cancelTask(id)
        forgetStop(id)
        if let name = records[id]?.fileName { try? FileManager.default.removeItem(at: DownloadFiles.url(name)) }
        try? FileManager.default.removeItem(at: DownloadFiles.resumeURL(id: id))
        records[id] = nil
        save()
    }

    func deleteAllFinished() {
        for r in records.values where r.state == .done { delete(r.id) }
    }

    /// The add-on's link changed: its downloads follow, running ones included.
    func moveAddon(from old: String, to new: String) {
        var changed = false
        for (id, record) in records {
            guard let moved = AddonMove.key(id, from: old, to: new), records[moved] == nil else { continue }
            var r = record
            r.id = moved
            r.addonID = new
            records[id] = nil
            records[moved] = r
            renamed[id] = moved
            changed = true
            if let task = tasks.removeValue(forKey: id) {
                task.taskDescription = DownloadSessionDelegate.describe(id: moved, niceName: niceName(r))
                tasks[moved] = task
            }
            if let taskID = stopping.removeValue(forKey: id) { stopping[moved] = taskID }
            if resumeWhenStopped.remove(id) != nil { resumeWhenStopped.insert(moved) }
            try? FileManager.default.moveItem(at: DownloadFiles.resumeURL(id: id), to: DownloadFiles.resumeURL(id: moved))
        }
        if changed { save() }
    }

    // MARK: Internals

    private func launch(_ r: DownloadRecord, resumeData: Data?) {
        let task: URLSessionDownloadTask
        if let resumeData {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            var request = URLRequest(url: r.sourceURL)
            for (k, v) in r.headers { request.setValue(v, forHTTPHeaderField: k) }
            request.allowsCellularAccess = allowsCellular
            task = session.downloadTask(with: request)
        }
        task.taskDescription = DownloadSessionDelegate.describe(id: r.id, niceName: niceName(r))
        tasks[r.id] = task
        task.resume()
    }

    private func niceName(_ r: DownloadRecord) -> String {
        if r.isMovie { return r.showName }
        return String(format: "%@ - S%02dE%02d - %@", r.showName, r.season, r.number, r.title)
    }

    private func cancelTask(_ id: String) {
        tasks.removeValue(forKey: id)?.cancel()
    }

    private func save() {
        GrimStore.shared.save(records, .downloads)
    }

    /// After launch: re-attach running tasks, and mark downloads whose task is gone as paused (resumable).
    private func reconcile() {
        session.getAllTasks { [weak self] all in
            let live: [(String, URLSessionDownloadTask)] = all.compactMap { t in
                guard let d = t as? URLSessionDownloadTask, let id = DownloadSessionDelegate.parse(t.taskDescription)?.id else { return nil }
                return (id, d)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                var changed = false
                for (id, task) in live { if self.records[id] != nil { self.tasks[id] = task } else { task.cancel() } }
                for (id, r) in self.records {
                    if r.state == .downloading, self.tasks[id] == nil, !self.resumeWhenStopped.contains(id) {
                        self.records[id]?.state = .paused
                        changed = true
                    }
                    if r.state == .done, let name = r.fileName,
                       !FileManager.default.fileExists(atPath: DownloadFiles.url(name).path) {
                        self.records[id]?.state = .failed
                        self.records[id]?.error = "The file was deleted."
                        self.records[id]?.fileName = nil
                        changed = true
                    }
                }
                if changed { self.save() }
            }
        }
    }

    // MARK: Delegate callbacks (main actor)

    fileprivate func didProgress(id original: String, taskID: Int, written: Int64, expected: Int64) {
        let id = renamed[original] ?? original
        if let current = tasks[id], current.taskIdentifier != taskID { return }   // an older task of this download
        guard var r = records[id], r.state == .downloading else { return }
        r.bytes = written
        if expected > 0 { r.total = expected }
        // Not enough room for the rest: stop before the disk fills up.
        if expected > 0, let free = DownloadFiles.freeSpace(), expected - written > free - Self.spareSpace {
            r.state = .failed
            r.error = "Not enough free space."
            records[id] = r
            tasks.removeValue(forKey: id)?.cancel()
            save()
            return
        }
        records[id] = r
        if Date().timeIntervalSince(lastProgressSave) > 5 {
            lastProgressSave = Date()
            save()
        }
    }

    fileprivate func didFinish(id original: String, taskID: Int, fileName: String?, size: Int64, error: String?) {
        let id = renamed[original] ?? original
        if let current = tasks[id], current.taskIdentifier != taskID {
            guard fileName != nil else { return }   // an older task failed: the current one goes on
            current.cancel()                        // it made it to the end after all: nothing left to fetch
        }
        tasks[id] = nil
        forgetStop(id)
        guard var r = records[id] else {
            if let fileName { try? FileManager.default.removeItem(at: DownloadFiles.url(fileName)) }
            return
        }
        if let fileName {
            r.fileName = fileName
            r.state = .done
            r.bytes = size
            r.total = max(r.total, size)
            r.error = nil
        } else {
            r.state = .failed
            r.error = error ?? "Download failed."
        }
        records[id] = r
        save()
    }

    fileprivate func didFail(id original: String, taskID: Int, message: String, resumeData: Data?, cancelled: Bool) {
        let id = renamed[original] ?? original
        if let current = tasks[id], current.taskIdentifier != taskID { return }   // an older task of this download
        if stopping[id] == taskID { return }                                      // paused by us: `didStop` handles it
        tasks[id] = nil
        guard var r = records[id], r.state == .downloading else { return }        // paused / failed by us: already handled
        if let resumeData { try? resumeData.write(to: DownloadFiles.resumeURL(id: id), options: .atomic) }
        if cancelled { r.state = .paused } else {
            r.state = .failed
            r.error = message
        }
        records[id] = r
        save()
    }

    fileprivate func didFinishBackgroundEvents() {
        backgroundCompletion?()
        backgroundCompletion = nil
    }
}

// MARK: - Session delegate (off the main thread)

final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var lastReport: [Int: Date] = [:]

    /// taskDescription = "<id>\n<nice name>" (survives app relaunches with the background session).
    static func describe(id: String, niceName: String) -> String { id + "\n" + niceName }

    static func parse(_ description: String?) -> (id: String, niceName: String)? {
        guard let d = description, !d.isEmpty else { return nil }
        let parts = d.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return (parts[0], parts.count > 1 ? parts[1] : "Video")
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let info = Self.parse(downloadTask.taskDescription) else { return }
        let now = Date()
        lock.lock()
        let last = lastReport[downloadTask.taskIdentifier] ?? .distantPast
        let due = now.timeIntervalSince(last) >= 0.5
        if due { lastReport[downloadTask.taskIdentifier] = now }
        lock.unlock()
        guard due else { return }
        let id = info.id, taskID = downloadTask.taskIdentifier
        Task { @MainActor in
            DownloadManager.shared.didProgress(id: id, taskID: taskID, written: totalBytesWritten, expected: totalBytesExpectedToWrite)
        }
    }

    /// The temp file is deleted when this returns, so it is moved here, synchronously.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let info = Self.parse(downloadTask.taskDescription) else { return }
        let id = info.id
        var fileName: String?
        var size: Int64 = 0
        var failure: String?

        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            failure = http.statusCode == 403 || http.statusCode == 410
                ? "The link expired (HTTP \(http.statusCode)). Start the download again from the player."
                : "The server answered HTTP \(http.statusCode)."
        } else {
            let fromName = (downloadTask.response?.suggestedFilename as NSString?)?.pathExtension ?? ""
            let fromURL = downloadTask.originalRequest?.url?.pathExtension ?? ""
            let ext = [fromName, fromURL].first { !$0.isEmpty && $0.count <= 5 }?.lowercased() ?? "mp4"
            let name = DownloadFiles.fileName(niceName: info.niceName, id: id, ext: ext)
            let dest = DownloadFiles.url(name)
            do {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: location, to: dest)
                size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                fileName = name
            } catch {
                failure = "Couldn't save the file: \(error.localizedDescription)"
            }
        }
        lock.lock(); lastReport[downloadTask.taskIdentifier] = nil; lock.unlock()
        let finalName = fileName, finalSize = size, finalError = failure, taskID = downloadTask.taskIdentifier
        Task { @MainActor in
            DownloadManager.shared.didFinish(id: id, taskID: taskID, fileName: finalName, size: finalSize, error: finalError)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let info = Self.parse(task.taskDescription) else { return }   // success handled above
        let ns = error as NSError
        let resume = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let cancelled = ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
        let message: String
        switch (ns.domain, ns.code) {
        case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet), (NSURLErrorDomain, NSURLErrorNetworkConnectionLost):
            message = "Connection lost. Tap Resume to continue."
        case (NSURLErrorDomain, NSURLErrorTimedOut):
            message = "The server stopped answering. Tap Resume to try again."
        default:
            message = ns.localizedDescription
        }
        let id = info.id, taskID = task.taskIdentifier
        lock.lock(); lastReport[task.taskIdentifier] = nil; lock.unlock()
        Task { @MainActor in
            DownloadManager.shared.didFail(id: id, taskID: taskID, message: message, resumeData: resume, cancelled: cancelled)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in DownloadManager.shared.didFinishBackgroundEvents() }
    }
}
