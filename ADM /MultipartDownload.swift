//
//  DownloadEngine.swift
//  Real multipart ("4-part") download engine + blob storage.
//
//  How it works:
//   1. Probe the server (HEAD, falling back to a ranged GET) for
//      `Accept-Ranges: bytes` support and total Content-Length.
//   2. If supported, split the file into N (default 4) contiguous byte
//      ranges and preallocate a single sparse destination file of the
//      full size on disk.
//   3. Fire N parallel URLSessionDataTasks, each requesting one byte
//      range via the `Range` header, each writing its incoming bytes
//      directly into its own offset of the shared destination file.
//      Because every part writes into its own slice of one file from
//      the start, there is no separate "merge" step — the file is
//      complete the moment the last part finishes.
//   4. If the server doesn't support ranges, fall back to a normal
//      single-stream download.
//
//  Requires iOS 15+ (async/await URLSession APIs).
//

import Foundation

// MARK: - Models

final class MultipartDownload: ObservableObject, Identifiable {
    let id = UUID()
    let sourceURL: URL
    let suggestedFilename: String
    let destinationURL: URL
    let dateStarted: Date = Date()

    @Published var totalBytes: Int64 = 0
    @Published var parts: [PartProgress] = []
    @Published var state: DownloadState = .probing
    @Published var speedHistory: [Double] = []

    /// Used internally by the engine's 1-second sampling timer to compute
    /// bytes/sec deltas. Not published — it's bookkeeping, not UI state.
    var lastSampledBytes: Int64 = 0

    struct PartProgress: Identifiable {
        let id = UUID()
        let index: Int
        let rangeStart: Int64
        let rangeEnd: Int64
        var bytesReceived: Int64 = 0
        var isComplete: Bool = false

        var rangeSize: Int64 { rangeEnd - rangeStart + 1 }
        var fraction: Double {
            guard rangeSize > 0 else { return 0 }
            return Double(bytesReceived) / Double(rangeSize)
        }
    }

    enum DownloadState: Equatable {
        case probing
        case downloading
        case unsupportedFallback   // server doesn't support ranges; single-stream in progress
        case paused
        case completed
        case failed(String)
    }

    init(sourceURL: URL, suggestedFilename: String, destinationURL: URL) {
        self.sourceURL = sourceURL
        self.suggestedFilename = suggestedFilename
        self.destinationURL = destinationURL
    }

    var progress: Double {
        guard totalBytes > 0 else { return 0 }
        let received: Int64 = parts.reduce(0) { $0 + $1.bytesReceived }
        return Double(received) / Double(totalBytes)
    }

    var isMultipart: Bool {
        parts.count > 1
    }

    var currentSpeed: Double {
        speedHistory.last ?? 0
    }

    var averageSpeed: Double {
        guard !speedHistory.isEmpty else { return 0 }
        let sum: Double = speedHistory.reduce(0, +)
        return sum / Double(speedHistory.count)
    }

    var etaSeconds: Double? {
        guard state == .downloading || state == .unsupportedFallback, currentSpeed > 0 else { return nil }
        let received: Int64 = parts.reduce(0) { $0 + $1.bytesReceived }
        let remaining: Double = Double(totalBytes - received)
        guard remaining > 0 else { return nil }
        return remaining / currentSpeed
    }
}

// MARK: - Blob Storage

/// Manages where downloaded files actually live on disk: unique filenames,
/// a dedicated Downloads directory, and a simple registry hook for anything
/// that wants to react to a completed file (indexing, notifications, etc.)
final class BlobStore {
    static let shared = BlobStore()

    private let downloadsDirectory: URL

    private init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        downloadsDirectory = documents.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
    }

    /// Returns a collision-free destination path for a given filename,
    /// appending "-1", "-2", etc. if a file with that name already exists.
    func reservePath(for filename: String) -> URL {
        let cleanName: String = filename.isEmpty ? "download-\(UUID().uuidString.prefix(6))" : filename
        let baseName: String = (cleanName as NSString).deletingPathExtension
        let ext: String = (cleanName as NSString).pathExtension

        var candidate: URL = downloadsDirectory.appendingPathComponent(cleanName)
        var counter: Int = 1

        while FileManager.default.fileExists(atPath: candidate.path) {
            let newName: String = ext.isEmpty ? "\(baseName)-\(counter)" : "\(baseName)-\(counter).\(ext)"
            candidate = downloadsDirectory.appendingPathComponent(newName)
            counter += 1
        }
        return candidate
    }

    func registerCompleted(_ download: MultipartDownload) {
        // The file is already at its final destination since every part
        // wrote directly into it — this is just a hook for anything that
        // needs to react (indexing, thumbnails, a local notification, etc.)
        NotificationCenter.default.post(name: .blobStoreDidAddFile, object: download.destinationURL)
    }

    func listFiles() -> [URL] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        return (try? FileManager.default.contentsOfDirectory(at: downloadsDirectory, includingPropertiesForKeys: keys)) ?? []
    }

    func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

