//
//  ZipExportEngine.swift
//  Grim
//
//  Created by rs on 30/07/2026.
//


//
//  ZipExportEngine.swift
//  Photo Export: streams files already on disk into one or more .zip parts,
//  rotating to a new part once the current one reaches its target size.
//
//  Requires ZIPFoundation (already a project dependency elsewhere — add the
//  pod/SPM package to this target if it isn't linked yet).
//

import Foundation
import ZIPFoundation

final class ZipExportEngine {

    struct PartPlan {
        let targetBytesPerPart: Int64
        let totalParts: Int
    }

    private let outputDirectory: URL
    private let baseName: String
    private var currentArchive: Archive?
    private var currentPartIndex = 0
    private var currentPartBytes: Int64 = 0
    private(set) var writtenPartURLs: [URL] = []

    init(outputDirectory: URL, baseName: String) {
        self.outputDirectory = outputDirectory
        self.baseName = baseName
    }

    /// Adds a file already on disk to the active archive part as `entryName`,
    /// rotating to a new part first if the current one has reached its target
    /// size. Reads the source file in chunks — never loads it fully into memory.
    func addFile(at fileURL: URL, entryName: String, plan: PartPlan) throws {
        let fileSize = fileSizeInBytes(of: fileURL)

        let needsNewPart = currentArchive == nil
            || (plan.totalParts > 1 && currentPartBytes + fileSize > plan.targetBytesPerPart)
        if needsNewPart {
            try startNewPart(plan: plan)
        }

        guard let archive = currentArchive else { return }
        let uniqueEntryName = uniqueName(entryName, in: archive)

        let fileHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? fileHandle.close() }

        try archive.addEntry(
            with: uniqueEntryName,
            type: .file,
            uncompressedSize: Int64(fileSize),
            provider: { position, size -> Data in
                fileHandle.seek(toFileOffset: UInt64(position))
                return fileHandle.readData(ofLength: size)
            }
        )

        currentPartBytes += fileSize
    }

    /// Closes out the active part and returns the URLs of every part written.
    func finish() -> [URL] {
        currentArchive = nil
        return writtenPartURLs
    }

    // MARK: Private

    private func startNewPart(plan: PartPlan) throws {
        currentPartIndex += 1
        currentPartBytes = 0

        let suffix = plan.totalParts > 1 ? " Part \(currentPartIndex) of \(plan.totalParts)" : ""
        let partURL = outputDirectory.appendingPathComponent("\(baseName)\(suffix).zip")

        if FileManager.default.fileExists(atPath: partURL.path) {
            try? FileManager.default.removeItem(at: partURL)
        }

        guard let archive = Archive(url: partURL, accessMode: .create) else {
            throw PhotoExportError.exportDirectoryUnavailable
        }

        currentArchive = archive
        writtenPartURLs.append(partURL)
    }

    private func uniqueName(_ name: String, in archive: Archive) -> String {
        var candidate = name
        var attempt = 1
        while archive[candidate] != nil {
            let ext = (name as NSString).pathExtension
            let base = (name as NSString).deletingPathExtension
            candidate = ext.isEmpty ? "\(base) (\(attempt))" : "\(base) (\(attempt)).\(ext)"
            attempt += 1
        }
        return candidate
    }

    private func fileSizeInBytes(of url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? 0
    }
}
