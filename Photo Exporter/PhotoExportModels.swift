//
//  PhotoExportModels.swift
//  Grim
//
//  Photo Export: enums, settings, and state. No logic here.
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
        case .all: return "All"
        case .photosOnly: return "Photos"
        case .videosOnly: return "Videos"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "square.stack"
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
        self == .single ? "1 file" : "\(rawValue)"
    }

    var footerDescription: String {
        self == .single
            ? "Everything goes into one ZIP."
            : "Split into up to \(rawValue) ZIPs of roughly equal size. Handy for AirDrop or upload limits."
    }
}

// MARK: - Rolling Part Size

/// Part size when "Share each part as it finishes" is on. All sizes stay
/// under 4 GiB, so parts fit on FAT32-formatted USB drives.
enum RollingPartSize: Int64, CaseIterable, Identifiable {
    case oneGB = 1_000_000_000
    case twoGB = 2_000_000_000
    case fourGB = 4_000_000_000

    var id: Int64 { rawValue }

    var title: String {
        switch self {
        case .oneGB: return "1 GB"
        case .twoGB: return "2 GB"
        case .fourGB: return "4 GB"
        }
    }
}

// MARK: - Backup Mode

/// Full exports everything; incremental exports only what changed since the
/// last backup of the same album + media type.
enum PhotoExportMode: String, CaseIterable, Identifiable {
    case full
    case incremental

    var id: String { rawValue }

    var title: String {
        switch self {
        case .full: return "Everything"
        case .incremental: return "New & Edited"
        }
    }
}

// MARK: - Export Settings (user-facing options)

struct PhotoExportSettings: Equatable {
    var mediaType: PhotoExportMediaType = .all
    var mode: PhotoExportMode = .full
    var skipICloudOnlyMedia: Bool = false
    var keepScreenAwake: Bool = true
    var parts: PhotoExportParts = .single
    /// Edited items are always exported as edited. When this is on, the
    /// unedited original is added next to it as "<name> (Original).<ext>".
    var includeOriginalsOfEdits: Bool = false
    /// Re-read every part after it's written and check each file's CRC.
    var verifyAfterExport: Bool = true
    /// Pause after each part so it can be shared (and deleted) before the
    /// next one is written. Lets an export be bigger than free space.
    var rollingParts: Bool = false
    var rollingPartSize: RollingPartSize = .fourGB

    var incremental: Bool { mode == .incremental }

    /// Settings that don't change what gets exported (so no re-estimate).
    func sameContent(as other: PhotoExportSettings) -> Bool {
        mediaType == other.mediaType
            && mode == other.mode
            && skipICloudOnlyMedia == other.skipICloudOnlyMedia
            && includeOriginalsOfEdits == other.includeOriginalsOfEdits
    }
}

// MARK: - Album Reference

struct PhotoExportAlbum: Identifiable, Hashable {
    enum Kind { case allPhotos, user, smart }

    let id: String
    let title: String
    let assetCollection: PHAssetCollection?
    var kind: Kind = .user
    /// nil when unknown (PhotoKit didn't report a cheap count).
    var itemCount: Int?

    static let allPhotos = PhotoExportAlbum(id: "__all_photos__", title: "All Photos", assetCollection: nil, kind: .allPhotos)

    static func == (lhs: PhotoExportAlbum, rhs: PhotoExportAlbum) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - Photo Library Access

enum PhotoLibraryAccess: Equatable {
    case unknown
    case full
    /// "Selected photos" only. Deletions can't be detected in this mode.
    case limited
    case denied
}

// MARK: - Size Estimate

struct PhotoExportEstimate: Equatable {
    var totalBytes: Int64 = 0
    var itemCount: Int = 0
    /// Largest single file, used for the free-space check (one file sits in
    /// scratch while it's being zipped).
    var largestItemBytes: Int64 = 0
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

    /// e.g. "12 new · 3 edited · 1,204 already backed up"; nil for full exports.
    var incrementalSummary: String? {
        guard isIncremental else { return nil }
        var parts = ["\(newCount.formatted()) new", "\(modifiedCount.formatted()) edited", "\(unchangedCount.formatted()) already backed up"]
        if deletedCount > 0 { parts.append("\(deletedCount.formatted()) removed from library (kept in backup)") }
        if iCloudSkippedCount > 0 { parts.append("\(iCloudSkippedCount.formatted()) iCloud-only skipped") }
        return parts.joined(separator: " · ")
    }

    /// Bytes that must be free before starting: the ZIPs (or, with rolling
    /// parts, one part), plus one item in scratch, plus headroom so the
    /// phone isn't left completely full.
    func requiredFreeBytes(for settings: PhotoExportSettings) -> Int64 {
        let headroom: Int64 = 500_000_000
        let onDisk = settings.rollingParts
            ? min(totalBytes, settings.rollingPartSize.rawValue + largestItemBytes)
            : totalBytes
        let zipOverhead = Int64(Double(onDisk) * 0.02)
        return onDisk + zipOverhead + largestItemBytes + headroom
    }
}

// MARK: - Export Progress

struct PhotoExportProgress: Equatable {
    enum Phase: Equatable {
        case exporting
        /// Re-reading a finished part to check it.
        case verifying(part: Int)
    }