extension Notification.Name {
    static let blobStoreDidAddFile = Notification.Name("blobStoreDidAddFile")
}

// MARK: - Engine

final class MultipartDownloadEngine: NSObject, ObservableObject {
    @Published var downloads: [MultipartDownload] = []

    private var session: URLSession!
    private let blobStore = BlobStore.shared
    private let partCount: Int

    /// Maps a URLSessionTask's identifier to the part it's fulfilling,
    /// since delegate callbacks only give us the task, not our own model.
    private struct PartContext {
        let download: MultipartDownload
        let partIndex: Int
        let fileHandle: FileHandle
        let task: URLSessionDataTask
    }
    private var activeTasks: [Int: PartContext] = [:]
    private var samplingTimer: Timer?
    private let enqueueLock = NSLock()
    private var recentEnqueues: [String: Date] = [:]

    init(partCount: Int = 4) {
        self.partCount = partCount
        super.init()
        let config = URLSessionConfiguration.default
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        startSpeedSampling()
    }

    deinit {
        samplingTimer?.invalidate()
    }

    /// Every second, measures how many bytes each in-flight download
    /// received since the last sample and appends that as a bytes/sec
    /// data point — this is what actually drives the speed sparklines,
    /// not a fake randomized timer.
    private func startSpeedSampling() {
        samplingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.sampleSpeeds()
        }
    }

    private func sampleSpeeds() {
        for download in downloads {
            guard download.state == .downloading || download.state == .unsupportedFallback else { continue }
            let currentBytes: Int64 = download.parts.reduce(0) { $0 + $1.bytesReceived }
            let delta: Int64 = max(0, currentBytes - download.lastSampledBytes)
            download.lastSampledBytes = currentBytes

            DispatchQueue.main.async {
                download.speedHistory.append(Double(delta))
                if download.speedHistory.count > 30 {
                    download.speedHistory.removeFirst()
                }
            }
        }
    }

    /// Entry point: hand it a URL, it figures out whether the server
    /// supports parallel ranged downloads and does the right thing.
    func enqueue(url: URL, suggestedFilename: String? = nil) {
        // The browser can fire the same download more than once (e.g. both
        // navigationAction and navigationResponse paths, or a retry tap).
        // Every call used to become its own download: reservePath() only
        // checks the disk, and the file doesn't exist until after the probe
        // round-trip, so the second copy landed as "name-1.ext" and the
        // Inbox (correctly) showed two files. Drop repeats of the same URL
        // seen in the last few seconds.
        let key = url.absoluteString
        enqueueLock.lock()
        let now = Date()
        recentEnqueues = recentEnqueues.filter { now.timeIntervalSince($0.value) < 10 }
        let isRepeat = recentEnqueues[key] != nil
        if !isRepeat { recentEnqueues[key] = now }
        enqueueLock.unlock()
        guard !isRepeat else { return }

        Task { await start(url: url, filenameHint: suggestedFilename) }
    }

    private func start(url: URL, filenameHint: String?) async {
        // Same URL already in flight (or paused)? Don't start a second copy.
        let alreadyActive: Bool = await MainActor.run {
            downloads.contains { d in
                guard d.sourceURL == url else { return false }
                switch d.state {
                case .probing, .downloading, .unsupportedFallback, .paused: return true
                case .completed, .failed: return false
                }
            }
        }
        if alreadyActive { return }

        let filename: String = filenameHint ?? url.lastPathComponent
        let destination: URL = blobStore.reservePath(for: filename)
        let download = MultipartDownload(sourceURL: url, suggestedFilename: filename, destinationURL: destination)

        await MainActor.run { downloads.insert(download, at: 0) }

        let probeResult = await probe(url: url)

        guard probeResult.supportsRanges, let total = probeResult.totalBytes, total > 0 else {
            await beginSingleStream(download: download, totalHint: probeResult.totalBytes)
            return
        }

        await MainActor.run {
            download.totalBytes = total
            download.state = .downloading
        }

        prepareSparseFile(at: destination, size: total)

        let ranges: [ClosedRange<Int64>] = splitRanges(total: total, parts: partCount)
        await MainActor.run {
            download.parts = ranges.enumerated().map { index, range in
                MultipartDownload.PartProgress(index: index, rangeStart: range.lowerBound, rangeEnd: range.upperBound)
            }
        }

        for (index, range) in ranges.enumerated() {
            beginPart(download: download, index: index, range: range)
        }
    }

    // MARK: Server capability probing

    /// Checks whether the server supports byte-range requests. Tries HEAD
    /// first (cheap, no body); some servers block HEAD, so it falls back
    /// to a 1-byte ranged GET and reads the Content-Range response.
    private func probe(url: URL) async -> (supportsRanges: Bool, totalBytes: Int64?) {
        var headRequest = URLRequest(url: url)
        headRequest.httpMethod = "HEAD"

        if let result = try? await URLSession.shared.data(for: headRequest),
           let http = result.1 as? HTTPURLResponse {
            let acceptsRanges: Bool = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased().contains("bytes")
            let length: Int64? = http.value(forHTTPHeaderField: "Content-Length").flatMap { Int64($0) }
            if acceptsRanges, let length = length, length > 0 {
                return (true, length)
            }
            if length != nil {
                return (false, length)
            }
        }

        var rangedRequest = URLRequest(url: url)
        rangedRequest.setValue("bytes=0-1", forHTTPHeaderField: "Range")

        if let result = try? await URLSession.shared.data(for: rangedRequest),
           let http = result.1 as? HTTPURLResponse {
            if http.statusCode == 206,
               let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
               let totalString = contentRange.split(separator: "/").last,
               let total = Int64(totalString) {
                return (true, total)
            }
            let length: Int64? = http.value(forHTTPHeaderField: "Content-Length").flatMap { Int64($0) }
            return (false, length)
        }

        return (false, nil)
    }

    private func splitRanges(total: Int64, parts: Int) -> [ClosedRange<Int64>] {
        let chunkSize: Int64 = total / Int64(parts)
        var ranges: [ClosedRange<Int64>] = []
        var start: Int64 = 0

        for index in 0..<parts {
            let isLast: Bool = index == parts - 1
            let end: Int64 = isLast ? total - 1 : start + chunkSize - 1
            ranges.append(start...end)
            start = end + 1
        }
        return ranges
    }

    // MARK: File preparation

    /// Creates an empty file and grows it to the final size up front
    /// (a sparse file on most filesystems), so every part can seek
    /// directly to its offset and write without needing the others
    /// to finish first.
    private func prepareSparseFile(at url: URL, size: Int64) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        if let handle = FileHandle(forWritingAtPath: url.path) {
            handle.truncateFile(atOffset: UInt64(size))
            handle.closeFile()
        }
    }

    // MARK: Multipart downloading

    private func beginPart(download: MultipartDownload, index: Int, range: ClosedRange<Int64>) {
        var request = URLRequest(url: download.sourceURL)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")

        guard let fileHandle = FileHandle(forWritingAtPath: download.destinationURL.path) else {
            Task { @MainActor in download.state = .failed("Couldn't open destination file for part \(index)") }
            return
        }
        fileHandle.seek(toFileOffset: UInt64(range.lowerBound))

        let task = session.dataTask(with: request)
        activeTasks[task.taskIdentifier] = PartContext(download: download, partIndex: index, fileHandle: fileHandle, task: task)
        task.resume()
    }

    /// Restarts a single part from wherever it left off (rangeStart +
    /// bytesReceived so far), rather than re-downloading from scratch.
    /// This is what makes resume-after-pause actually resume.
    private func resumePart(download: MultipartDownload, part: MultipartDownload.PartProgress) {
        let resumeOffset: Int64 = part.rangeStart + part.bytesReceived
        guard resumeOffset <= part.rangeEnd else { return }

        var request = URLRequest(url: download.sourceURL)
        request.setValue("bytes=\(resumeOffset)-\(part.rangeEnd)", forHTTPHeaderField: "Range")

        guard let fileHandle = FileHandle(forWritingAtPath: download.destinationURL.path) else {
            download.state = .failed("Couldn't reopen destination file to resume")
            return
        }
        fileHandle.seek(toFileOffset: UInt64(resumeOffset))

        let task = session.dataTask(with: request)
        activeTasks[task.taskIdentifier] = PartContext(download: download, partIndex: part.index, fileHandle: fileHandle, task: task)
        task.resume()
    }

    // MARK: Single-stream fallback (server doesn't support ranges)

    private func beginSingleStream(download: MultipartDownload, totalHint: Int64?) async {
        await MainActor.run {
            download.state = .unsupportedFallback
            if let total = totalHint, total > 0 {
                download.totalBytes = total
                download.parts = [MultipartDownload.PartProgress(index: 0, rangeStart: 0, rangeEnd: total - 1)]
            } else {
                download.parts = [MultipartDownload.PartProgress(index: 0, rangeStart: 0, rangeEnd: 0)]
            }
        }

        FileManager.default.createFile(atPath: download.destinationURL.path, contents: nil)
        guard let fileHandle = FileHandle(forWritingAtPath: download.destinationURL.path) else {
            await MainActor.run { download.state = .failed("Couldn't create destination file") }
            return
        }

        let task = session.dataTask(with: download.sourceURL)
        activeTasks[task.taskIdentifier] = PartContext(download: download, partIndex: 0, fileHandle: fileHandle, task: task)
        task.resume()
    }

    // MARK: Control

    /// Cancels every in-flight task for this download WITHOUT discarding
    /// progress — each part keeps its bytesReceived so resume() can pick
    /// up exactly where it left off.
    func pause(_ download: MultipartDownload) {
        guard download.state == .downloading || download.state == .unsupportedFallback else { return }
        let matching = activeTasks.values.filter { $0.download.id == download.id }
        for context in matching {
            context.task.cancel()
        }
        download.state = .paused
    }

    /// Restarts only the incomplete parts, each from its own saved offset.
    func resume(_ download: MultipartDownload) {
        guard download.state == .paused else { return }
        download.state = download.isMultipart ? .downloading : .unsupportedFallback
        for part in download.parts where !part.isComplete {
            resumePart(download: download, part: part)
        }
    }

    func togglePause(_ download: MultipartDownload) {
        switch download.state {
        case .downloading, .unsupportedFallback:
            pause(download)
        case .paused:
            resume(download)
        default:
            break
        }
    }

    /// Fully cancels and discards a download — unlike pause(), this does
    /// not preserve progress.
    func cancel(_ download: MultipartDownload) {
        let matching = activeTasks.values.filter { $0.download.id == download.id }
        for context in matching {
            context.task.cancel()
        }
    }

    func remove(_ download: MultipartDownload) {
        cancel(download)
        downloads.removeAll { $0.id == download.id }
    }
}

