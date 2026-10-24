//
//  IncrementalPlan.swift
//  Grim
//
//  Created by rs on 23/10/2026.
//


//
//  IncrementalPlanner.swift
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

    static func scope(album: PhotoExportAlbum, settings: PhotoExportSettings) -> ExportManifest.Scope {
        ExportManifest.Scope(albumID: album.id, mediaType: settings.mediaType.rawValue)
    }

    /// Plans (and optionally sizes) off the main actor. `manifest == nil`
    /// means a full export: every eligible asset counts as new.
    static func analyze(
        assets: PHFetchResult<PHAsset>,
        manifest: ExportManifest?,
        skipICloudOnly: Bool,
        includeEstimate: Bool
    ) async -> Analysis {
        let box = FetchBox(result: assets)
        return await Task.detached(priority: .userInitiated) {
            let plan = IncrementalPlanner.plan(assets: box.result, manifest: manifest, skipICloudOnly: skipICloudOnly)
            guard includeEstimate else { return Analysis(plan: plan, estimate: nil) }

            var estimate = IncrementalPlanner.estimate(for: plan.assetsToExport)
            estimate.isIncremental = manifest != nil
            estimate.newCount = plan.newAssets.count
            estimate.modifiedCount = plan.modifiedAssets.count
            estimate.unchangedCount = plan.unchangedCount
            estimate.deletedCount = plan.deletedAssetIDs.count
            estimate.iCloudSkippedCount = plan.iCloudSkippedCount
            return Analysis(plan: plan, estimate: estimate)
        }.value
    }

    static func plan(
        assets: PHFetchResult<PHAsset>,
        manifest: ExportManifest?,
        skipICloudOnly: Bool
    ) -> IncrementalPlan {
        var plan = IncrementalPlan()
        var seen = Set<String>()
        seen.reserveCapacity(assets.count)

        assets.enumerateObjects { asset, _, _ in
            let id = asset.localIdentifier
            seen.insert(id)

            var isEdit = false
            if let record = manifest?.items[id] {
                if isModified(asset, since: record) {
                    isEdit = true
                } else {
                    plan.unchangedCount += 1
                    if record.status == .deletedFromLibrary { plan.restoredAssetIDs.append(id) }
                    return
                }
            }

            if skipICloudOnly && !PhotoLibraryExportService.isLocallyAvailable(asset) {
                plan.iCloudSkippedCount += 1
                return
            }

            if isEdit { plan.modifiedAssets.append(asset) } else { plan.newAssets.append(asset) }
        }

        if let manifest {
            plan.deletedAssetIDs = manifest.items.values
                .filter { $0.status == .current && !seen.contains($0.assetID) }
                .map(\.assetID)
        }
        return plan
    }

    private static func isModified(_ asset: PHAsset, since record: ExportManifest.Item) -> Bool {
        guard let current = asset.modificationDate else { return false }
        guard let exported = record.modDate else { return true }
        return current.timeIntervalSince(exported) > dateTolerance
    }

    // MARK: Size estimate for the delta

    static func estimate(for assets: [PHAsset]) -> PhotoExportEstimate {
        var totalBytes: Int64 = 0
        var isApproximate = false
        for asset in assets {
            let resources = PHAssetResource.assetResources(for: asset)
            let primary = PhotoLibraryExportService.primaryResource(from: resources, mediaType: asset.mediaType)
            if let size = primary?.value(forKey: "fileSize") as? Int64, size > 0 {
                totalBytes += size
            } else {
                isApproximate = true
                totalBytes += asset.mediaType == .video ? 45_000_000 : 4_000_000
            }
        }
        return PhotoExportEstimate(totalBytes: totalBytes, itemCount: assets.count, isApproximate: isApproximate)
    }
}
