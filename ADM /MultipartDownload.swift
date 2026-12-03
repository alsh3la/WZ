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
//  Resume support lives in DownloadResumeHelper.swift: validators (If-Range), transient-error
//  retries, background grace period, and a JSON snapshot so downloads survive a relaunch.
//

import Foundation

// MARK: - Models

final class MultipartDownload: ObservableObject, Identifiable {
    let id = UUID()
    let sourceURL: URL
    @Published var suggestedFilename: String
    @Published var destinationURL: URL
    var didRegisterCompletion = false
    let dateStarted: Date = Date()
    /// UA / Referer / Cookie captured from the web view so the re-fetch looks like the page's own request.
    var requestHeaders: [String: String] = [:]

    @Published var totalBytes: Int64 = 0
    @Published var parts: [PartProgress] = []
    @Published var state: DownloadState = .probing
    @Published var speedHistory: [Double] = []

    /// Used internally by the engine's 1-second sampling timer to compute
    /// bytes/sec deltas. Not published — it's bookkeeping, not UI state.
    var lastSampledBytes: Int64 = 0

    /// True when WKWebView (not the engine) is writing the file: no pause/resume.
    var isLocal: Bool = false

    // MARK: Resume helper (DownloadResumeHelper.swift)

    /// Strong ETag or Last-Modified of the file. Sent as `If-Range` on resume, so a file that
    /// changed on the server is never stitched together from two different versions.
    var validator: String?
    /// Short status line under the row ("Waiting for network…", "Retrying in 5s").
    @Published var note: String?
    /// Paused by the helper (network drop, background, relaunch), not by the person: resumes on its own.
    var autoResume: Bool = false
    /// Consecutive automatic retries since the last received byte.
    var retryCount: Int = 0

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

    /// Mean of the last 3 one-second samples: a single stalled sample no longer
    /// shows 0 B/s or sends the ETA to infinity.
    var currentSpeed: Double {
        let recent = speedHistory.suffix(3)
        guard !recent.isEmpty else { return 0 }
        return recent.reduce(0, +) / Double(recent.count)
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
    private let reserveLock = NSLock()

    private init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        downloadsDirectory = documents.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
    }

    /// Returns a collision-free destination path for a given filename,
    /// appending "-1", "-2", etc. if a file with that name already exists.
    func reservePath(for filename: String) -> URL {
        // Strip path separators etc. (a name like "a/b" or "/" used to resolve to the folder itself).
        let illegal = CharacterSet(charactersIn: "/\\:?*\"<>|").union(.controlCharacters)
        var safe = filename.components(separatedBy: illegal).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if safe == "." || safe == ".." { safe = "" }
        if safe.count > 120 { safe = String(safe.suffix(120)) }
        let cleanName: String = safe.isEmpty ? "download-\(UUID().uuidString.prefix(6))" : safe
        let baseName: String = (cleanName as NSString).deletingPathExtension
        let ext: String = (cleanName as NSString).pathExtension

        // Lock + placeholder: the real file doesn't exist until after the probe
        // round-trip, so concurrent callers with the same name all got the same
        // path. Creating the file here makes the reservation visible to the next caller.
        reserveLock.lock()
        defer { reserveLock.unlock() }

        var candidate: URL = downloadsDirectory.appendingPathComponent(cleanName)
        var counter: Int = 1

        while FileManager.default.fileExists(atPath: candidate.path) {
            let newName: String = ext.isEmpty ? "\(baseName)-\(counter)" : "\(baseName)-\(counter).\(ext)"
            candidate = downloadsDirectory.appendingPathComponent(newName)
            counter += 1
        }
        FileManager.default.createFile(atPath: candidate.path, contents: nil)
        return candidate
    }

