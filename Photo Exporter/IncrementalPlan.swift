//
//  IncrementalPlan.swift
//  Grim
//
//  Photo Export: diffs the current library fetch against a manifest and says
//  which assets need exporting. Pure logic over PhotoKit values; no file I/O.
//

import Foundation
import Photos

struct IncrementalPlan: @unchecked Sendable {
    var newAssets: [PHAsset] = []
    var modifiedAssets: [PHAsset] = []
    var unchangedCount: Int = 0
    /// iCloud-only assets left out because "Skip iCloud-only" is on.
    var iCloudSkippedCount: Int = 0
    /// Current manifest items the library no longer returns.
    var deletedAssetIDs: [String] = []
    /// Items flagged deleted earlier that are back and unchanged.
    var restoredAssetIDs: [String] = []
    /// Assets whose modification date moved but content didn't.
    var touchedModDates: [String: Date] = [:]

    var assetsToExport: [PHAsset] { newAssets + modifiedAssets }
    var isEmpty: Bool { newAssets.isEmpty && modifiedAssets.isEmpty }
}

enum IncrementalPlanner {

    struct Analysis: @unchecked Sendable {
        var plan: IncrementalPlan
        var estimate: PhotoExportEstimate?
    }

    private struct FetchBox: @unchecked Sendable {
        let result: PHFetchResult<PHAsset>
    }

    /// The manifest stores ISO8601 (second precision).
    private static let dateTolerance: TimeInterval = 1.0

    static func scope(album: PhotoExportAlbum, mediaType: PhotoExportMediaType) -> ExportManifest.Scope {
        ExportManifest.Scope(albumID: album.id, mediaType: mediaType.rawValue)
    }

    /// Plans (and optionally sizes) off the main actor. `manifest == nil`
    /// means a full export: every eligible asset counts as new.
    /// Stops early (with a partial result) when the calling task is cancelled.
    static func analyze(
        assets: PHFetchResult<PHAsset>,
        manifest: ExportManifest?,
        skipICloudOnly: Bool,
        includeOriginals: Bool,
        includeEstimate: Bool
    ) async -> Analysis {
        let box = FetchBox(result: assets)
        let work = Task.detached(priority: .userInitiated) { () -> Analysis in
            let plan = IncrementalPlanner.plan(assets: box.result, manifest: manifest, skipICloudOnly: skipICloudOnly)
            guard includeEstimate else { return Analysis(plan: plan, estimate: nil) }

            var estimate = IncrementalPlanner.estimate(for: plan.assetsToExport, includeOriginals: includeOriginals)
            estimate.isIncremental = manifest != nil
            estimate.newCount = plan.newAssets.count
            estimate.modifiedCount = plan.modifiedAssets.count
            estimate.unchangedCount = plan.unchangedCount
            estimate.deletedCount = plan.deletedAssetIDs.count
            estimate.iCloudSkippedCount = plan.iCloudSkippedCount
            return Analysis(plan: plan, estimate: estimate)
        }
        // Detached tasks don't inherit cancellation; forward it.
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    static func plan(
        assets: PHFetchResult<PHAsset>,
        manifest: ExportManifest?,
        skipICloudOnly: Bool
    ) -> IncrementalPlan {
        var plan = IncrementalPlan()
        var seen = Set<String>()
        seen.reserveCapacity(assets.count)
        var cancelled = false

        assets.enumerateObjects { asset, _, stop in
            if Task.isCancelled { cancelled = true; stop.pointee = true; return }
            let id = asset.localIdentifier
            seen.insert(id)

            var isEdit = false
            if let record = manifest?.items[id] {
                switch change(for: asset, since: record) {
                case .unchanged:
                    plan.unchangedCount += 1
                    if record.status == .deletedFromLibrary { plan.restoredAssetIDs.append(id) }
                    return
                case .dateOnly(let newDate):
                    plan.unchangedCount += 1
                    plan.touchedModDates[id] = newDate
                    if record.status == .deletedFromLibrary { plan.restoredAssetIDs.append(id) }
                    return
                case .content:
                    isEdit = true
                }
            }

            if skipICloudOnly && !PhotoLibraryExportService.isLocallyAvailable(asset) {
                plan.iCloudSkippedCount += 1
                return
            }

            if isEdit { plan.modifiedAssets.append(asset) } else { plan.newAssets.append(asset) }
        }

        // A partial enumeration would make unseen items look deleted.
        if let manifest, !cancelled {
            plan.deletedAssetIDs = manifest.items.values
                .filter { $0.status == .current && !seen.contains($0.assetID) }
                .map(\.assetID)
        }
        return plan
    }

    private enum Change {
        case unchanged
        case dateOnly(Date)
        case content
    }

    /// modificationDate also moves for favoriting, album changes and iCloud
    /// sync. When it moved, confirm a real change by comparing the edit
    /// state and the size of the file we'd export now.
    private static func change(for asset: PHAsset, since record: ExportManifest.Item) -> Change {
        guard let current = asset.modificationDate else { return .unchanged }
        if let exported = record.modDate, current.timeIntervalSince(exported) <= dateTolerance {
            return .unchanged
        }

        let hasEdits = PhotoLibraryExportService.hasEdits(asset)
        // Older manifests exported originals only. Edited assets get one
        // re-export so the backup gets the edited version.
        guard let recordedEdits = record.hasEdits else {
            return hasEdits ? .content : .dateOnly(current)
        }
        if recordedEdits != hasEdits { return .content }

        guard let primary = PhotoLibraryExportService.exportResources(for: asset, includeOriginals: false).first,
              let size = PhotoLibraryExportService.knownSize(of: primary.resource) else {
            // Can't tell (e.g. iCloud-only); be safe and re-export.
            return .content
        }
        return size == record.size ? .dateOnly(current) : .content
    }

    // MARK: Size estimate for the delta

    static func estimate(for assets: [PHAsset], includeOriginals: Bool) -> PhotoExportEstimate {
        var estimate = PhotoExportEstimate(isApproximate: false)
        for asset in assets {
            if Task.isCancelled { break }
            for item in PhotoLibraryExportService.exportResources(for: asset, includeOriginals: includeOriginals) {
                let size: Int64
                if let known = PhotoLibraryExportService.knownSize(of: item.resource) {
                    size = known
                } else {
                    size = PhotoLibraryExportService.fallbackSize(for: asset)
                    estimate.isApproximate = true
                }
                estimate.totalBytes += size
                estimate.largestItemBytes = max(estimate.largestItemBytes, size)
            }
        }
        estimate.itemCount = assets.count
        return estimate
    }
}
