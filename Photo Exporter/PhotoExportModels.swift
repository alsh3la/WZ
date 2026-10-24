//
//  PhotoExportModels.swift
//  Photo Export: enums, settings, and state — no logic here.
//

import Foundation
import Photos

// MARK: - Media Type Filter

enum PhotoExportMediaType: String, CaseIterable, Identifiable {
    case all
    case photosOnly
    case videosOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All Media"
        case .photosOnly: return "Photos Only"
        case .videosOnly: return "Videos Only"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "tray.full"
        case .photosOnly: return "photo"
        case .videosOnly: return "film"
        }
    }

    /// Predicate fragment matching this media type; nil means "no filter".
    var mediaTypePredicate: NSPredicate? {
        switch self {
        case .all:
            return nil
        case .photosOnly:
            return NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        case .videosOnly:
            return NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        }
    }
}

// MARK: - Export Parts

enum PhotoExportParts: Int, CaseIterable, Identifiable {
    case single = 1
    case two = 2
    case three = 3
    case four = 4
    case five = 5

    var id: Int { rawValue }

    var title: String {
        self == .single ? "Single" : "\(rawValue) Parts"
    }

    var footerDescription: String {
        self == .single
            ? "All media will be exported into one ZIP."
            : "Media will be split across \(rawValue) ZIP files of roughly equal size."
    }
}

// MARK: - Export Settings (user-facing options)

struct PhotoExportSettings {
    var mediaType: PhotoExportMediaType = .all
    var skipICloudOnlyMedia: Bool = false
    var keepScreenAwake: Bool = true
    var parts: PhotoExportParts = .single
    /// Export only new/changed assets since the most recent matching backup.
    var incremental: Bool = false
}

// MARK: - Album Reference

struct PhotoExportAlbum: Identifiable, Hashable {
    let id: String
    let title: String
    let assetCollection: PHAssetCollection?

    static let allPhotos = PhotoExportAlbum(id: "__all_photos__", title: "All Photos", assetCollection: nil)

    static func == (lhs: PhotoExportAlbum, rhs: PhotoExportAlbum) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - Size Estimate

struct PhotoExportEstimate {
    var totalBytes: Int64 = 0
    var itemCount: Int = 0
    /// True when one or more items had to be size-estimated by heuristic
    /// rather than read from the asset resource (e.g. iCloud-only assets).
    var isApproximate: Bool = true

    // Incremental breakdown (all zero for a full export).
    var newCount: Int = 0
    var modifiedCount: Int = 0
    var unchangedCount: Int = 0
    var deletedCount: Int = 0
    var iCloudSkippedCount: Int = 0
    var isIncremental: Bool = false

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    /// e.g. "12 new · 3 edited · 1,204 unchanged"; nil for full exports.
    var incrementalSummary: String? {
        guard isIncremental else { return nil }
        var parts = ["\(newCount.formatted()) new", "\(modifiedCount.formatted()) edited", "\(unchangedCount.formatted()) unchanged"]
        if deletedCount > 0 { parts.append("\(deletedCount.formatted()) removed from library (kept in backup)") }
        if iCloudSkippedCount > 0 { parts.append("\(iCloudSkippedCount.formatted()) iCloud-only skipped") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Export Progress

struct PhotoExportProgress: Equatable {
    var completedItems: Int = 0
    var totalItems: Int = 0
    var skippedItems: Int = 0
    var currentPartIndex: Int = 1
    var totalParts: Int = 1
    var bytesWritten: Int64 = 0

    var fractionComplete: Double {
        totalItems == 0 ? 0 : Double(completedItems) / Double(totalItems)
    }
}

// MARK: - Export Lifecycle State

enum PhotoExportState: Equatable {
    case idle
    case estimating
    case ready(PhotoExportEstimate)
    case exporting(PhotoExportProgress)
    case finished([URL])
    case failed(String)
    case cancelled

    static func == (lhs: PhotoExportState, rhs: PhotoExportState) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle), (.estimating, .estimating), (.cancelled, .cancelled):
            return true
        case let (.ready(a), .ready(b)):
            return a.totalBytes == b.totalBytes && a.itemCount == b.itemCount
        case let (.exporting(a), .exporting(b)):
            return a == b
        case let (.finished(a), .finished(b)):
            return a == b
        case let (.failed(a), .failed(b)):
            return a == b
        default:
            return false
        }
    }
}

// MARK: - Errors

enum PhotoExportError: LocalizedError {
    case libraryAccessDenied
    case noAssetsToExport
    case exportDirectoryUnavailable
    case assetResourceUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .libraryAccessDenied:
            return "Photo library access is required to export media."
        case .noAssetsToExport:
            return "No media matched the selected filters."
        case .exportDirectoryUnavailable:
            return "Couldn't create a location to write the export."
        case .assetResourceUnavailable(let identifier):
            return "Couldn't read data for asset \(identifier)."
        }
    }
}