    func registerCompleted(_ download: MultipartDownload) {
        guard !download.didRegisterCompletion else { return }
        download.didRegisterCompletion = true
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

    /// Set by the browser. Called (on the main thread) when the server refuses our own
    /// re-fetch (401/403/429/451) or answers with a web page instead of the file, so WebKit
    /// can try with its own cookies / TLS stack. `referer` is the page the link came from.
    var webFallback: ((_ url: URL, _ referer: String?) -> Void)?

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
    /// activeTasks is touched from three places at once: the start() task pool (beginPart),
    /// the session's delegate queue (every callback) and the main thread (pause / cancel / remove).
    private let tasksLock = NSLock()

    private func store(_ context: PartContext) {
        tasksLock.lock(); defer { tasksLock.unlock() }
        activeTasks[context.task.taskIdentifier] = context
    }
    private func partContext(for taskID: Int) -> PartContext? {
        tasksLock.lock(); defer { tasksLock.unlock() }
        return activeTasks[taskID]
    }
    private func takeContext(for taskID: Int) -> PartContext? {
        tasksLock.lock(); defer { tasksLock.unlock() }
        return activeTasks.removeValue(forKey: taskID)
    }
    private func contexts(of download: MultipartDownload) -> [PartContext] {
        tasksLock.lock(); defer { tasksLock.unlock() }
        return activeTasks.values.filter { $0.download.id == download.id }
    }
    private var samplingTimer: Timer?
    /// Persists / restores in-flight downloads, retries after network drops, keeps going briefly
    /// in the background. Only the first engine created gets one (two engines would fight over the file).
    var resumeHelper: DownloadResumeHelper?
    private let enqueueLock = NSLock()
    private var recentEnqueues: [String: Date] = [:]

    /// Re-fetch attempts for parts the server ended early (main actor only).
    private var shortPartRetries: [String: Int] = [:]

    /// Free space for user files, as iOS reports it for important downloads.
    static func freeSpace() -> Int64? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = values.volumeAvailableCapacityForImportantUsage, free > 0 else { return nil }
        return free
    }

