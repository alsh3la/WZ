//
//  DownloadResumeHelper.swift
//  Grim
//
//  Created by rs on 17/11/2026.
//


//
//  DownloadResumeHelper.swift
//  Grim
//
//  Makes MultipartDownloadEngine downloads survive real life:
//
//   • Network drops   – timeouts / lost connection / offline no longer delete the partial file.
//                       The download pauses with its progress and retries on its own
//                       (2s, 5s, 15s, 30s, 60s), or the moment the network comes back.
//   • Background      – keeps downloading for the time iOS allows after leaving the app, then
//                       pauses cleanly (progress saved) and resumes when you come back.
//   • Relaunch / kill – in-flight downloads are snapshotted to disk every few seconds; on the
//                       next launch they come back (paused) and continue from their saved offsets.
//   • Changed files   – the engine sends If-Range with the file's ETag / Last-Modified, so a file
//                       replaced on the server is detected instead of corrupting the download.
//
//  The engine stays Foundation-only; UIKit / Network live here.
//

import Foundation
import UIKit
import Network

@MainActor
final class DownloadResumeHelper {

    // MARK: Setup

    /// One helper per app: a second engine (standalone view) doesn't get one, so two engines
    /// never restore the same file or overwrite each other's snapshot.
    private static weak var current: DownloadResumeHelper?

    static func attach(to engine: MultipartDownloadEngine) -> DownloadResumeHelper? {
        guard current == nil else { return nil }
        let helper = DownloadResumeHelper(engine: engine)
        current = helper
        return helper
    }

    private weak var engine: MultipartDownloadEngine?
    private let monitor = NWPathMonitor()
    private var online = true
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var retryTasks: [UUID: Task<Void, Never>] = [:]
    private var observers: [NSObjectProtocol] = []
    private var ticks = 0
    private var saveQueued = false

    /// Waits between automatic retries. After the last one the download stays paused (tap ▶).
    static let retryDelays: [Double] = [2, 5, 15, 30, 60]

