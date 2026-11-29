//
//  ZipExportEngine.swift
//  Grim
//
//  Photo Export: streams files already on disk into one or more .zip parts.
//  The caller decides when a part is full (`shouldClosePart`) and closes it
//  (`closeCurrentPart`), so it can verify or share each part before the
//  next one starts.
//
//  Naming:
//  - Split mode: parts stay hidden ".partial" files until finish(), which
//    names them "<base> Part N of M.zip" with the real M.
//  - Rolling mode: each part gets "<base> Part N.zip" as soon as it closes,
//    because it may be shared before the total is known.
//  Stopped runs get " (Incomplete)" on any part that wasn't finished.
//
//  Not thread-safe: use from one task at a time. The view model calls it off
//  the main thread so writing gigabytes never blocks the UI.
//
//  Requires ZIPFoundation 0.9.13 or later (64-bit sizes / ZIP64).
//

import Foundation
import ZIPFoundation

final class ZipExportEngine: @unchecked Sendable {

    struct PartPlan {
        let targetBytesPerPart: Int64
        /// Split mode: never more than this many parts. Ignored when rolling.
        let maxParts: Int
        let rolling: Bool
    }

    private let outputDirectory: URL
    private let baseName: String
    private let plan: PartPlan

    private var currentArchive: Archive?
    private var currentPartialURL: URL?
    private var currentPartBytes: Int64 = 0
    /// Entry name -> size in the current part. A dictionary lookup is O(1);
    /// asking the Archive re-reads its whole central directory every time.
    private var currentEntries: [String: Int64] = [:]
    private var currentAssetIDs = Set<String>()

    /// Split mode: closed parts still under their ".partial" name.
    private var closedPartials: [URL] = []
    /// Final URLs of parts that are done and named (rolling mode, or after finish).
    private(set) var finishedURLs: [URL] = []

    private(set) var currentPartIndex = 0

    init(outputDirectory: URL, baseName: String, plan: PartPlan) {
        self.outputDirectory = outputDirectory
        self.baseName = baseName
        self.plan = plan
    }

    /// True when the open part has data and `incomingBytes` would push it
    /// past the target size (and another part is allowed).
    func shouldClosePart(beforeAdding incomingBytes: Int64) -> Bool {
        guard currentArchive != nil, currentPartBytes > 0 else { return false }
        guard currentPartBytes + incomingBytes > plan.targetBytesPerPart else { return false }
        return plan.rolling || currentPartIndex < plan.maxParts
    }

    /// Adds a file already on disk to the open part (starting one if needed)
    /// as `entryName`. Reads in chunks; never loads the file into memory.
    func addFile(at fileURL: URL, entryName: String, modificationDate: Date?, assetID: String) throws {
        if currentArchive == nil {
            try startNewPart()
        }
        guard let archive = currentArchive else { return }

        let fileSize = Self.fileSize(of: fileURL)
        let name = uniqueName(entryName)
        let fileHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? fileHandle.close() }

        do {
            try archive.addEntry(
                with: name,
                type: .file,
                uncompressedSize: fileSize,
                modificationDate: modificationDate ?? Date(),
                compressionMethod: .none,   // photos and videos don't compress
                provider: { position, size -> Data in
                    try fileHandle.seek(toOffset: UInt64(position))
                    return try fileHandle.read(upToCount: size) ?? Data()
                }
            )
        } catch {
            if PhotoExportError.isOutOfSpace(error) { throw PhotoExportError.outOfSpace }
            throw error
        }

