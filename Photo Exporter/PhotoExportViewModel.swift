//
//  PhotoExportViewModel.swift
//  Grim
//
//  Photo Export: orchestrates PhotoLibraryExportService + ZipExportEngine
//  (+ ManifestStore / IncrementalPlanner for incremental backups) and
//  publishes the state the screen renders from.
//
//  Flow: access check -> estimate (ready) -> export -> result card, then
//  straight back to a fresh estimate so the next run can start right away.
//

import Combine
import Foundation
import Photos
import UIKit

// MARK: - Paths

enum PhotoExportPaths {
    /// Documents/Exports. Visible in the Files app, excluded from iCloud
    /// device backups (a 40 GB export shouldn't double the user's backup).
    static var exports: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Exports", isDirectory: true)
    }

    @discardableResult
    static func ensureExports() throws -> URL {
        var dir = exports
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    static func availableSpace() -> Int64? {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }
}

// MARK: - View Model

@MainActor
final class PhotoExportViewModel: ObservableObject {

    @Published private(set) var selectedAlbum: PhotoExportAlbum = .allPhotos
    @Published private(set) var availableAlbums: [PhotoExportAlbum] = [.allPhotos]
    @Published var settings = PhotoExportSettings() {
        didSet {
            // Parts, verify and "keep awake" don't change what gets exported.
            if !settings.sameContent(as: oldValue) { scheduleEstimate() }
        }
    }
    @Published private(set) var state: PhotoExportState = .idle
    @Published private(set) var estimate: PhotoExportEstimate?
    /// Outcome of the last run; shown until dismissed or the next run starts.
    @Published var result: PhotoExportResult?
    @Published private(set) var access: PhotoLibraryAccess = .unknown
    @Published private(set) var freeSpaceBytes: Int64?

    /// Manifest for the current album + media type; nil means the first
    /// incremental run will be a full export.
    @Published private(set) var activeManifest: ExportManifest?

    /// Most recent items in the selected album, for the hero photo stack.
    @Published private(set) var previewAssets: [PHAsset] = []
    /// Parts closed during the current run (for the part chips).
    @Published private(set) var completedParts: [ExportPart] = []

    private let libraryService = PhotoLibraryExportService()
    private let manifestStore = ManifestStore()
    private let libraryObserver = LibraryChangeObserver()
    private var cancellables = Set<AnyCancellable>()

    private var exportTask: Task<Void, Never>?
    private var estimateTask: Task<Void, Never>?
    private var libraryChangeTask: Task<Void, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var hasAppeared = false
    private var libraryChangedDuringExport = false
    /// Set when the app goes to the background mid-export; the loop saves
    /// the manifest after the current item.
    private var saveRequested = false
    private var backgroundTimeExpired = false

    /// The manifest is rewritten whole on each save, so don't save too often.
    /// A crash loses at most this many records (they're re-exported next time).
    private static let saveInterval = 200

    /// A snapshot of everything a run depends on, taken when Start is tapped.
    private struct Job {
        let album: PhotoExportAlbum
        let settings: PhotoExportSettings
        let estimate: PhotoExportEstimate
    }

