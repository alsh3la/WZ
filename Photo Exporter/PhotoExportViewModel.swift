//
//  PhotoExportViewModel.swift
//  Photo Export: orchestrates PhotoLibraryExportService + ZipExportEngine
//  and publishes a single PhotoExportState the view renders from.
//

import Foundation
import Photos
import UIKit

@MainActor
final class PhotoExportViewModel: ObservableObject {

    @Published var selectedAlbum: PhotoExportAlbum = .allPhotos
    @Published var availableAlbums: [PhotoExportAlbum] = [.allPhotos]
    @Published var settings = PhotoExportSettings()
    @Published var state: PhotoExportState = .idle
    @Published var estimate: PhotoExportEstimate?
    @Published private(set) var lastProgress: PhotoExportProgress?

    private let libraryService = PhotoLibraryExportService()
    private var exportTask: Task<Void, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    // MARK: Lifecycle

    func onAppear() {
        Task { await loadAlbums() }
        Task { await refreshEstimate() }
    }

    func loadAlbums() async {
        availableAlbums = await libraryService.fetchAlbums()
    }

    func selectAlbum(_ album: PhotoExportAlbum) {
        selectedAlbum = album
        Task { await refreshEstimate() }
    }

    func settingsDidChange() {
        Task { await refreshEstimate() }
    }

    // MARK: Estimation

    func refreshEstimate() async {
        state = .estimating
        let assets = libraryService.fetchAssets(album: selectedAlbum, settings: settings)
        let result = await libraryService.estimateSize(for: assets, skipICloudOnly: settings.skipICloudOnlyMedia)
        estimate = result
        state = .ready(result)
    }

    // MARK: Export

    func startExport() {
        guard case .ready(let currentEstimate) = state, currentEstimate.itemCount > 0 else { return }
        exportTask = Task { await runExport(estimate: currentEstimate) }
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    private func runExport(estimate: PhotoExportEstimate) async {
        let authorized = await libraryService.requestAuthorization()
        guard authorized else {
            state = .failed(PhotoExportError.libraryAccessDenied.localizedDescription)
            return
        }

        beginBackgroundTaskIfNeeded()
        if settings.keepScreenAwake {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        defer {
            if settings.keepScreenAwake {
                UIApplication.shared.isIdleTimerDisabled = false
            }
            endBackgroundTaskIfNeeded()
        }

        do {
            let assets = libraryService.fetchAssets(album: selectedAlbum, settings: settings)
            guard assets.count > 0 else { throw PhotoExportError.noAssetsToExport }

            let scratchDir = try makeScratchDirectory()
            defer { try? FileManager.default.removeItem(at: scratchDir) }

            let outputDir = try makeOutputDirectory()
            let engine = ZipExportEngine(outputDirectory: outputDir, baseName: exportBaseName())
            let plan = ZipExportEngine.PartPlan(
                targetBytesPerPart: max(estimate.totalBytes / Int64(settings.parts.rawValue), 1),
                totalParts: settings.parts.rawValue
            )

            var progress = PhotoExportProgress(
                completedItems: 0,
                totalItems: assets.count,
                currentPartIndex: 1,
                totalParts: settings.parts.rawValue
            )
            state = .exporting(progress)

            for index in 0..<assets.count {
                try Task.checkCancellation()
                let asset = assets.object(at: index)

                do {
                    if let written = try await libraryService.writeResource(
                        for: asset,
                        skipICloudOnly: settings.skipICloudOnlyMedia,
                        to: scratchDir
                    ) {
                        try engine.addFile(at: written.url, entryName: written.entryName, plan: plan)
                        progress.bytesWritten += fileSize(at: written.url)
                        try? FileManager.default.removeItem(at: written.url)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // One asset failing (transient iCloud/network error, an
                    // unreadable resource, etc.) shouldn't abort a 1,000+ item
                    // export — skip it and keep going.
                    progress.skippedItems += 1
                }

                progress.completedItems += 1
                lastProgress = progress
                state = .exporting(progress)
            }

            state = .finished(engine.finish())
        } catch is CancellationError {
            state = .cancelled
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: Directories

    private func makeScratchDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoExportScratch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeOutputDirectory() throws -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = documents.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func exportBaseName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return "Photo Export \(formatter.string(from: Date()))"
    }

    private func fileSize(at url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? 0
    }

    // MARK: Background Task

    private func beginBackgroundTaskIfNeeded() {
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "PhotoExport") { [weak self] in
            self?.endBackgroundTaskIfNeeded()
        }
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }
}