        currentEntries[name] = fileSize
        currentAssetIDs.insert(assetID)
        currentPartBytes += fileSize
    }

    /// Closes the open part and returns it, or nil if no part is open.
    /// Rolling mode renames it to its final name right away.
    func closeCurrentPart() -> ExportPart? {
        guard let partialURL = currentPartialURL else { return nil }
        currentArchive = nil   // releases the file handle; the ZIP is complete

        var url = partialURL
        if plan.rolling {
            let final = outputDirectory.appendingPathComponent("\(baseName) Part \(currentPartIndex).zip")
            if Self.move(partialURL, to: final) { url = final }
            finishedURLs.append(url)
        } else {
            closedPartials.append(partialURL)
        }

        let part = ExportPart(
            index: currentPartIndex,
            url: url,
            bytes: currentPartBytes,
            entrySizes: currentEntries,
            assetIDs: currentAssetIDs
        )
        currentPartialURL = nil
        currentPartBytes = 0
        currentEntries = [:]
        currentAssetIDs = []
        return part
    }

    /// Deletes a closed part (rolling mode, after it was shared).
    func deletePart(_ part: ExportPart) {
        try? FileManager.default.removeItem(at: part.url)
        finishedURLs.removeAll { $0 == part.url }
    }

    /// Part file names so far (informational, for the manifest).
    var partFileNamesSoFar: [String] {
        (finishedURLs + closedPartials + [currentPartialURL].compactMap { $0 }).map(\.lastPathComponent)
    }

    /// Closes anything still open and gives every part its final name.
    /// `complete == false` marks unfinished parts " (Incomplete)".
    /// Returns the URLs of the parts still on disk.
    @discardableResult
    func finish(complete: Bool) -> [URL] {
        let openPartial = currentPartialURL
        currentArchive = nil
        currentPartialURL = nil

        let incomplete = complete ? "" : " (Incomplete)"

        if plan.rolling {
            if let openPartial {
                let final = outputDirectory.appendingPathComponent("\(baseName)\(incomplete) Part \(currentPartIndex).zip")
                finishedURLs.append(Self.move(openPartial, to: final) ? final : openPartial)
            }
        } else {
            let partials = closedPartials + [openPartial].compactMap { $0 }
            let total = partials.count
            for (offset, partial) in partials.enumerated() {
                let suffix = total > 1 ? " Part \(offset + 1) of \(total)" : ""
                let final = outputDirectory.appendingPathComponent("\(baseName)\(incomplete)\(suffix).zip")
                finishedURLs.append(Self.move(partial, to: final) ? final : partial)
            }
            closedPartials = []
        }

        return finishedURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// A crash or force-quit mid-export leaves hidden ".partial" parts whose
    /// contents may already be recorded in the manifest. Give them a visible
    /// "(Incomplete)" name so they show up in History. Call before a new run.
    static func recoverOrphanedParts(in directory: URL) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for url in files where url.lastPathComponent.hasPrefix(".") && url.pathExtension == "partial" {
            // ".<base>.part<N>.zip.partial"
            var name = url.lastPathComponent
            name.removeFirst()
            name = (name as NSString).deletingPathExtension          // drop ".partial"
            name = (name as NSString).deletingPathExtension          // drop ".zip"
            let partSuffix = (name as NSString).pathExtension        // "part<N>"
            let base = (name as NSString).deletingPathExtension
            let index = partSuffix.hasPrefix("part") ? String(partSuffix.dropFirst(4)) : ""
            let finalName = index.isEmpty || index == "1"
                ? "\(base) (Incomplete).zip"
                : "\(base) (Incomplete) Part \(index).zip"
            let destination = directory.appendingPathComponent(finalName)
            if fm.fileExists(atPath: destination.path) { continue }
            try? fm.moveItem(at: url, to: destination)
        }
    }

    // MARK: Private

    private func startNewPart() throws {
        currentPartIndex += 1
        currentPartBytes = 0
        currentEntries = [:]
        currentAssetIDs = []

        let partialURL = outputDirectory.appendingPathComponent(".\(baseName).part\(currentPartIndex).zip.partial")
        try? FileManager.default.removeItem(at: partialURL)

        guard let archive = Archive(url: partialURL, accessMode: .create) else {
            throw PhotoExportError.exportDirectoryUnavailable
        }
        currentArchive = archive
        currentPartialURL = partialURL
    }

    private func uniqueName(_ name: String) -> String {
        guard currentEntries[name] != nil else { return name }
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        var attempt = 1
        var candidate = name
        while currentEntries[candidate] != nil {
            candidate = ext.isEmpty ? "\(base) (\(attempt))" : "\(base) (\(attempt)).\(ext)"
            attempt += 1
        }
        return candidate
    }

    private static func move(_ from: URL, to: URL) -> Bool {
        try? FileManager.default.removeItem(at: to)
        do {
            try FileManager.default.moveItem(at: from, to: to)
            return true
        } catch {
            return false
        }
    }

    private static func fileSize(of url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? 0
    }
}