    init() {
        libraryObserver.onChange = { [weak self] in self?.libraryDidChange() }
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.saveRequested = true }
            .store(in: &cancellables)
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(libraryObserver)
    }

    /// True while a run is active, including while paused on a part.
    var isExporting: Bool { state.progress != nil }

    var canStart: Bool {
        if case .ready(let estimate) = state { return estimate.itemCount > 0 }
        return false
    }

    /// Free space is below what the current estimate needs.
    var isLowOnSpace: Bool {
        guard let estimate, let free = freeSpaceBytes else { return false }
        return free < estimate.requiredFreeBytes(for: settings)
    }

    // MARK: Lifecycle

    func onAppear() {
        if hasAppeared {
            refreshFreeSpace()
            return
        }
        hasAppeared = true
        if FileManager.default.fileExists(atPath: PhotoExportPaths.exports.path) {
            ZipExportEngine.recoverOrphanedParts(in: PhotoExportPaths.exports)
        }
        Task { await prepareAccess(requestIfNeeded: true) }
    }

    /// Call when the scene becomes active: the user may have changed photo
    /// access in Settings or freed up space.
    func sceneDidBecomeActive() {
        guard hasAppeared, !isExporting else { return }
        refreshFreeSpace()
        let current = libraryService.currentAccess()
        if current != access {
            Task { await prepareAccess(requestIfNeeded: false) }
        }
    }

    private func prepareAccess(requestIfNeeded: Bool) async {
        var current = libraryService.currentAccess()
        if current == .unknown && requestIfNeeded {
            current = await libraryService.requestAuthorization()
        }
        access = current

        guard current == .full || current == .limited else {
            state = .needsAccess
            return
        }
        // Registering before authorization would trigger the prompt itself.
        PHPhotoLibrary.shared().register(libraryObserver)
        refreshFreeSpace()
        await loadAlbums()
        scheduleEstimate()
    }

    func loadAlbums() async {
        let albums = await Task.detached(priority: .userInitiated) { [libraryService] in
            libraryService.fetchAlbums()
        }.value
        availableAlbums = albums
        // Keep the selection if it still exists, refreshing its count.
        if let match = albums.first(where: { $0.id == selectedAlbum.id }) {
            selectedAlbum = match
        } else {
            selectedAlbum = albums.first ?? .allPhotos
        }
    }

    func selectAlbum(_ album: PhotoExportAlbum) {
        guard !isExporting, album != selectedAlbum else { return }
        selectedAlbum = album
        scheduleEstimate()
    }

    func resetBackupHistory() {
        guard !isExporting else { return }
        let scope = IncrementalPlanner.scope(album: selectedAlbum, mediaType: settings.mediaType)
        Task {
            try? await manifestStore.reset(scope: scope)
            activeManifest = nil
            scheduleEstimate()
        }
    }

    /// After a cancelled or interrupted run: pick up where it left off.
    func continueWithIncremental() {
        result = nil
        if settings.mode != .incremental {
            settings.mode = .incremental   // didSet re-estimates
        } else {
            scheduleEstimate()
        }
    }

    func dismissResult() {
        result = nil
    }

    private func libraryDidChange() {
        libraryChangeTask?.cancel()
        libraryChangeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            if self.isExporting {
                self.libraryChangedDuringExport = true
                return
            }
            await self.loadAlbums()
            self.scheduleEstimate()
        }
    }

    private func refreshFreeSpace() {
        freeSpaceBytes = PhotoExportPaths.availableSpace()
    }

    // MARK: Estimation

    private func scheduleEstimate() {
        estimateTask?.cancel()
        guard access == .full || access == .limited, !isExporting else { return }
        state = .estimating
        let album = selectedAlbum
        let settings = settings
        estimateTask = Task { [weak self] in
            await self?.refreshEstimate(album: album, settings: settings)
        }
    }

    private func refreshEstimate(album: PhotoExportAlbum, settings: PhotoExportSettings) async {
        let scope = IncrementalPlanner.scope(album: album, mediaType: settings.mediaType)
        let manifest = await manifestStore.manifest(for: scope)
        guard !Task.isCancelled else { return }
        activeManifest = manifest

        let assets = libraryService.fetchAssets(album: album, mediaType: settings.mediaType)
        previewAssets = Self.latest(from: assets, count: 5)
        let newEstimate: PhotoExportEstimate

        if settings.incremental, let manifest {
            let analysis = await IncrementalPlanner.analyze(
                assets: assets,
                manifest: manifest,
                skipICloudOnly: settings.skipICloudOnlyMedia,
                includeOriginals: settings.includeOriginalsOfEdits,
                includeEstimate: true
            )
            newEstimate = analysis.estimate ?? PhotoExportEstimate()
        } else {
            newEstimate = await libraryService.estimateSize(
                for: assets,
                skipICloudOnly: settings.skipICloudOnlyMedia,
                includeOriginals: settings.includeOriginalsOfEdits
            )
        }

        guard !Task.isCancelled else { return }   // a newer estimate superseded this one
        estimate = newEstimate
        state = .ready(newEstimate)
        refreshFreeSpace()
    }

    // MARK: Export

    func startExport() {
        guard case .ready(let currentEstimate) = state, currentEstimate.itemCount > 0 else { return }
        estimateTask?.cancel()
        result = nil
        let job = Job(album: selectedAlbum, settings: settings, estimate: currentEstimate)
        // Flip state synchronously so a second tap can't start a second export.
        state = .exporting(PhotoExportProgress(
            totalItems: currentEstimate.itemCount,
            totalParts: job.settings.rollingParts ? 0 : job.settings.parts.rawValue,
            expectedBytes: currentEstimate.totalBytes
        ))
        exportTask = Task { await runExport(job) }
    }

    func cancelExport() {
        exportTask?.cancel()
        resolvePart(.stop)
    }

    // MARK: Rolling part decisions

    private var partDecisionContinuation: CheckedContinuation<ExportPartDecision, Never>?

    /// The share sheet finished for the part being shown.
    func partShareCompleted(_ completed: Bool) {
        guard completed, case .awaitingPartDecision(let progress, var part) = state else { return }
        part.wasShared = true
        state = .awaitingPartDecision(progress, part)
    }

    /// The user chose what to do with the finished part.
    func resolvePart(_ decision: ExportPartDecision) {
        guard let continuation = partDecisionContinuation else { return }
        partDecisionContinuation = nil
        continuation.resume(returning: decision)
    }

    private func waitForDecision(on part: ExportPart, progress: PhotoExportProgress) async -> ExportPartDecision {
        if Task.isCancelled { return .stop }
        state = .awaitingPartDecision(progress, part)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                partDecisionContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resolvePart(.stop) }
        }
    }

    /// Runs blocking ZIP work (writing or re-reading gigabytes) off the main thread.
    private nonisolated func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated) { try work() }
        // Detached tasks don't inherit cancellation; forward it so Stop
        // interrupts a long verification.
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func runExport(_ job: Job) async {
        let scope = IncrementalPlanner.scope(album: job.album, mediaType: job.settings.mediaType)
        saveRequested = false
        backgroundTimeExpired = false
        libraryChangedDuringExport = false

        beginBackgroundTask()
        let previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
        if job.settings.keepScreenAwake {
            UIApplication.shared.isIdleTimerDisabled = true
        }

        var outcome = await performExport(job, scope: scope)

        if job.settings.keepScreenAwake {
            UIApplication.shared.isIdleTimerDisabled = previousIdleSetting
        }
        endBackgroundTask()

        if backgroundTimeExpired, outcome.outcome == .cancelled {
            outcome.outcome = .failed("Paused because Grim was in the background too long. Tap Continue to pick up where it stopped.")
        }

        partDecisionContinuation = nil
        result = outcome
        exportTask = nil
        state = .idle
        activeManifest = await manifestStore.manifest(for: scope)
        if libraryChangedDuringExport { await loadAlbums() }
        scheduleEstimate()   // back to .ready so the next run can start
    }

    private func performExport(_ job: Job, scope: ExportManifest.Scope) async -> PhotoExportResult {
        let settings = job.settings
        let runDate = Date()
        // With limited access, assets outside the selection look "deleted".
        let hasFullAccess = libraryService.currentAccess() == .full
        let fetched = libraryService.fetchAssets(album: job.album, mediaType: settings.mediaType)

        // The manifest alone decides what was backed up. ZIPs on disk are never consulted.
        let saved = await manifestStore.manifest(for: scope)
        let existing = settings.incremental ? saved : nil
        let isPatch = existing != nil
        let baseName = isPatch
            ? "Photo Export Patch \(Self.timestamp(runDate))"
            : "Photo Export \(Self.timestamp(runDate))"

        // A full run starts a new baseline for this scope; a patch continues
        // it. A full run that would replace an earlier baseline only saves
        // once it completes, so stopping it never loses the old history.
        // Rolling parts may be deleted as they go, so they always save.
        var manifest = existing ?? ExportManifest(scope: scope, createdAt: runDate)
        let saveDuringRun = settings.incremental || saved == nil || settings.rollingParts

        var report = PhotoExportResult(outcome: .finished)
        completedParts = []

        let plan = await IncrementalPlanner.analyze(
            assets: fetched,
            manifest: existing,
            skipICloudOnly: settings.skipICloudOnlyMedia,
            includeOriginals: settings.includeOriginalsOfEdits,
            includeEstimate: false
        ).plan
        if Task.isCancelled {
            report.outcome = .cancelled
            return report
        }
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
            if !plan.touchedModDates.isEmpty {
                manifest.touch(plan.touchedModDates)
                changed = true
            }
            // Saved up front so flags persist even if this run exports nothing.
            if changed { try? await manifestStore.save(manifest) }
        }

        guard !assetList.isEmpty else {
            if !isPatch { report.outcome = .failed(PhotoExportError.noAssetsToExport.localizedDescription) }
            return report
        }

        // Free-space check before writing anything.
        let required = job.estimate.requiredFreeBytes(for: settings)
        if let available = PhotoExportPaths.availableSpace(), available < required {
            report.outcome = .failed(PhotoExportError.insufficientStorage(required: required, available: available).localizedDescription)
            return report
        }

        let outputDir: URL
        let scratchDir: URL
        do {
            outputDir = try PhotoExportPaths.ensureExports()
            scratchDir = try makeScratchDirectory()
        } catch {
            report.outcome = .failed(PhotoExportError.exportDirectoryUnavailable.localizedDescription)
            return report
        }
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let partCount = settings.parts.rawValue
        let engine = ZipExportEngine(
            outputDirectory: outputDir,
            baseName: baseName,
            plan: settings.rollingParts
                ? .init(targetBytesPerPart: settings.rollingPartSize.rawValue, maxParts: .max, rolling: true)
                : .init(targetBytesPerPart: max(job.estimate.totalBytes / Int64(partCount), 1), maxParts: partCount, rolling: false)
        )

        var usedEntryNames = manifest.allEntryNames()
        var itemsRecorded = 0
        var recordsSinceSave = 0
        var progress = PhotoExportProgress(
            totalItems: assetList.count,
            totalParts: settings.rollingParts ? 0 : partCount,
            expectedBytes: job.estimate.totalBytes,
            startedAt: Date()
        )
        state = .exporting(progress)

        /// Every recorded item is already inside a written archive entry, so
        /// saving is safe after a cancel or failure too.
        func persistManifest(complete: Bool) async {
            guard itemsRecorded > 0 || manifest.runs.contains(where: { $0.id == baseName }) else { return }
            manifest.upsertRun(ExportManifest.Run(
                id: baseName,
                date: runDate,
                partFileNames: engine.partFileNamesSoFar,
                itemCount: itemsRecorded,
                completed: complete
            ))
            try? await manifestStore.save(manifest)
            recordsSinceSave = 0
        }

        /// Verify (optional), then in rolling mode wait for share/delete.
        /// Throws CancellationError when the user stops.
        func handleClosedPart(_ closed: ExportPart) async throws {
            var part = closed

            if settings.verifyAfterExport {
                progress.phase = .verifying(part: part.index)
                state = .exporting(progress)
                let url = part.url
                let expected = part.entrySizes
                do {
                    try await offMain { try ZipVerifier.verify(partAt: url, expected: expected) }
                    ExportVerificationMark.set(.verified, on: url)
                    part.verification = .verified
                    report.partsVerified += 1
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Don't count a damaged part as backed up.
                    ExportVerificationMark.set(.failed, on: url)
                    part.verification = .failed
                    report.partsFailedVerification += 1
                    let reverted = manifest.revert(assetIDs: part.assetIDs, runID: baseName)
                    itemsRecorded -= reverted
                    report.itemsToRetry += reverted
                    if settings.rollingParts {
                        // Nothing worth sharing; free the space and move on.
                        engine.deletePart(part)
                        report.partsDeleted += 1
                    }
                }
                progress.phase = .exporting
                state = .exporting(progress)
            }
            completedParts.append(part)

            // Saved before the user can delete the part, so a crash while
            // waiting can't lose the record of what it holds.
            if saveDuringRun { await persistManifest(complete: false) }

            guard settings.rollingParts, part.verification != .failed else { return }

            switch await waitForDecision(on: part, progress: progress) {
            case .deleteAndContinue:
                if case .awaitingPartDecision(_, let shown) = state, shown.wasShared { report.partsShared += 1 }
                engine.deletePart(part)
                report.partsDeleted += 1
            case .keepAndContinue:
                if case .awaitingPartDecision(_, let shown) = state, shown.wasShared { report.partsShared += 1 }
            case .discardAndContinue:
                engine.deletePart(part)
                report.partsDeleted += 1
                let reverted = manifest.revert(assetIDs: part.assetIDs, runID: baseName)
                itemsRecorded -= reverted
                report.itemsToRetry += reverted
                if saveDuringRun { await persistManifest(complete: false) }
            case .stop:
                throw CancellationError()
            }
            progress.partsShared = report.partsShared
            state = .exporting(progress)
            refreshFreeSpace()
        }

        do {
            for asset in assetList {
                try Task.checkCancellation()

                if saveRequested {
                    saveRequested = false
                    if saveDuringRun { await persistManifest(complete: false) }
                }

                do {
                    let written = try await libraryService.writeResources(
                        for: asset,
                        skipICloudOnly: settings.skipICloudOnlyMedia,
                        includeOriginals: settings.includeOriginalsOfEdits,
                        to: scratchDir
                    )
                    defer { for file in written { try? FileManager.default.removeItem(at: file.url) } }

                    if let primary = written.first(where: { $0.role == .primary }) {
                        progress.currentItemName = primary.fileName
                        progress.currentAssetID = asset.localIdentifier

                        // Close the part first if this asset won't fit.
                        let incoming = written.reduce(Int64(0)) { $0 + $1.size }
                        if engine.shouldClosePart(beforeAdding: incoming), let closed = engine.closeCurrentPart() {
                            try await handleClosedPart(closed)
                        }

                        let folder = Self.folderName(for: asset)
                        let assetID = asset.localIdentifier
                        let created = asset.creationDate
                        var entries: [(url: URL, name: String)] = []
                        let entryName = Self.uniqueEntryName(folder: folder, fileName: primary.fileName, asset: asset, used: &usedEntryNames)
                        entries.append((primary.url, entryName))
                        var extras: [String] = []
                        for extra in written where extra.role == .original {
                            let name = Self.uniqueEntryName(folder: folder, fileName: extra.fileName, asset: asset, used: &usedEntryNames)
                            entries.append((extra.url, name))
                            extras.append(name)
                        }
                        let toAdd = entries
                        try await offMain {
                            for entry in toAdd {
                                try engine.addFile(at: entry.url, entryName: entry.name, modificationDate: created, assetID: assetID)
                            }
                        }

                        progress.bytesWritten += incoming
                        manifest.record(ExportManifest.Item(
                            assetID: assetID,
                            modDate: asset.modificationDate,
                            size: primary.size,
                            entryName: entryName,
                            runID: baseName,
                            partFileName: "Part \(engine.currentPartIndex)",
                            status: .current,
                            extraEntryNames: extras.isEmpty ? nil : extras,
                            hasEdits: PhotoLibraryExportService.hasEdits(asset)
                        ))
                        itemsRecorded += 1
                        recordsSinceSave += 1
                    } else {
                        // iCloud-only and "Skip iCloud-only" is on.
                        progress.skippedItems += 1
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error where PhotoExportError.isOutOfSpace(error) {
                    // Every remaining item would fail the same way.
                    throw PhotoExportError.outOfSpace
                } catch {
                    // One unreadable asset shouldn't abort a huge export. It isn't
                    // recorded, so the next incremental run retries it.
                    progress.skippedItems += 1
                }

                progress.completedItems += 1
                progress.currentPartIndex = max(engine.currentPartIndex, 1)
                state = .exporting(progress)

                if saveDuringRun && recordsSinceSave >= Self.saveInterval {
                    await persistManifest(complete: false)
                }
            }

            // The last part goes through the same verify / share step.
            if let closed = engine.closeCurrentPart() {
                try await handleClosedPart(closed)
            }
            report.urls = engine.finish(complete: true)
            await persistManifest(complete: true)
            report.exported = itemsRecorded
            report.skipped = progress.skippedItems
            return report
        } catch {
            report.urls = engine.finish(complete: false)
            if saveDuringRun { await persistManifest(complete: false) }
            report.exported = itemsRecorded
            report.skipped = progress.skippedItems
            report.outcome = error is CancellationError ? .cancelled : .failed(error.localizedDescription)
            return report
        }
    }

    /// Last `count` assets of a creation-date-ascending fetch, newest first.
    private static func latest(from assets: PHFetchResult<PHAsset>, count: Int) -> [PHAsset] {
        guard assets.count > 0 else { return [] }
        let start = max(assets.count - count, 0)
        return assets.objects(at: IndexSet(start..<assets.count)).reversed()
    }

    // MARK: Entry names

    private static let folderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy/MM"
        return f
    }()

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd HHmmss"
        return f
    }()

    private static func folderName(for asset: PHAsset) -> String {
        asset.creationDate.map { folderFormatter.string(from: $0) } ?? "Undated"
    }

    /// "yyyy/MM/<fileName>", unique across every run in the manifest.
    private static func uniqueEntryName(folder: String, fileName: String, asset: PHAsset, used: inout Set<String>) -> String {
        let ext = (fileName as NSString).pathExtension
        let base = (fileName as NSString).deletingPathExtension
        var candidate = "\(folder)/\(fileName)"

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

    /// Includes seconds so two runs in the same minute can't overwrite each other.
    private static func timestamp(_ date: Date) -> String {
        timestampFormatter.string(from: date)
    }

    // MARK: Background Task

    private func beginBackgroundTask() {
        endBackgroundTask()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "PhotoExport") { [weak self] in
            // Out of background time: stop cleanly (manifest saved, parts
            // renamed) rather than being suspended mid-write.
            MainActor.assumeIsolated {
                self?.backgroundTimeExpired = true
                self?.exportTask?.cancel()
                self?.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }
}

// MARK: - Library change observer

private final class LibraryChangeObserver: NSObject, PHPhotoLibraryChangeObserver {
    var onChange: (@MainActor () -> Void)?

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onChange?() }
        }
    }
}
