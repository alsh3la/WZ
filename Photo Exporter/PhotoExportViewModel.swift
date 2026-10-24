//
//  PhotoExportViewModel.swift
//  Photo Export: orchestrates PhotoLibraryExportService + ZipExportEngine
//  (+ ManifestStore / IncrementalPlanner for incremental backups) and
//  publishes a single PhotoExportState the view renders from.
//import Foundation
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

    /// Manifest for the current album + media type; nil means the first
    /// incremental run will be a full export.
    @Published private(set) var activeManifest: ExportManifest?

    private let libraryService = PhotoLibraryExportService()
    private let manifestStore = ManifestStore()
    private var exportTask: Task<Void, Never>?
    private var estimateTask: Task<Void, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    /// The manifest is rewritten whole on each save, so don't save too often.
    /// A crash loses at most this many records (they're re-exported next time).
    private static let saveInterval = 200

    // MARK: Lifecycle

    func onAppear() {
        Task { await loadAlbums() }
        scheduleEstimate()
    }

    func loadAlbums() async {
        availableAlbums = await libraryService.fetchAlbums()
    }

    func selectAlbum(_ album: PhotoExportAlbum) {
        selectedAlbum = album
        scheduleEstimate()
    }

    func settingsDidChange() {
        scheduleEstimate()
    }

    func resetBackupHistory() {
        let scope = IncrementalPlanner.scope(album: selectedAlbum, settings: settings)
        Task {
            try? await manifestStore.reset(scope: scope)
            activeManifest = nil
            scheduleEstimate()
        }
    }

    // MARK: Estimation

    private func scheduleEstimate() {
        estimateTask?.cancel()
        estimateTask = Task { await refreshEstimate() }
    }

    func refreshEstimate() async {
        if case .exporting = state { return }
        state = .estimating

        let scope = IncrementalPlanner.scope(album: selectedAlbum, settings: settings)
        let manifest = await manifestStore.manifest(for: scope)
        activeManifest = manifest

        let assets = libraryService.fetchAssets(album: selectedAlbum, settings: settings)
        let result: PhotoExportEstimate

        if settings.incremental, let manifest {
            let analysis = await IncrementalPlanner.analyze(
                assets: assets,
                manifest: manifest,
                skipICloudOnly: settings.skipICloudOnlyMedia,
                includeEstimate: true
            )
            result = analysis.estimate ?? PhotoExportEstimate()
        } else {
            result = await libraryService.estimateSize(for: assets, skipICloudOnly: settings.skipICloudOnlyMedia)
        }

        guard !Task.isCancelled else { return }   // a newer estimate superseded this one
        estimate = result
        state = .ready(result)
    }

    // MARK: Export

    func startExport() {
        guard case .ready(let currentEstimate) = state, currentEstimate.itemCount > 0 else { return }
        // Flip state synchronously so a second tap can't start a second export.
        state = .exporting(PhotoExportProgress(
            totalItems: currentEstimate.itemCount,
            totalParts: settings.parts.rawValue
        ))
        exportTask = Task { await runExport(estimate: currentEstimate) }
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    private func runExport(estimate: PhotoExportEstimate) async {
        guard await libraryService.requestAuthorization() else {
            state = .failed(PhotoExportError.libraryAccessDenied.localizedDescription)
            return
        }
        // With limited access, assets outside the selection look "deleted".
        let hasFullAccess = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized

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

        let scope = IncrementalPlanner.scope(album: selectedAlbum, settings: settings)
        let runDate = Date()
        let fetched = libraryService.fetchAssets(album: selectedAlbum, settings: settings)

        // The manifest alone decides what was backed up. ZIPs on disk are never consulted.
        let existing: ExportManifest? = settings.incremental ? await manifestStore.manifest(for: scope) : nil
        let isPatch = existing != nil
        let baseName = isPatch
            ? "Photo Export Patch \(Self.timestamp(runDate))"
            : "Photo Export \(Self.timestamp(runDate))"

        // A full run starts a new baseline for this scope; a patch continues it.
        var manifest = existing ?? ExportManifest(scope: scope, createdAt: runDate)

        let plan = await IncrementalPlanner.analyze(
            assets: fetched,
            manifest: existing,
            skipICloudOnly: settings.skipICloudOnlyMedia,
            includeEstimate: false
        ).plan
        let assetList = plan.assetsToExport

        if isPatch {
            var changed = false
            if !plan.restoredAssetIDs.isEmpty {
                manifest.markRestored(assetIDs: plan.restoredAssetIDs)
                changed = true
            }
            if hasFullAccess, !plan.deletedAssetIDs.isEmpty {
                manifest.markDeleted(assetIDs: plan.deletedAssetIDs)
                changed = true
            }
            // Saved up front so flags persist even if this run exports nothing.
            if changed { try? await manifestStore.save(manifest) }
        }

        var engine: ZipExportEngine?
        var itemsRecorded = 0
        var recordsSinceSave = 0

        /// Saves the manifest once at least one item is recorded. Every
        /// recorded item is already inside a written archive entry, so this
        /// is safe after a cancel or failure too.
        func persistManifest() async {
            guard itemsRecorded > 0 else { return }
            manifest.upsertRun(ExportManifest.Run(
                id: baseName,
                date: runDate,
                partFileNames: engine?.writtenPartURLs.map(\.lastPathComponent) ?? [],
                itemCount: itemsRecorded
            ))
            try? await manifestStore.save(manifest)
            recordsSinceSave = 0
        }

        do {
            guard !assetList.isEmpty else { throw PhotoExportError.noAssetsToExport }

            let scratchDir = try makeScratchDirectory()
            defer { try? FileManager.default.removeItem(at: scratchDir) }

            let outputDir = try makeOutputDirectory()
            let zipEngine = ZipExportEngine(outputDirectory: outputDir, baseName: baseName)
            engine = zipEngine
            let partPlan = ZipExportEngine.PartPlan(
                targetBytesPerPart: max(estimate.totalBytes / Int64(settings.parts.rawValue), 1),
                totalParts: settings.parts.rawValue
            )

            var usedEntryNames = manifest.allEntryNames()
            var progress = PhotoExportProgress(
                completedItems: 0,
                totalItems: assetList.count,
                currentPartIndex: 1,
                totalParts: settings.parts.rawValue
            )
            state = .exporting(progress)

            for asset in assetList {
                try Task.checkCancellation()

                do {
                    if let written = try await libraryService.writeResource(
                        for: asset,
                        skipICloudOnly: settings.skipICloudOnlyMedia,
                        to: scratchDir
                    ) {
                        let entryName = Self.manifestEntryName(
                            for: asset,
                            originalName: written.entryName,
                            used: &usedEntryNames
                        )
                        try zipEngine.addFile(at: written.url, entryName: entryName, plan: partPlan)

                        let size = fileSize(at: written.url)
                        progress.bytesWritten += size
                        try? FileManager.default.removeItem(at: written.url)

                        manifest.record(ExportManifest.Item(
                            assetID: asset.localIdentifier,
                            modDate: asset.modificationDate,
                            size: size,
                            entryName: entryName,
                            runID: baseName,
                            partFileName: zipEngine.writtenPartURLs.last?.lastPathComponent ?? "",
                            status: .current
                        ))
                        itemsRecorded += 1
                        recordsSinceSave += 1
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // One bad asset shouldn't abort a huge export. It isn't
                    // recorded, so the next incremental run retries it.
                    progress.skippedItems += 1
                }

                progress.completedItems += 1
                lastProgress = progress
                state = .exporting(progress)

                if recordsSinceSave >= Self.saveInterval {
                    await persistManifest()
                }
            }

            let urls = zipEngine.finish()
            await persistManifest()
            state = .finished(urls)
        } catch is CancellationError {
            await persistManifest()
            state = .cancelled
        } catch {
            await persistManifest()
            state = .failed(error.localizedDescription)
        }

        activeManifest = await manifestStore.manifest(for: scope)
    }

    // MARK: Entry names

    /// "yyyy/MM/<originalFilename>", unique across every run in the manifest.
    private static func manifestEntryName(for asset: PHAsset, originalName: String, used: inout Set<String>) -> String {
        let folder: String
        if let date = asset.creationDate {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy/MM"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            folder = formatter.string(from: date)
        } else {
            folder = "Undated"
        }

        let ext = (originalName as NSString).pathExtension
        let base = (originalName as NSString).deletingPathExtension
        var candidate = "\(folder)/\(originalName)"

        if used.contains(candidate) {
            let short = String(asset.localIdentifier.replacingOccurrences(of: "/", with: "").prefix(8))
            candidate = ext.isEmpty ? "\(folder)/\(base) (\(short))" : "\(folder)/\(base) (\(short)).\(ext)"
            var attempt = 2
            while used.contains(candidate) {
                candidate = ext.isEmpty ? "\(folder)/\(base) (\(short)-\(attempt))" : "\(folder)/\(base) (\(short)-\(attempt)).\(ext)"
                attempt += 1
            }
        }

        used.insert(candidate)
        return candidate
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

    /// Includes seconds so two runs in the same minute can't overwrite each other.
    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        return formatter.string(from: date)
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