    private init(engine: MultipartDownloadEngine) {
        self.engine = engine
        restore()

        monitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(ok) }
        }
        monitor.start(queue: DispatchQueue(label: "grim.download.resume.network"))

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enteredBackground() }
        })
        observers.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enteringForeground() }
        })
        observers.append(nc.addObserver(forName: UIApplication.willTerminateNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        })
    }

    deinit {
        monitor.cancel()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: Engine hooks (callable from any context)

    /// Called by the engine's 1-second sampler.
    nonisolated func tick() {
        Task { @MainActor [weak self] in self?.handleTick() }
    }

    /// Coalesced snapshot write after a state change.
    nonisolated func setNeedsSave() {
        Task { @MainActor [weak self] in
            guard let self, !self.saveQueued else { return }
            self.saveQueued = true
            try? await Task.sleep(nanoseconds: 300_000_000)
            self.saveQueued = false
            self.save()
        }
    }

    /// Network errors worth retrying. Anything else (HTTP errors, disk full, …) still fails.
    nonisolated static func isTransient(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet,
                NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
                NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed, NSURLErrorCallIsActive,
                NSURLErrorBackgroundSessionWasDisconnected].contains(ns.code)
    }

    // MARK: Transient failure → pause + retry

    func handleTransientFailure(_ download: MultipartDownload, error: Error) {
        // Several parts can drop at once: only the first one schedules the retry.
        if download.state == .paused && download.autoResume { return }

        download.state = .paused
        download.autoResume = true
        download.retryCount += 1

        guard download.retryCount <= Self.retryDelays.count else {
            download.autoResume = false
            download.note = "Stopped after \(Self.retryDelays.count) retries · tap ▶ to resume"
            save()
            return
        }
        if online {
            let delay = Self.retryDelays[download.retryCount - 1]
            download.note = "Connection dropped · retrying in \(Int(delay))s"
            scheduleRetry(download, after: delay)
        } else {
            download.note = "Waiting for network…"
        }
        save()
    }

    private func scheduleRetry(_ download: MultipartDownload, after seconds: Double) {
        retryTasks[download.id]?.cancel()
        retryTasks[download.id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.retryTasks[download.id] = nil
            self.autoResumeIfReady(download)
        }
    }

    private func autoResumeIfReady(_ download: MultipartDownload) {
        guard let engine, online,
              download.state == .paused, download.autoResume,
              engine.downloads.contains(where: { $0.id == download.id }) else { return }
        engine.resume(download)
        download.autoResume = false      // running again; a new drop sets it back
    }

    // MARK: Network

    private func networkChanged(_ ok: Bool) {
        let cameBack = ok && !online
        online = ok
        guard let engine else { return }
        if !ok {
            for d in engine.downloads where d.state == .paused && d.autoResume {
                d.note = "Waiting for network…"
            }
            return
        }
        if cameBack {
            // Stagger a little so several downloads don't hit the network in the same instant.
            for (i, d) in engine.downloads.filter({ $0.state == .paused && $0.autoResume }).enumerated() {
                retryTasks[d.id]?.cancel()
                d.note = "Network back · resuming"
                scheduleRetry(d, after: 0.6 + Double(i) * 0.4)
            }
        }
    }

    // MARK: Background

    private var activeDownloads: [MultipartDownload] {
        engine?.downloads.filter { $0.state == .downloading || $0.state == .unsupportedFallback } ?? []
    }

    private func enteredBackground() {
        save()
        guard bgTask == .invalid, !activeDownloads.isEmpty else { return }
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "Downloads") { [weak self] in
            MainActor.assumeIsolated { self?.suspendForBackground() }
        }
    }

    /// iOS is about to suspend the app: stop cleanly so the saved offsets are exact.
    private func suspendForBackground() {
        if let engine {
            for d in activeDownloads {
                engine.pause(d)
                d.autoResume = true
                d.note = "Paused in background · resumes when you return"
            }
        }
        save()
        endBackgroundTask()
    }

    private func enteringForeground() {
        endBackgroundTask()
        guard let engine, online else { return }
        for (i, d) in engine.downloads.filter({ $0.state == .paused && $0.autoResume }).enumerated() {
            d.note = "Resuming…"
            scheduleRetry(d, after: 0.3 + Double(i) * 0.3)
        }
    }

    private func endBackgroundTask() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }

    private func handleTick() {
        ticks += 1
        if ticks % 5 == 0, !activeDownloads.isEmpty { save() }          // offsets every 5 s
        if bgTask != .invalid, activeDownloads.isEmpty { save(); endBackgroundTask() }   // finished in background
    }

    // MARK: Snapshot (Application Support/DownloadResume.json)

    private struct Snapshot: Codable {
        struct Part: Codable {
            let index: Int
            let start: Int64
            let end: Int64
            let received: Int64
            let done: Bool
        }
        let url: URL
        let filename: String
        let relativePath: String       // inside Documents (the container path changes between installs)
        let headers: [String: String]
        let total: Int64
        let parts: [Part]
        let validator: String?
        let running: Bool              // was downloading (or auto-paused) → continues after relaunch
    }

    private static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private static var snapshotURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("DownloadResume.json")
    }

    func save() {
        guard let engine else { return }
        let docs = Self.documents.standardizedFileURL.path
        let snaps: [Snapshot] = engine.downloads.compactMap { d in
            guard !d.isLocal, !d.parts.isEmpty else { return nil }
            switch d.state {
            case .downloading, .unsupportedFallback, .paused: break
            case .probing, .completed, .failed: return nil
            }
            let path = d.destinationURL.standardizedFileURL.path
            guard path.hasPrefix(docs + "/") else { return nil }
            return Snapshot(
                url: d.sourceURL,
                filename: d.suggestedFilename,
                relativePath: String(path.dropFirst(docs.count + 1)),
                headers: d.requestHeaders,
                total: d.totalBytes,
                parts: d.parts.map { .init(index: $0.index, start: $0.rangeStart, end: $0.rangeEnd,
                                           received: min($0.bytesReceived, $0.rangeSize), done: $0.isComplete) },
                validator: d.validator,
                running: d.state != .paused || d.autoResume)
        }
        let url = Self.snapshotURL
        guard !snaps.isEmpty, let data = try? JSONEncoder().encode(snaps) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        // Headers can carry the page's cookies: keep them out of reach while the device is locked.
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func restore() {
        guard let engine,
              let data = try? Data(contentsOf: Self.snapshotURL),
              let snaps = try? JSONDecoder().decode([Snapshot].self, from: data) else { return }
        let fm = FileManager.default
        var restored: [MultipartDownload] = []

        for s in snaps {
            let dest = Self.documents.appendingPathComponent(s.relativePath)
            guard fm.fileExists(atPath: dest.path),
                  !engine.downloads.contains(where: { $0.sourceURL == s.url }) else { continue }
            let multipart = s.parts.count > 1
            if multipart {
                // The preallocated file must still be exactly the full size, or the offsets mean nothing.
                let size = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? -1
                guard size == s.total else { try? fm.removeItem(at: dest); continue }
            }
            let d = MultipartDownload(sourceURL: s.url, suggestedFilename: s.filename, destinationURL: dest)
            d.requestHeaders = s.headers
            d.totalBytes = s.total
            d.validator = s.validator
            d.parts = s.parts.map {
                MultipartDownload.PartProgress(index: $0.index, rangeStart: $0.start, rangeEnd: $0.end,
                                               bytesReceived: $0.received, isComplete: $0.done)
            }
            d.lastSampledBytes = d.parts.reduce(0) { $0 + $1.bytesReceived }
            d.state = .paused
            d.autoResume = s.running
            d.note = s.running ? "Resuming after restart…" : "Interrupted · tap ▶ to resume"
            restored.append(d)
        }
        guard !restored.isEmpty else { return }
        engine.downloads.append(contentsOf: restored)

        for (i, d) in restored.enumerated() where d.autoResume {
            scheduleRetry(d, after: 1.0 + Double(i) * 0.4)
        }
    }
}