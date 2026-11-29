//
//  ExportHistoryEntry.swift
//  Grim
//
//  Photo Export: a completed export on disk, possibly spanning multiple
//  ZIP parts that share a base name.
//

import Foundation

struct ExportHistoryEntry: Identifiable, Equatable {
    enum Kind: Equatable {
        /// A full export (start of a backup set).
        case full
        /// An incremental "New & Edited" export.
        case patch
    }

    let id: String
    /// File base name, e.g. "Photo Export 2026-11-28 203000".
    let title: String
    let fileURLs: [URL]
    let totalBytes: Int64
    let createdAt: Date
    let kind: Kind
    /// Cancelled, failed or interrupted run. Still valid ZIPs.
    let isIncomplete: Bool
    /// nil = not checked (verification off, or an older export).
    let verification: ExportVerificationStatus?

    var isMultiPart: Bool { fileURLs.count > 1 }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    var kindTitle: String {
        switch kind {
        case .full: return "Full backup"
        case .patch: return "New & Edited"
        }
    }
}