    init(partCount: Int = 4) {
        self.partCount = partCount
        super.init()
        let config = URLSessionConfiguration.default
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        startSpeedSampling()
        Task { @MainActor [weak self] in
            guard let self, self.resumeHelper == nil else { return }
            self.resumeHelper = DownloadResumeHelper.attach(to: self)
        }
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
        resumeHelper?.tick()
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
    func enqueue(url: URL, suggestedFilename: String? = nil, headers: [String: String] = [:]) {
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

        Task { await start(url: url, filenameHint: suggestedFilename, headers: headers) }
    }

    private func start(url: URL, filenameHint: String?, headers: [String: String]) async {
        // "Already in flight?" check, path reservation and list insert happen in ONE main-actor step.
        // They used to be separate awaits, so two starts for the same URL could both pass the check
        // before either one was in the list, which produced duplicate rows.
        let filename: String = filenameHint ?? url.lastPathComponent
        let created: MultipartDownload? = await MainActor.run {
            let alreadyActive = downloads.contains { d in
                guard d.sourceURL == url else { return false }
                switch d.state {
                case .probing, .downloading, .unsupportedFallback, .paused: return true
                case .completed, .failed: return false
                }
            }
            if alreadyActive { return nil }
            let destination: URL = blobStore.reservePath(for: filename)
            let d = MultipartDownload(sourceURL: url, suggestedFilename: filename, destinationURL: destination)
            d.requestHeaders = headers
            downloads.insert(d, at: 0)
            return d
        }
        guard let download = created else { return }

        let probeResult = await probe(url: url, headers: headers)

        // No name from the browser: prefer the server's Content-Disposition over the URL tail.
        if filenameHint == nil, let name = probeResult.filename, !name.isEmpty {
            let better = blobStore.reservePath(for: name)
            blobStore.delete(download.destinationURL)   // empty placeholder from the first reservation
            await MainActor.run {
                download.suggestedFilename = better.lastPathComponent
                download.destinationURL = better
            }
        }

        // Not enough room on the device: fail now, before writing a huge sparse file.
        if let total = probeResult.totalBytes, total > 0, let free = Self.freeSpace(), total > free {
            let need = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            let have = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            blobStore.delete(download.destinationURL)
            await MainActor.run { download.state = .failed("Not enough storage: needs \(need), \(have) free") }
            return
        }

        guard probeResult.supportsRanges, let total = probeResult.totalBytes, total > 0 else {
            await beginSingleStream(download: download, totalHint: probeResult.totalBytes)
            return
        }

        await MainActor.run {
            download.totalBytes = total
            download.state = .downloading
        }

        prepareSparseFile(at: download.destinationURL, size: total)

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
    private func applyHeaders(_ headers: [String: String], to request: inout URLRequest) {
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        // Content-Length is the encoded size; a gzip'd body would overrun the preallocated ranges.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    }

    private func dispositionName(_ http: HTTPURLResponse) -> String? {
        let cd = (http.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased()
        return cd.contains("filename") ? http.suggestedFilename : nil
    }

    private func probe(url: URL, headers: [String: String]) async -> (supportsRanges: Bool, totalBytes: Int64?, filename: String?) {
        var filename: String?
        var headRequest = URLRequest(url: url)
        headRequest.httpMethod = "HEAD"
        applyHeaders(headers, to: &headRequest)

        if let result = try? await URLSession.shared.data(for: headRequest),
           let http = result.1 as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
            filename = dispositionName(http)
            let acceptsRanges: Bool = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased().contains("bytes")
            let length: Int64? = http.value(forHTTPHeaderField: "Content-Length").flatMap { Int64($0) }
            if acceptsRanges, let length = length, length > 0 {
                return (true, length, filename)
            }
            if length != nil {
                return (false, length, filename)
            }
        }

        var rangedRequest = URLRequest(url: url)
        applyHeaders(headers, to: &rangedRequest)
        rangedRequest.setValue("bytes=0-1", forHTTPHeaderField: "Range")

        // bytes(for:) hands back headers first; cancel so a server that ignores
        // Range doesn't stream the whole file into memory just to be probed.
        if let (bytes, response) = try? await URLSession.shared.bytes(for: rangedRequest),
           let http = response as? HTTPURLResponse {
            defer { bytes.task.cancel() }
            filename = filename ?? dispositionName(http)
            if http.statusCode == 206,
               let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
               let totalString = contentRange.split(separator: "/").last,
               let total = Int64(totalString) {
                return (true, total, filename)
            }
            let length: Int64? = http.value(forHTTPHeaderField: "Content-Length").flatMap { Int64($0) }
            return (false, length, filename)
        }

        return (false, nil, filename)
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
        applyHeaders(download.requestHeaders, to: &request)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")

        guard let fileHandle = FileHandle(forWritingAtPath: download.destinationURL.path) else {
            Task { @MainActor in download.state = .failed("Couldn't open destination file for part \(index)") }
            return
        }
        fileHandle.seek(toFileOffset: UInt64(range.lowerBound))

        let task = session.dataTask(with: request)
        store(PartContext(download: download, partIndex: index, fileHandle: fileHandle, task: task))
        task.resume()
    }

    /// Restarts a single part from wherever it left off (rangeStart +
    /// bytesReceived so far), rather than re-downloading from scratch.
    /// This is what makes resume-after-pause actually resume.
    private func resumePart(download: MultipartDownload, part: MultipartDownload.PartProgress) {
        // A single-stream download (server without range support, or unknown size) can't continue a
        // partial file: a Range request would be ignored (HTTP 200) and the whole file written at the
        // wrong offset. It starts over from byte 0 instead.
        let restart: Bool = !download.isMultipart
        let resumeOffset: Int64 = restart ? 0 : part.rangeStart + part.bytesReceived
        guard restart || resumeOffset <= part.rangeEnd else { return }

        var request = URLRequest(url: download.sourceURL)
        applyHeaders(download.requestHeaders, to: &request)
        if !restart {
            request.setValue("bytes=\(resumeOffset)-\(part.rangeEnd)", forHTTPHeaderField: "Range")
            // Changed on the server since we started? Then it answers 200 (whole new file) instead of 206,
            // and didReceive(response:) rejects it rather than mixing old and new bytes.
            if let validator = download.validator { request.setValue(validator, forHTTPHeaderField: "If-Range") }
        }

        guard let fileHandle = FileHandle(forWritingAtPath: download.destinationURL.path) else {
            download.state = .failed("Couldn't reopen destination file to resume")
            return
        }
        if restart {
            fileHandle.truncateFile(atOffset: 0)
            if let idx = download.parts.firstIndex(where: { $0.index == part.index }) {
                download.parts[idx].bytesReceived = 0
            }
            download.lastSampledBytes = 0
        }
        fileHandle.seek(toFileOffset: UInt64(resumeOffset))

        let task = session.dataTask(with: request)
        store(PartContext(download: download, partIndex: part.index, fileHandle: fileHandle, task: task))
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

        var request = URLRequest(url: download.sourceURL)
        applyHeaders(download.requestHeaders, to: &request)
        let task = session.dataTask(with: request)
        store(PartContext(download: download, partIndex: 0, fileHandle: fileHandle, task: task))
        task.resume()
    }

    /// True when this URL is already being downloaded (by the engine or by WebKit) or was
    /// started seconds ago. Used to drop the second copy when a page fires the same download twice.
    func hasRecentDownload(of url: URL) -> Bool {
        let now = Date()
        return downloads.contains { d in
            guard d.sourceURL == url else { return false }
            switch d.state {
            case .probing, .downloading, .unsupportedFallback, .paused: return true
            case .completed: return now.timeIntervalSince(d.dateStarted) < 10
            case .failed: return false
            }
        }
    }

    // MARK: Rejecting bad responses

    /// Stops a download whose response can't be trusted, removes the partial file and either
    /// hands the link to WebKit (`retryInWebKit`) or marks it failed with a readable reason.
    /// Several parts can be rejected at the same moment; only the first one acts.
    private func rejectDownload(_ download: MultipartDownload, reason: String, retryInWebKit: Bool) {
        for c in contexts(of: download) { c.task.cancel() }
        Task { @MainActor in
            guard self.downloads.contains(where: { $0.id == download.id }) else { return }
            if case .failed = download.state { return }
            if download.state == .completed { return }
            try? FileManager.default.removeItem(at: download.destinationURL)   // sparse / partial file
            if retryInWebKit, let fallback = self.webFallback {
                let url = download.sourceURL
                let referer = download.requestHeaders["Referer"]
                self.remove(download)
                fallback(url, referer)
            } else {
                download.state = .failed(reason)
            }
        }
    }

    private static let pageExtensions: Set<String> = ["html", "htm", "xhtml", "shtml", "php", "asp", "aspx", "jsp"]

    /// True when the server sent an HTML page but the file we asked for isn't one.
    static func isUnexpectedWebPage(_ http: HTTPURLResponse, filename: String) -> Bool {
        let mime = (http.mimeType ?? "").lowercased()
        guard mime == "text/html" || mime == "application/xhtml+xml" else { return false }
        let ext = (filename as NSString).pathExtension.lowercased()
        return !pageExtensions.contains(ext)
    }

    static func describe(httpStatus code: Int) -> String {
        switch code {
        case 200:      return "The server ignored the byte-range request (HTTP 200)"
        case 401:      return "Login required (HTTP 401)"
        case 403:      return "Access denied by the server (HTTP 403)"
        case 404:      return "File not found (HTTP 404)"
        case 410:      return "This link has expired (HTTP 410)"
        case 416:      return "The server rejected the byte range (HTTP 416)"
        case 429:      return "Too many requests, try again later (HTTP 429)"
        case 500...599: return "Server error (HTTP \(code))"
        default:       return "Server replied HTTP \(code)"
        }
    }

    static func describe(error: Error) -> String {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch ns.code {
        case NSURLErrorNotConnectedToInternet:      return "No internet connection"
        case NSURLErrorTimedOut:                    return "The connection timed out"
        case NSURLErrorNetworkConnectionLost:       return "The connection was lost"
        case NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed:             return "Couldn't find the server"
        case NSURLErrorCannotConnectToHost:         return "Couldn't connect to the server"
        case NSURLErrorSecureConnectionFailed,
             NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateHasUnknownRoot: return "Secure connection failed"
        default:                                    return error.localizedDescription
        }
    }

    // MARK: Control

    /// Cancels every in-flight task for this download WITHOUT discarding
    /// progress — each part keeps its bytesReceived so resume() can pick
    /// up exactly where it left off.
    func pause(_ download: MultipartDownload) {
        guard download.state == .downloading || download.state == .unsupportedFallback, !download.isLocal else { return }
        for context in contexts(of: download) {
            context.task.cancel()
        }
        download.state = .paused
        download.autoResume = false          // the helper sets it back when it is the one pausing
        download.note = nil
        resumeHelper?.setNeedsSave()
    }

    /// Restarts only the incomplete parts, each from its own saved offset.
    func resume(_ download: MultipartDownload) {
        guard download.state == .paused else { return }
        if download.isMultipart {
            // A part whose last bytes arrived just before the pause never got its completion
            // callback (it was cancelled). Left alone it can't be resumed (nothing left to request)
            // and the download would sit at 100% forever.
            for i in download.parts.indices where download.parts[i].bytesReceived >= download.parts[i].rangeSize {
                download.parts[i].isComplete = true
            }
            if download.parts.allSatisfy({ $0.isComplete }) {
                download.state = .completed
                blobStore.registerCompleted(download)
                return
            }
        }
        download.state = download.isMultipart ? .downloading : .unsupportedFallback
        download.note = nil
        for part in download.parts where !part.isComplete {
            resumePart(download: download, part: part)
        }
        resumeHelper?.setNeedsSave()
    }

    /// Failed → starts again from scratch with the same link, name and headers.
    /// Paused → plain resume.
    func retry(_ download: MultipartDownload) {
        if download.state == .paused { download.retryCount = 0; resume(download); return }
        guard case .failed = download.state, !download.isLocal else { return }
        let url = download.sourceURL
        let name = download.suggestedFilename
        let headers = download.requestHeaders
        remove(download)
        Task { await start(url: url, filenameHint: name, headers: headers) }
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
        for context in contexts(of: download) {
            context.task.cancel()
        }
    }

    func remove(_ download: MultipartDownload) {
        cancel(download)
        // A download that never finished must not leave its sparse / empty placeholder file behind:
        // it stays on disk, takes up the name, and the next attempt lands as "name-1.ext".
        if download.state != .completed, !download.isLocal {
            try? FileManager.default.removeItem(at: download.destinationURL)
        }
        downloads.removeAll { $0.id == download.id }
        resumeHelper?.setNeedsSave()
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
        // Reject error pages / ignored Range headers instead of writing them into the file.
        // (A 200 answer to a ranged part would write the WHOLE file at that part's offset.)
        if let context = partContext(for: dataTask.taskIdentifier), let http = response as? HTTPURLResponse {
            let download = context.download
            let code = http.statusCode
            let statusOK = download.isMultipart ? code == 206 : (200..<300).contains(code)
            // Many hosts answer 200 + a tiny HTML "link expired / access denied" page.
            let looksLikePage = Self.isUnexpectedWebPage(http, filename: download.suggestedFilename)
            if !statusOK || looksLikePage {
                // 200 to a ranged resume that carried If-Range = the file changed on the server.
                let changed = code == 200 && download.isMultipart && download.validator != nil
                let reason = statusOK
                    ? "The server sent a web page instead of the file (the link may have expired or need a login)"
                    : (changed ? "The file changed on the server since the download started. Tap Retry to download it again."
                               : Self.describe(httpStatus: code))
                let retryInWebKit = looksLikePage || [401, 403, 429, 451].contains(code)
                rejectDownload(download, reason: reason, retryInWebKit: retryInWebKit && !changed)
                completionHandler(.cancel)
                return
            }
            // Remember what identifies this version of the file (weak ETags aren't valid in If-Range).
            let etag = http.value(forHTTPHeaderField: "ETag").flatMap { $0.hasPrefix("W/") ? nil : $0 }
            if let validator = etag ?? http.value(forHTTPHeaderField: "Last-Modified") {
                Task { @MainActor in if download.validator == nil { download.validator = validator } }
            }
        }
        if let context = partContext(for: dataTask.taskIdentifier),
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
        guard let context = partContext(for: dataTask.taskIdentifier) else { return }
        let download = context.download
        // The old write(_:) raises an Objective-C exception on a full disk, which crashes the app.
        // The throwing version lets the download fail cleanly instead.
        do {
            try context.fileHandle.write(contentsOf: data)
        } catch {
            Task { @MainActor in
                if case .failed = download.state { return }
                download.state = .failed("Couldn't write the file. The device may be out of storage.")
                self.resumeHelper?.setNeedsSave()
            }
            for c in contexts(of: download) { c.task.cancel() }   // reported as cancelled: state stays .failed
            return
        }

        let bytesReceived: Int64 = Int64(data.count)
        let partIndex = context.partIndex

        Task { @MainActor in
            if let idx = download.parts.firstIndex(where: { $0.index == partIndex }) {
                download.parts[idx].bytesReceived += bytesReceived
            }
            if download.retryCount != 0 || download.note != nil {
                download.retryCount = 0
                download.note = nil
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let context = takeContext(for: task.taskIdentifier) else { return }
        context.fileHandle.closeFile()

        // One broken part makes the whole file unusable: stop the other parts too.
        if let error = error, (error as NSError).code != NSURLErrorCancelled {
            for c in contexts(of: context.download) { c.task.cancel() }
        }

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
                if case .failed = download.state { return }   // another part already reported it
                // Network hiccup: keep the partial file and every part's progress, retry on its own.
                if let helper = self.resumeHelper, DownloadResumeHelper.isTransient(error) {
                    helper.handleTransientFailure(download, error: error)
                    return
                }
                try? FileManager.default.removeItem(at: download.destinationURL)
                download.state = .failed(Self.describe(error: error))
                self.resumeHelper?.setNeedsSave()
                return
            }

            if let idx = download.parts.firstIndex(where: { $0.index == partIndex }) {
                let part = download.parts[idx]
                // The server closed a ranged part early without an error: fetch the rest instead of
                // calling a truncated file finished. Up to 3 tries per part.
                if download.isMultipart, part.bytesReceived < part.rangeSize {
                    let key = "\(download.id)#\(partIndex)"
                    let tries = self.shortPartRetries[key, default: 0]
                    if tries < 3 {
                        self.shortPartRetries[key] = tries + 1
                        download.note = "Part \(partIndex + 1) ended early, continuing…"
                        self.resumePart(download: download, part: part)
                    } else {
                        self.shortPartRetries[key] = nil
                        for c in self.contexts(of: download) { c.task.cancel() }
                        download.state = .failed("The server kept cutting the download short. Tap Retry.")
                        self.resumeHelper?.setNeedsSave()
                    }
                    return
                }
                self.shortPartRetries["\(download.id)#\(partIndex)"] = nil
                download.parts[idx].isComplete = true
                download.parts[idx].bytesReceived = download.parts[idx].rangeSize
            }

            let allComplete: Bool = download.parts.allSatisfy { $0.isComplete }
            if allComplete {
                let onDisk: Int64 = (try? FileManager.default.attributesOfItem(atPath: download.destinationURL.path)[.size] as? Int64) ?? 0
                if onDisk == 0 {
                    try? FileManager.default.removeItem(at: download.destinationURL)
                    download.state = .failed("The server sent an empty file")
                    return
                }
                if !download.isMultipart {
                    // Single stream: the real size is only known now (the header may be missing or compressed).
                    download.totalBytes = onDisk
                    download.parts = [MultipartDownload.PartProgress(index: 0, rangeStart: 0, rangeEnd: onDisk - 1,
                                                                     bytesReceived: onDisk, isComplete: true)]
                }
                download.state = .completed
                blobStore.registerCompleted(download)
                self.resumeHelper?.setNeedsSave()
            }
        }
    }
}