// MARK: - URLSessionDataDelegate

extension MultipartDownloadEngine: URLSessionDataDelegate {

    /// Required: without explicitly allowing the response, no data
    /// ever arrives at didReceive(data:) — a classic URLSession gotcha.
    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let context = activeTasks[dataTask.taskIdentifier],
           context.download.totalBytes == 0,
           let http = response as? HTTPURLResponse,
           let length = http.value(forHTTPHeaderField: "Content-Length").flatMap({ Int64($0) }) {
            let download = context.download
            Task { @MainActor in
                download.totalBytes = length
                if let idx = download.parts.firstIndex(where: { $0.index == context.partIndex }) {
                    download.parts[idx] = MultipartDownload.PartProgress(index: context.partIndex, rangeStart: 0, rangeEnd: length - 1)
                }
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let context = activeTasks[dataTask.taskIdentifier] else { return }
        context.fileHandle.write(data)

        let bytesReceived: Int64 = Int64(data.count)
        let download = context.download
        let partIndex = context.partIndex

        Task { @MainActor in
            if let idx = download.parts.firstIndex(where: { $0.index == partIndex }) {
                download.parts[idx].bytesReceived += bytesReceived
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let context = activeTasks[task.taskIdentifier] else { return }
        context.fileHandle.closeFile()
        activeTasks.removeValue(forKey: task.taskIdentifier)

        let download = context.download
        let partIndex = context.partIndex
        let blobStore = self.blobStore

        Task { @MainActor in
            if let error = error {
                let nsError = error as NSError
                if nsError.code == NSURLErrorCancelled {
                    // This is a pause (or explicit cancel), not a failure —
                    // bytesReceived is preserved as-is so resume() can
                    // continue from here. Nothing further to do.
                    return
                }
                download.state = .failed(error.localizedDescription)
                return
            }

            if let idx = download.parts.firstIndex(where: { $0.index == partIndex }) {
                download.parts[idx].isComplete = true
                download.parts[idx].bytesReceived = download.parts[idx].rangeSize
            }

            let allComplete: Bool = download.parts.allSatisfy { $0.isComplete }
            if allComplete {
                download.state = .completed
                blobStore.registerCompleted(download)
            }
        }
    }
}