    var phase: Phase = .exporting
    var completedItems: Int = 0
    var totalItems: Int = 0
    var skippedItems: Int = 0
    var currentPartIndex: Int = 1
    var totalParts: Int = 1
    var bytesWritten: Int64 = 0
    var expectedBytes: Int64 = 0
    var startedAt: Date = Date()
    var currentItemName: String?
    /// For the live thumbnail in the progress ring.
    var currentAssetID: String?
    var partsShared: Int = 0

    /// Bytes per second so far; nil until there's enough data.
    func throughput(now: Date = Date()) -> Double? {
        let elapsed = now.timeIntervalSince(startedAt)
        guard elapsed > 3, bytesWritten > 0 else { return nil }
        return Double(bytesWritten) / elapsed
    }

    var fractionComplete: Double {
        if expectedBytes > 0 {
            return min(Double(bytesWritten) / Double(expectedBytes), 1)
        }
        return totalItems == 0 ? 0 : Double(completedItems) / Double(totalItems)
    }

    /// Simple linear ETA; nil until there's enough data to be useful.
    func estimatedTimeRemaining(now: Date = Date()) -> TimeInterval? {
        let elapsed = now.timeIntervalSince(startedAt)
        let fraction = fractionComplete
        guard elapsed > 5, fraction > 0.02, fraction < 1 else { return nil }
        return elapsed / fraction - elapsed
    }
}

// MARK: - Parts and verification

enum ExportVerificationStatus: String, Equatable {
    case verified
    case failed
}

/// A ZIP part that has been closed (no more files go into it).
struct ExportPart: Identifiable, Equatable {
    let index: Int
    var url: URL
    let bytes: Int64
    /// Entry path -> uncompressed size, for verification.
    let entrySizes: [String: Int64]
    /// Assets with at least one file in this part.
    let assetIDs: Set<String>
    var verification: ExportVerificationStatus?
    /// The share sheet reported a completed share for this part.
    var wasShared = false

    var id: Int { index }
    var itemCount: Int { assetIDs.count }
}

/// What to do with a finished part in rolling mode.
enum ExportPartDecision {
    /// It was shared; delete it to free space and continue.
    case deleteAndContinue
    /// Keep it on the iPhone and continue.
    case keepAndContinue
    /// Delete it without having shared it; its items are re-exported next time.
    case discardAndContinue
    case stop
}

// MARK: - Export Lifecycle State

/// What the screen is doing right now. The outcome of the last run lives
/// separately in `PhotoExportResult`, so finishing a run never blocks
/// starting the next one.
enum PhotoExportState: Equatable {
    case idle
    case needsAccess
    case estimating
    case ready(PhotoExportEstimate)
    case exporting(PhotoExportProgress)
    /// Rolling parts: paused until the user shares and decides on this part.
    case awaitingPartDecision(PhotoExportProgress, ExportPart)

    var progress: PhotoExportProgress? {
        switch self {
        case .exporting(let p), .awaitingPartDecision(let p, _): return p
        default: return nil
        }
    }
}

/// Outcome of the most recent run, shown as a card until dismissed.
struct PhotoExportResult: Equatable, Identifiable {
    enum Outcome: Equatable {
        case finished
        /// Stopped by the user. Partial ZIPs are kept (their contents are
        /// recorded in the manifest) and named "(Incomplete)".
        case cancelled
        case failed(String)
    }

    let id = UUID()
    var outcome: Outcome
    /// Export files still on this iPhone.
    var urls: [URL] = []
    var exported: Int = 0
    var skipped: Int = 0
    var partsVerified: Int = 0
    var partsFailedVerification: Int = 0
    /// Items taken back out of the backup record (failed check or a part
    /// deleted without sharing). New & Edited exports them again.
    var itemsToRetry: Int = 0
    var partsShared: Int = 0
    var partsDeleted: Int = 0
}

// MARK: - Errors

enum PhotoExportError: LocalizedError {
    case libraryAccessDenied
    case noAssetsToExport
    case nothingNewToExport
    case exportDirectoryUnavailable
    case assetResourceUnavailable(String)
    case insufficientStorage(required: Int64, available: Int64)
    case outOfSpace

    var errorDescription: String? {
        switch self {
        case .libraryAccessDenied:
            return "Photo library access is required to export media."
        case .noAssetsToExport:
            return "No media matched the selected filters."
        case .nothingNewToExport:
            return "Everything is already backed up. Nothing new or edited since the last backup."
        case .exportDirectoryUnavailable:
            return "Couldn't create a location to write the export."
        case .assetResourceUnavailable(let identifier):
            return "Couldn't read data for asset \(identifier)."
        case let .insufficientStorage(required, available):
            let need = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
            let have = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
            return "Not enough free space. This export needs about \(need) and \(have) is free. Try more parts and share each one as it finishes, or free up space."
        case .outOfSpace:
            return "Your iPhone ran out of storage. Items exported so far were kept and will be skipped next time with New & Edited."
        }
    }

    /// True for "disk full" errors from Foundation or POSIX.
    static func isOutOfSpace(_ error: Error) -> Bool {
        if case PhotoExportError.outOfSpace = error { return true }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError { return true }
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            return isOutOfSpace(underlying)
        }
        return false
    }
}
