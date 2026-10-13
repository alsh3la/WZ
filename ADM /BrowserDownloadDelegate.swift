//
//  BrowserDownloadDelegate.swift
//  Wz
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
        // reservePath guarantees the file doesn't exist yet (WKDownload requires that).
        let destination: URL = BlobStore.shared.reservePath(for: name)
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
        engine.finishLocalDownload(entry.model)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let entry = tracked.removeValue(forKey: ObjectIdentifier(download)) else { return }
        entry.progressSub?.cancel()
        engine.failLocalDownload(entry.model, message: error.localizedDescription)
    }
}

// MARK: - Engine hooks for downloads the engine didn't fetch itself

extension MultipartDownloadEngine {
    /// Adds a queue row for a download that WKWebView is writing to disk.
    /// Call on the main thread (WKDownloadDelegate callbacks already are).
    func beginLocalDownload(sourceURL: URL, filename: String, destination: URL, totalBytes: Int64) -> MultipartDownload {
        let model = MultipartDownload(sourceURL: sourceURL, suggestedFilename: filename, destinationURL: destination)
        model.state = .unsupportedFallback          // renders as a single stream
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