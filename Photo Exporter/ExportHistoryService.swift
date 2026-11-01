//
//  ExportHistoryService.swift
//  Grim
//
//  Created by rs on 30/07/2026.
//


//
//  ExportHistoryService.swift
//  Photo Export: lists and deletes completed exports from Documents/Exports.
//  Multi-part exports ("<name> Part N of M.zip") are grouped into one entry
//  since they were produced by a single backup run.
//

import Foundation

actor ExportHistoryService {

    private let fileManager = FileManager.default

    private var exportsDirectory: URL {
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Exports", isDirectory: true)
    }

    func loadEntries() -> [ExportHistoryEntry] {
        guard let files = try? fileManager.contentsOfDirectory(
            at: exportsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: .skipsHiddenFiles
        ) else {
            return []
        }

        let zipFiles = files.filter { $0.pathExtension.lowercased() == "zip" }

        var groups: [String: [URL]] = [:]
        for url in zipFiles {
            groups[Self.baseName(for: url), default: []].append(url)
        }

        let entries: [ExportHistoryEntry] = groups.compactMap { baseName, urls in
            let sortedURLs = urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard let earliestDate = sortedURLs.compactMap(modificationDate(of:)).min() else { return nil }
            let totalBytes = sortedURLs.reduce(Int64(0)) { $0 + fileSize(of: $1) }

            return ExportHistoryEntry(
                id: baseName,
                title: baseName,
                fileURLs: sortedURLs,
                totalBytes: totalBytes,
                createdAt: earliestDate
            )
        }

        return entries.sorted { $0.createdAt > $1.createdAt }
    }

    func delete(_ entry: ExportHistoryEntry) {
        for url in entry.fileURLs {
            try? fileManager.removeItem(at: url)
        }
    }

    // MARK: Helpers

    /// Strips a " Part N of M" suffix so all parts of one export group together.
    private static func baseName(for url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        if let range = name.range(of: " Part \\d+ of \\d+$", options: .regularExpression) {
            return String(name[name.startIndex..<range.lowerBound])
        }
        return name
    }

    private func modificationDate(of url: URL) -> Date? {
        (try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    private func fileSize(of url: URL) -> Int64 {
        (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }
}
