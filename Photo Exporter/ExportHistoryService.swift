//
//  ExportHistoryService.swift
//  Grim
//
//  Photo Export: lists and deletes exports in Documents/Exports.
//  Multi-part exports ("<name> Part N of M.zip") are grouped into one entry
//  since they were produced by a single run. Parts still being written are
//  hidden ".partial" files and never listed.
//

import Foundation

actor ExportHistoryService {

    private let fileManager = FileManager.default

    func loadEntries() -> [ExportHistoryEntry] {
        guard let files = try? fileManager.contentsOfDirectory(
            at: PhotoExportPaths.exports,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey],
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
            let sortedURLs = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            guard let earliestDate = sortedURLs.compactMap(Self.date(of:)).min() else { return nil }
            let totalBytes = sortedURLs.reduce(Int64(0)) { $0 + Self.fileSize(of: $1) }
            let isIncomplete = baseName.hasSuffix(" (Incomplete)")
            let title = isIncomplete ? String(baseName.dropLast(" (Incomplete)".count)) : baseName

            let marks = sortedURLs.map(ExportVerificationMark.get)
            let verification: ExportVerificationStatus? =
                marks.contains(.failed) ? .failed
                : (marks.allSatisfy { $0 == .verified } ? .verified : nil)

            return ExportHistoryEntry(
                id: baseName,
                title: title,
                fileURLs: sortedURLs,
                totalBytes: totalBytes,
                createdAt: earliestDate,
                kind: title.hasPrefix("Photo Export Patch") ? .patch : .full,
                isIncomplete: isIncomplete,
                verification: verification
            )
        }

        return entries.sorted { $0.createdAt > $1.createdAt }
    }

    /// Returns the URLs that couldn't be removed (empty on success).
    func delete(_ entry: ExportHistoryEntry) -> [URL] {
        entry.fileURLs.filter { url in
            do {
                try fileManager.removeItem(at: url)
                return false
            } catch {
                return fileManager.fileExists(atPath: url.path)
            }
        }
    }

    // MARK: Helpers

    /// Strips a " Part N of M" (or " Part N" for recovered parts) suffix so
    /// all parts of one export group together.
    private static func baseName(for url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        if let range = name.range(of: " Part \\d+( of \\d+)?$", options: .regularExpression) {
            return String(name[name.startIndex..<range.lowerBound])
        }
        return name
    }

    private static func date(of url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return values?.creationDate ?? values?.contentModificationDate
    }

    private static func fileSize(of url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? 0
    }
}
