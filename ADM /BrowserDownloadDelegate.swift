//
//  BrowserDownloadDelegate.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  BrowserDownloadDelegate.swift
//  Handles downloads that only exist inside the web view — blob: and data:
//  URLs created by the page's own JavaScript (client-side converters,
//  exporters, canvas.toBlob, ffmpeg.wasm, etc.).
//
//  Why the old path failed: those URLs live in the page's memory. There is no
//  server, so URLSession (MultipartDownloadEngine) can't fetch them, and
//  WKWebView does nothing on its own unless you return `.download` and
//  implement WKDownloadDelegate. This file does that and mirrors the result
//  into the engine so it still shows up in the queue and history.
//
//  Requires iOS 14.5+ (WKDownload).
//

import Foundation
import WebKit
import Combine

final class BrowserDownloadDelegate: NSObject, WKDownloadDelegate {
    private let engine: MultipartDownloadEngine

    private struct Tracked {
        let model: MultipartDownload
        var progressSub: AnyCancellable?
    }
    private var tracked: [ObjectIdentifier: Tracked] = [:]

    init(engine: MultipartDownloadEngine) {
        self.engine = engine
    }

    // MARK: Destination

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let name: String = suggestedFilename.isEmpty ? "download" : suggestedFilename

        // The page (or the engine's fallback) may ask for the same file twice: keep only the first copy.
        if let requested = download.originalRequest?.url ?? response.url,
           engine.hasRecentDownload(of: requested) {
            completionHandler(nil)
            return
        }

        // Don't save an error response as if it were the file: show it as a failed download instead.
        if let problem = Self.rejection(for: response, filename: name),
           let source = download.originalRequest?.url ?? response.url {
            let stub = engine.beginLocalDownload(sourceURL: source, filename: name,
                                                 destination: Self.freshPath(for: name), totalBytes: 0)
            engine.failLocalDownload(stub, message: problem)
            completionHandler(nil)   // cancels the WKDownload
            return
        }
        // WKDownload requires that nothing exists at the destination.
        let destination: URL = Self.freshPath(for: name)
        let source: URL = download.originalRequest?.url ?? response.url ?? destination

        let model = engine.beginLocalDownload(
            sourceURL: source,
            filename: destination.lastPathComponent,
            destination: destination,
            totalBytes: response.expectedContentLength
        )

        let key = ObjectIdentifier(download)
        let sub = download.progress
            .publisher(for: \.completedUnitCount)
            .receive(on: DispatchQueue.main)
            .sink { [weak model] done in
                guard let model = model else { return }
                if model.parts.isEmpty {
                    // Size unknown up front: grow the total as bytes arrive.
                    model.totalBytes = max(model.totalBytes, done)
                } else {
                    model.parts[0].bytesReceived = done
                }
            }
        tracked[key] = Tracked(model: model, progressSub: sub)

        completionHandler(destination)
    }

    // MARK: Completion

    func downloadDidFinish(_ download: WKDownload) {
        guard let entry = tracked.removeValue(forKey: ObjectIdentifier(download)) else { return }
        entry.progressSub?.cancel()

        if let problem = Self.suspiciousStub(at: entry.model.destinationURL) {
            try? FileManager.default.removeItem(at: entry.model.destinationURL)
            engine.failLocalDownload(entry.model, message: problem)
            return
        }
        engine.finishLocalDownload(entry.model)
    }

    /// BlobStore.reservePath creates a 0-byte placeholder file to hold the name. WKDownload
    /// refuses to write onto an existing file and fails at once with "Cancelled", which is the
    /// 0 KB / x MB row. Reserve the unique name, then remove the placeholder.
    private static func freshPath(for name: String) -> URL {
        let url = BlobStore.shared.reservePath(for: name)
        try? FileManager.default.removeItem(at: url)
        return url
    }

    // MARK: Sanity checks

    /// HTTP errors, and HTML pages where a file was expected.
    private static func rejection(for response: URLResponse, filename: String) -> String? {
        guard let http = response as? HTTPURLResponse else { return nil }   // blob:/data: have no status
        if http.statusCode >= 400 { return MultipartDownloadEngine.describe(httpStatus: http.statusCode) }
        if MultipartDownloadEngine.isUnexpectedWebPage(http, filename: filename) {
            return "The server sent a web page instead of the file (the link may have expired or need a login)"
        }
        return nil
    }

    /// Plain-text formats are allowed to be small and look like text, so they are never judged by content.
    private static let textLikeExtensions: Set<String> = [
        "html", "htm", "xhtml", "txt", "json", "csv", "tsv", "xml", "svg", "md", "log",
        "js", "css", "ics", "vcf", "srt", "vtt", "yaml", "yml", "ini", "rtf"
    ]

    /// Catches the tiny error bodies hosts return with HTTP 200 (e.g. a 146-byte
    /// "expired" JSON or HTML stub saved under a .zip / .mp4 / .pdf name).
    private static func suspiciousStub(at url: URL) -> String? {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        if size == 0 { return "The page produced an empty file" }
        guard size < 4096,
              !textLikeExtensions.contains(url.pathExtension.lowercased()),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return nil }   // real binaries don't decode as UTF-8

        let lower = text.lowercased()
        let htmlMarkers = ["<html", "<!doctype", "<body"]
        let errorWords = ["access denied", "forbidden", "expired", "not found", "unauthorized", "error"]
        let isHTML = htmlMarkers.contains { lower.contains($0) }
        let isJSONError = lower.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{")
            && errorWords.contains { lower.contains($0) }
        guard isHTML || isJSONError else { return nil }

        let snippet = text.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(100)
        return "The server returned an error instead of the file: \(snippet)"
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let entry = tracked.removeValue(forKey: ObjectIdentifier(download)) else { return }
        entry.progressSub?.cancel()
        try? FileManager.default.removeItem(at: entry.model.destinationURL)   // don't leave a truncated file
        engine.failLocalDownload(entry.model, message: MultipartDownloadEngine.describe(error: error))
    }
}

// MARK: - Engine hooks for downloads the engine didn't fetch itself

extension MultipartDownloadEngine {
    /// Adds a queue row for a download that WKWebView is writing to disk.
    /// Call on the main thread (WKDownloadDelegate callbacks already are).
    func beginLocalDownload(sourceURL: URL, filename: String, destination: URL, totalBytes: Int64) -> MultipartDownload {
        let model = MultipartDownload(sourceURL: sourceURL, suggestedFilename: filename, destinationURL: destination)
        model.state = .unsupportedFallback          // renders as a single stream
        model.isLocal = true
        if totalBytes > 0 {
            model.totalBytes = totalBytes
            model.parts = [MultipartDownload.PartProgress(index: 0, rangeStart: 0, rangeEnd: totalBytes - 1)]
        }
        downloads.insert(model, at: 0)
        return model
    }

    func finishLocalDownload(_ model: MultipartDownload) {
        let size: Int64 = (try? FileManager.default.attributesOfItem(atPath: model.destinationURL.path)[.size] as? Int64) ?? model.totalBytes
        model.totalBytes = size
        if size > 0 {
            model.parts = [MultipartDownload.PartProgress(index: 0, rangeStart: 0, rangeEnd: size - 1,
                                                          bytesReceived: size, isComplete: true)]
        }
        model.state = .completed
        BlobStore.shared.registerCompleted(model)
    }

    func failLocalDownload(_ model: MultipartDownload, message: String) {
        model.state = .failed(message)
    }
}
