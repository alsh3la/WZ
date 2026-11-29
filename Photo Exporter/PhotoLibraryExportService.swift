//
//  PhotoLibraryExportService.swift
//  Grim
//
//  Photo Export: wraps all PHPhotoLibrary access: authorization, album
//  listing, asset fetching, size estimation, and streaming an asset's
//  resource data to temp files on disk (never holds full asset data in memory).
//

import Foundation
import Photos

/// One file to put in the ZIP for an asset.
struct ExportResource: @unchecked Sendable {
    enum Role { case primary, original }
    let resource: PHAssetResource
    let role: Role
    /// Suggested file name, e.g. "IMG_0042.JPG" or "IMG_0042 (Original).HEIC".
    let fileName: String
}

/// A resource written to scratch, ready to be zipped.
struct WrittenResource {
    let url: URL
    let fileName: String
    let role: ExportResource.Role
    let size: Int64
}

actor PhotoLibraryExportService {

    // MARK: Authorization

    nonisolated func currentAccess() -> PhotoLibraryAccess {
        Self.access(from: PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    func requestAuthorization() async -> PhotoLibraryAccess {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return Self.access(from: status)
    }

    private static func access(from status: PHAuthorizationStatus) -> PhotoLibraryAccess {
        switch status {
        case .authorized: return .full
        case .limited: return .limited
        case .denied, .restricted: return .denied
        case .notDetermined: return .unknown
        @unknown default: return .denied
        }
    }

    // MARK: Albums

    nonisolated func fetchAlbums() -> [PhotoExportAlbum] {
        var userAlbums: [PhotoExportAlbum] = []
        var smartAlbums: [PhotoExportAlbum] = []

        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            .enumerateObjects { collection, _, _ in
                guard let count = Self.count(of: collection), count > 0 else { return }
                userAlbums.append(PhotoExportAlbum(
                    id: collection.localIdentifier,
                    title: collection.localizedTitle ?? "Untitled Album",
                    assetCollection: collection,
                    kind: .user,
                    itemCount: count
                ))
            }

        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .any, options: nil)
            .enumerateObjects { collection, _, _ in
                // "All Photos" is already the first row.
                guard collection.assetCollectionSubtype != .smartAlbumUserLibrary,
                      let title = collection.localizedTitle,
                      let count = Self.count(of: collection), count > 0 else { return }
                smartAlbums.append(PhotoExportAlbum(
                    id: collection.localIdentifier,
                    title: title,
                    assetCollection: collection,
                    kind: .smart,
                    itemCount: count
                ))
            }

        userAlbums.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        smartAlbums.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        var allPhotos = PhotoExportAlbum.allPhotos
        allPhotos.itemCount = PHAsset.fetchAssets(with: nil).count
        return [allPhotos] + userAlbums + smartAlbums
    }

    /// estimatedAssetCount is NSNotFound for most smart albums, which made
    /// empty ones show up in the picker. Fall back to a real (lazy) count.
    private static func count(of collection: PHAssetCollection) -> Int? {
        let estimated = collection.estimatedAssetCount
        if estimated != NSNotFound { return estimated }
        return PHAsset.fetchAssets(in: collection, options: nil).count
    }

    // MARK: Asset Fetching

    nonisolated func fetchAssets(album: PhotoExportAlbum, mediaType: PhotoExportMediaType) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        options.predicate = mediaType.mediaTypePredicate

        if let collection = album.assetCollection {
            return PHAsset.fetchAssets(in: collection, options: options)
        }
        return PHAsset.fetchAssets(with: options)
    }

    // MARK: Size Estimation

    /// Sums resource file sizes when the OS reports them (fast path),
    /// falling back to a flat per-media-type average when it doesn't
    /// (common for iCloud-only assets that haven't been downloaded).
    /// Stops early when the calling task is cancelled, so changing a
    /// setting doesn't queue another full scan behind this one.
    func estimateSize(
        for assets: PHFetchResult<PHAsset>,
        skipICloudOnly: Bool,
        includeOriginals: Bool
    ) async -> PhotoExportEstimate {
        var estimate = PhotoExportEstimate(isApproximate: false)

        assets.enumerateObjects { asset, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            let selected = Self.exportResources(for: asset, includeOriginals: includeOriginals)
            guard let primary = selected.first else { return }

            if skipICloudOnly && !Self.isLocallyAvailable(primary.resource) {
                return
            }

            for item in selected {
                let size: Int64
                if let known = Self.knownSize(of: item.resource) {
                    size = known
                } else {
                    size = Self.fallbackSize(for: asset)
                    estimate.isApproximate = true
                }
                estimate.totalBytes += size
                estimate.largestItemBytes = max(estimate.largestItemBytes, size)
            }
            estimate.itemCount += 1
        }

        return estimate
    }

    // MARK: Resource Export

    /// Streams each selected resource for `asset` to a temp file inside
    /// `directory`. Returns [] (skip) if the asset is iCloud-only and
    /// skipICloudOnly is set. Caller owns deleting the returned temp files.
    ///
    /// Uses requestData rather than writeData so a cancel stops an
    /// in-flight iCloud download immediately.
    func writeResources(
        for asset: PHAsset,
        skipICloudOnly: Bool,
        includeOriginals: Bool,
        to directory: URL
    ) async throws -> [WrittenResource] {
        let selected = Self.exportResources(for: asset, includeOriginals: includeOriginals)
        guard let primary = selected.first else {
            throw PhotoExportError.assetResourceUnavailable(asset.localIdentifier)
        }

        if skipICloudOnly && !Self.isLocallyAvailable(primary.resource) {
            return []
        }

        var written: [WrittenResource] = []
        do {
            for item in selected {
                let ext = (item.fileName as NSString).pathExtension
                let destination = directory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(ext)
                try await Self.stream(item.resource, to: destination, allowNetwork: !skipICloudOnly)
                let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? 0
                written.append(WrittenResource(url: destination, fileName: item.fileName, role: item.role, size: size))
            }
        } catch {
            for file in written { try? FileManager.default.removeItem(at: file.url) }
            // The locallyAvailable pre-check can still be wrong for edge cases
            // (e.g. partially downloaded assets). If the OS refused because a
            // network fetch is needed and we've disallowed it, skip the asset.
            if skipICloudOnly && Self.isNetworkAccessRequiredError(error) {
                return []
            }
            throw error
        }
        return written
    }

    /// Writes one resource to `destination` chunk by chunk, cancellable.
    private static func stream(_ resource: PHAssetResource, to destination: URL, allowNetwork: Bool) async throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw PhotoExportError.exportDirectoryUnavailable
        }
        let handle = try FileHandle(forWritingTo: destination)

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork

        let manager = PHAssetResourceManager.default()
        let requestBox = RequestIDBox()

        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    // PhotoKit calls these handlers serially on one queue.
                    var writeError: Error?
                    let id = manager.requestData(for: resource, options: options, dataReceivedHandler: { chunk in
                        guard writeError == nil else { return }
                        do {
                            try handle.write(contentsOf: chunk)
                        } catch {
                            writeError = error
                            if let id = requestBox.id { manager.cancelDataRequest(id) }
                        }
                    }, completionHandler: { error in
                        if let writeError {
                            continuation.resume(throwing: writeError)
                        } else if let error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume(returning: ())
                        }
                    })
                    requestBox.set(id)
                    // A cancel that landed before the ID existed.
                    if Task.isCancelled { manager.cancelDataRequest(id) }
                }
            } onCancel: {
                if let id = requestBox.id { manager.cancelDataRequest(id) }
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: destination)
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    // MARK: Resource selection

    /// Edited assets: the edited render (fullSize*) first, optionally followed
    /// by the unedited original. Unedited assets: just the original.
    static func exportResources(for asset: PHAsset, includeOriginals: Bool) -> [ExportResource] {
        let resources = PHAssetResource.assetResources(for: asset)
        let isVideo = asset.mediaType == .video
        let editedTypes: [PHAssetResourceType] = isVideo ? [.fullSizeVideo] : [.fullSizePhoto]
        let originalTypes: [PHAssetResourceType] = isVideo ? [.video, .pairedVideo] : [.photo]

        let edited = editedTypes.lazy.compactMap { type in resources.first { $0.type == type } }.first
        let original = originalTypes.lazy.compactMap { type in resources.first { $0.type == type } }.first
            ?? resources.first

        let originalName = original.map { baseFileName(for: $0, asset: asset) }
            ?? fallbackFileName(for: asset)
        let originalBase = (originalName as NSString).deletingPathExtension

        if let edited {
            // Edited renders are named "FullSizeRender.jpg"; use the original's
            // name with the render's extension instead.
            let editedExt = (edited.originalFilename as NSString).pathExtension
            let editedName = editedExt.isEmpty ? originalName : "\(originalBase).\(editedExt)"
            var result = [ExportResource(resource: edited, role: .primary, fileName: editedName)]
            if includeOriginals, let original, original !== edited {
                let ext = (originalName as NSString).pathExtension
                let name = ext.isEmpty ? "\(originalBase) (Original)" : "\(originalBase) (Original).\(ext)"
                result.append(ExportResource(resource: original, role: .original, fileName: name))
            }
            return result
        }

        guard let original else { return [] }
        return [ExportResource(resource: original, role: .primary, fileName: originalName)]
    }

    /// True when the asset has an edited render.
    static func hasEdits(_ asset: PHAsset) -> Bool {
        let type: PHAssetResourceType = asset.mediaType == .video ? .fullSizeVideo : .fullSizePhoto
        return PHAssetResource.assetResources(for: asset).contains { $0.type == type }
    }

    // MARK: Helpers

    /// Checks local availability on a specific resource. Checking "any
    /// resource" is wrong: a thumbnail or adjustment-data resource is almost
    /// always cached locally even when the full-res original is iCloud-only.
    /// Note: "locallyAvailable" and "fileSize" are undocumented keys. Both
    /// fall back safely if a future iOS removes them.
    static func isLocallyAvailable(_ resource: PHAssetResource) -> Bool {
        (resource.value(forKey: "locallyAvailable") as? Bool) ?? false
    }

    static func isLocallyAvailable(_ asset: PHAsset) -> Bool {
        guard let primary = exportResources(for: asset, includeOriginals: false).first else { return false }
        return isLocallyAvailable(primary.resource)
    }

    static func knownSize(of resource: PHAssetResource) -> Int64? {
        guard let size = (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value, size > 0 else { return nil }
        return size
    }

    static func fallbackSize(for asset: PHAsset) -> Int64 {
        asset.mediaType == .video ? 45_000_000 : 4_000_000
    }

    private static func isNetworkAccessRequiredError(_ error: Error) -> Bool {
        let nsError = error as NSError
        // PHPhotosError.networkAccessRequired
        return nsError.domain == "PHPhotosErrorDomain" && nsError.code == 3164
    }

    private static func baseFileName(for resource: PHAssetResource, asset: PHAsset) -> String {
        resource.originalFilename.isEmpty ? fallbackFileName(for: asset) : resource.originalFilename
    }

    private static func fallbackFileName(for asset: PHAsset) -> String {
        let ext = asset.mediaType == .video ? "mov" : "jpg"
        let safeIdentifier = asset.localIdentifier.replacingOccurrences(of: "/", with: "_")
        return "\(safeIdentifier).\(ext)"
    }
}

/// Holds a PhotoKit request ID so the cancellation handler can reach it.
private final class RequestIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _id: PHAssetResourceDataRequestID?

    var id: PHAssetResourceDataRequestID? {
        lock.lock(); defer { lock.unlock() }
        return _id
    }

    func set(_ id: PHAssetResourceDataRequestID) {
        lock.lock(); _id = id; lock.unlock()
    }
}
