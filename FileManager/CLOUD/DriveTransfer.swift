//
//  DriveTransfer.swift
//  Grim
//
//  Byte-level upload progress + Cancel for Google Drive uploads / replaces.
//  • DriveTransfer      observable state (name, i/n, bytes done / total, cancel)
//  • GoogleDriveAPI.send  streams a file as the request body and reports sent bytes
//  • DriveTransferCard  the overlay card (progress bar + Cancel)
//

import SwiftUI
import UIKit

// MARK: - State

@MainActor
final class DriveTransfer: ObservableObject, Identifiable {
    let id = UUID()
    let verb: String
    @Published private(set) var count: Int
    private var started = 0
    @Published private(set) var total: Int64 = 0
    @Published private(set) var name = ""
    @Published private(set) var index = 1
    @Published private(set) var done: Int64 = 0
    @Published private(set) var cancelling = false
    var task: Task<Void, Never>?
    /// Card icon / accent colour (cloud blue for Drive, the accent for local work).
    var tint: Color = LibraryCloudTheme.tint

    init(verb: String = "Uploading", count: Int) {
        self.verb = verb
        self.count = count
    }

    var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }

    func setTotal(_ n: Int64) { total = n }
    func setPlan(count: Int, total: Int64) { self.count = count; self.total = total }
    /// Next file started (downloads: file count is only known while walking folders).
    func advance(_ name: String) { started += 1; index = started; self.name = name }
    func begin(_ name: String, index: Int) { self.name = name; self.index = index }
    func add(_ n: Int64) { done += n }

    /// Cancels the running Task; URLSession aborts the in-flight upload and nothing is half-committed
    /// (an unfinished resumable session never creates / changes the Drive file).
    func cancel() {
        guard !cancelling else { return }
        cancelling = true
        task?.cancel()
    }
}

// MARK: - Byte-level upload

private final class DriveUploadDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onBytes: @Sendable (Int64) -> Void
    private var last: Int64 = 0

    nonisolated init(_ onBytes: @escaping @Sendable (Int64) -> Void) { self.onBytes = onBytes }

    /// Throttled to ~128 KB steps so SwiftUI isn't redrawn per packet.
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                                totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        let delta = totalBytesSent - last
        if delta >= 131_072 || totalBytesSent >= totalBytesExpectedToSend {
            last = totalBytesSent
            onBytes(delta)
        }
    }
}

extension GoogleDriveAPI {
    /// Streams `file` as the request body. `bytes` gets incremental sent-byte counts. Cancelling the Task aborts it.
    static func send(_ req: URLRequest, file: URL,
                     bytes: (@Sendable (Int64) -> Void)?) async throws -> (Data, URLResponse) {
        guard let bytes else { return try await URLSession.shared.upload(for: req, fromFile: file) }
        return try await URLSession.shared.upload(for: req, fromFile: file, delegate: DriveUploadDelegate(bytes))
    }

    /// Size of a file, or of everything below a folder (hidden files skipped, same as upload).
    static func localSize(_ url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        let v = try? url.resourceValues(forKeys: Set(keys))
        guard v?.isDirectory == true else { return Int64(v?.fileSize ?? 0) }
        let kids = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return kids.reduce(0) { $0 + localSize($1) }
    }
}

// MARK: - Byte-level download

private final class DriveDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onBytes: (@Sendable (Int64) -> Void)?
    private var last: Int64 = 0
    private var moved: URL?
    private var moveError: Error?
    private var cont: CheckedContinuation<(URL, URLResponse), Error>?

    nonisolated init(_ onBytes: (@Sendable (Int64) -> Void)?) { self.onBytes = onBytes }

    nonisolated func start(_ task: URLSessionDownloadTask, _ cont: CheckedContinuation<(URL, URLResponse), Error>) {
        self.cont = cont
        task.resume()
        if Task.isCancelled { task.cancel() }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let onBytes else { return }
        let delta = totalBytesWritten - last
        if delta >= 131_072 { last = totalBytesWritten; onBytes(delta) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("drive-dl-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: dest)   // must happen before this returns
            moved = dest
            let size = ((try? FileManager.default.attributesOfItem(atPath: dest.path))?[.size] as? NSNumber)?.int64Value ?? 0
            if size > last { onBytes?(size - last); last = size }
        } catch { moveError = error }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let cont else { return }
        self.cont = nil
        if let error = error ?? moveError {
            if let moved { try? FileManager.default.removeItem(at: moved) }
            cont.resume(throwing: error)
        } else if let moved, let resp = task.response {
            cont.resume(returning: (moved, resp))
        } else {
            cont.resume(throwing: GoogleAuthError.badResponse)
        }
    }
}

extension GoogleDriveAPI {
    /// Downloads to a temp file, reporting received bytes. Cancelling the Task aborts it.
    /// Non-2xx answers throw with Drive's own error message (temp file removed).
    static func fetch(_ req: URLRequest, bytes: (@Sendable (Int64) -> Void)?) async throws -> (URL, URLResponse) {
        try Task.checkCancellation()
        let d = DriveDownloadDelegate(bytes)
        let session = URLSession(configuration: .default, delegate: d, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: req)
        let (tmp, resp) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(URL, URLResponse), Error>) in
                d.start(task, cont)
            }
        } onCancel: { task.cancel() }
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let data = try? Data(contentsOf: tmp)
            try? FileManager.default.removeItem(at: tmp)
            try check(resp, data: data)
        }
        return (tmp, resp)
    }

    /// Files and bytes a download of `items` will fetch (folders expanded). Google-native exports have no known size.
    static func downloadPlan(_ items: [DriveItem]) async throws -> (files: Int, bytes: Int64) {
        var files = 0
        var bytes: Int64 = 0
        for item in items {
            if item.isFolder {
                let sub = try await downloadPlan(try await list(parent: item.id).filter(\.downloadable))
                files += sub.files; bytes += sub.bytes
            } else if item.downloadable {
                files += 1
                if !item.isGoogleDoc { bytes += item.byteSize }
            }
        }
        return (files, bytes)
    }
}

// MARK: - Card

struct DriveTransferCard: View {
    @ObservedObject var t: DriveTransfer

    private func fmt(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    private var heading: String {
        if t.cancelling { return "Cancelling…" }
        return t.count > 1 ? "\(t.verb) \(t.index) of \(t.count)" : t.verb
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(t.tint.opacity(0.16))
                    Image(systemName: t.verb == "Downloading" ? "arrow.down.to.line" : "arrow.up.to.line")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(t.tint)
                }
                .frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(LibraryTheme.secondary)
                    Text(t.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    t.cancel()
                } label: {
                    Text("Cancel")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundColor(t.cancelling ? LibraryTheme.secondary : .white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .disabled(t.cancelling)
            }

            if t.total > 0 {
                Capsule().fill(Color.white.opacity(0.12)).frame(height: 6)
                    .overlay(alignment: .leading) {
                        GeometryReader { g in
                            Capsule().fill(LibraryTheme.accent)
                                .frame(width: g.size.width * t.fraction)
                                .animation(.linear(duration: 0.2), value: t.fraction)
                        }
                    }
                HStack {
                    Text("\(fmt(t.done)) of \(fmt(t.total))")
                    Spacer()
                    Text("\(Int(t.fraction * 100))%")
                }
                .font(.system(size: 12, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundColor(LibraryTheme.secondary)
            } else {
                ProgressView().progressViewStyle(.linear).tint(LibraryTheme.accent)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(LibraryTheme.bar))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .stroke(LibraryTheme.stroke, lineWidth: 1))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
