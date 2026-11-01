//
//  ExportHistoryEntry.swift
//  Grim
//
//  Created by rs on 30/07/2026.
//


//
//  ExportHistoryModels.swift
//  Photo Export: a completed export on disk, possibly spanning multiple
//  ZIP parts that share a base name.
//

import Foundation

struct ExportHistoryEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let fileURLs: [URL]
    let totalBytes: Int64
    let createdAt: Date

    var isMultiPart: Bool { fileURLs.count > 1 }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }
}
