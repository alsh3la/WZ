//
//  PhotoLibraryExportService.swift
//  Photo Export: wraps all PHPhotoLibrary access — authorization, album
//  listing, asset fetching, size estimation, and streaming a single asset's
//  resource data to a temp file on disk (never holds full asset data in memory).
//

import Foundation
import Photos

actor PhotoLibraryExportService {

    // MARK: Authorization

    func requestAuthorization() async -> Bool {
        let status = await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                continuation.resume(returning: status)
            }
        }
        return status == .authorized || status == .limited
    }

    // MARK: Albums

    nonisolated func fetchAlbums() -> [PhotoExportAlbum] {
        var albums: [PhotoExportAlbum] = [.allPhotos]

        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        userAlbums.enumerateObjects { collection, _, _ in
            guard collection.estimatedAssetCount != 0 else { return }
            albums.append(PhotoExportAlbum(id: collection.localIdentifier, title: collection.localizedTitle ?? "Untitled Album", assetCollection: collection))
        }

        let smartAlbums = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .any, options: nil)
        smartAlbums.enumerateObjects { collection, _, _ in
            guard let title = collection.localizedTitle, collection.estimatedAssetCount != 0 else { return }
            albums.append(PhotoExportAlbum(id: collection.localIdentifier, title: title, assetCollection: collection))
        }

        return albums
    }

    // MARK: Asset Fetching

    nonisolated func fetchAssets(album: PhotoExportAlbum, settings: PhotoExportSettings) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]

        if let mediaPredicate = settings.mediaType.mediaTypePredicate {
            options.predicate = mediaPredicate
        }

        if let collection = album.assetCollection {
            return PHAsset.fetchAssets(in: collection, options: options)
        }
        return PHAsset.fetchAssets(with: options)
    }

    // MARK: Size Estimation

    /// Sums resource file sizes when the OS reports them (fast path),
    /// falling back to a flat per-media-type average when it doesn't
    /// (common for iCloud-only assets that haven't been downloaded).
    func estimateSize(for assets: PHFetchResult<PHAsset>, skipICloudOnly: Bool) async -> PhotoExportEstimate {
        var totalBytes: Int64 = 0
        var counted = 0
        var isApproximate = false

        assets.enumerateObjects { asset, _, _ in
            let resources = PHAssetResource.assetResources(for: asset)
            guard let primary = Self.primaryResource(from: resources, mediaType: asset.mediaType) else { return }

            if skipICloudOnly && !Self.isLocallyAvailable(primary) {
                return
            }

            if let sizeValue = primary.value(forKey: "fileSize") as? Int64, sizeValue > 0 {
                totalBytes += sizeValue
            } else {
                isApproximate = true
                totalBytes += asset.mediaType == .video ? 45_000_000 : 4_000_000
            }
            counted += 1
        }

        return PhotoExportEstimate(totalBytes: totalBytes, itemCount: counted, isApproximate: isApproximate)
    }

    // MARK: Resource Export

    /// Streams the primary resource for `asset` to a temp file inside
    /// `directory` and returns its URL plus a suggested archive entry name.
    /// Returns nil (skips) if the asset is iCloud-only and skipICloudOnly is set.
    /// Caller owns deleting the returned temp file once it's been archived.
    func writeResource(for asset: PHAsset, skipICloudOnly: Bool, to directory: URL) async throws -> (url: URL, entryName: String)? {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = Self.primaryResource(from: resources, mediaType: asset.mediaType) else {
            throw PhotoExportError.assetResourceUnavailable(asset.localIdentifier)
        }

        if skipICloudOnly && !Self.isLocallyAvailable(resource) {
            return nil
        }

        let entryName = Self.suggestedFileName(for: resource, asset: asset)
        let destinationURL = directory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension((entryName as NSString).pathExtension)

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = !skipICloudOnly

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                PHAssetResourceManager.default().writeData(for: resource, toFile: destinationURL, options: options) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: ())
                    }
                }
            }
        } catch {
            // Belt-and-suspenders: the `locallyAvailable` pre-check above can
            // still be wrong for edge cases (e.g. partially-downloaded assets).
            // If the OS specifically refused because the asset needs a network
            // fetch we've disallowed, treat it as a skip rather than aborting
            // the whole export over one asset.
            if skipICloudOnly && Self.isNetworkAccessRequiredError(error) {
                try? FileManager.default.removeItem(at: destinationURL)
                return nil
            }
            throw error
        }

        return (destinationURL, entryName)
    }

    // MARK: Helpers

    /// Checks local availability on a specific resource — checking "any
    /// resource" is wrong, since a thumbnail or adjustment-data resource is
    /// almost always cached locally even when the full-res original is
    /// iCloud-only, which made the previous "any resource" check always
    /// report true and defeated the skip-iCloud filter entirely.
    static func isLocallyAvailable(_ resource: PHAssetResource) -> Bool {
            (resource.value(forKey: "locallyAvailable") as? Bool) ?? false
        }
    static func isLocallyAvailable(_ asset: PHAsset) -> Bool {
            let resources = PHAssetResource.assetResources(for: asset)
            guard let primary = primaryResource(from: resources, mediaType: asset.mediaType) else { return false }
            return isLocallyAvailable(primary)
        }

    private static func isNetworkAccessRequiredError(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == "PHPhotosErrorDomain" && nsError.code == 3164
    }

    static func primaryResource(from resources: [PHAssetResource], mediaType: PHAssetMediaType) -> PHAssetResource? {
        let priority: [PHAssetResourceType] = mediaType == .video
            ? [.video, .fullSizeVideo, .pairedVideo]
            : [.photo, .fullSizePhoto]

        for type in priority {
            if let match = resources.first(where: { $0.type == type }) {
                return match
            }
        }
        return resources.first
    }

    private static func suggestedFileName(for resource: PHAssetResource, asset: PHAsset) -> String {
        if !resource.originalFilename.isEmpty {
            return resource.originalFilename
        }
        let ext = asset.mediaType == .video ? "mov" : "jpg"
        let safeIdentifier = asset.localIdentifier.replacingOccurrences(of: "/", with: "_")
        return "\(safeIdentifier).\(ext)"
    }
}
