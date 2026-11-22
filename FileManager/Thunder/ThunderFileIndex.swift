//
//  ThunderFileIndex.swift
//  Streaming enumeration + a facts cache with lazy metadata (EXIF, audio tags, video info).
//
//  The Library's own search (LibrarySearch) has no persistent index: it walks the tree per query.
//  Thunder therefore keeps the only cache. After any Thunder run the Library list, search results
//  and storage gauge are refreshed through the existing "FileDownloaded" notification.
//
//  Skipped: hidden items (.Trash, dot-files, ".x.icloud" placeholders), symlinks (never followed, so
//  no loops), and Thunder temp hops. Packages (.app, .rtfd, .photoslibrary, .xcodeproj, …) are single
//  items. Folders themselves are not rule targets.
//

import Foundation
import UniformTypeIdentifiers
import ImageIO
import AVFoundation

nonisolated struct ThunderScanRoot: Hashable, Sendable {
    let url: URL
    let recursive: Bool
}

actor ThunderFileIndex {
    private nonisolated struct Entry: Sendable {
        var facts: ThunderFileFacts
        var stamp: String   // size + modification time
    }

    private var cache: [String: Entry] = [:]
    private let maxEntries = 120_000

    // MARK: Streaming scan

    /// Streams facts in chunks. Enumeration runs off the actor at utility priority and stops on
    /// cancellation. Unreadable folders and vanished items are logged and skipped.
    nonisolated func scan(_ roots: [ThunderScanRoot], only: [URL]? = nil,
                          chunkSize: Int = 1_000) -> AsyncThrowingStream<[ThunderFileFacts], Error> {
        AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task.detached(priority: .utility) {
                do {
                    var batch: [ThunderFileFacts] = []
                    batch.reserveCapacity(chunkSize)
                    let emit: (ThunderFileFacts) -> Void = { f in
                        batch.append(f)
                        if batch.count >= chunkSize {
                            continuation.yield(batch)
                            batch.removeAll(keepingCapacity: true)
                        }
                    }
                    if let only {
                        for url in only {
                            try Task.checkCancellation()
                            guard let root = roots.first(where: { Self.isInside(url, $0) }),
                                  let f = Self.facts(for: url, scopeRoot: root.url) else { continue }
                            emit(f)
                        }
                    } else {
                        for root in roots {
                            try Self.walk(root, emit: emit)
                        }
                    }
                    if !batch.isEmpty { continuation.yield(batch) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private nonisolated static func isInside(_ url: URL, _ root: ThunderScanRoot) -> Bool {
        let r = root.url.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        guard p.hasPrefix(r + "/") else { return false }
        return root.recursive || url.deletingLastPathComponent().standardizedFileURL.path == r
    }

    nonisolated static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey, .fileSizeKey,
        .creationDateKey, .contentModificationDateKey, .addedToDirectoryDateKey, .contentTypeKey
    ]

    nonisolated static func walk(_ root: ThunderScanRoot, emit: (ThunderFileFacts) -> Void) throws {
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !root.recursive { options.insert(.skipsSubdirectoryDescendants) }
        guard let e = FileManager.default.enumerator(at: root.url, includingPropertiesForKeys: keys, options: options,
                                                     errorHandler: { url, error in
            ThunderLog.index.notice("Skipped \(url.lastPathComponent, privacy: .private): \(error.localizedDescription, privacy: .public)")
            return true
        }) else {
            throw ThunderError.scopeUnavailable(root.url.path)
        }
        var n = 0
        while let next = e.nextObject() {
            guard let url = next as? URL else { continue }
            n += 1
            if n % 256 == 0 { try Task.checkCancellation() }
            if let f = facts(for: url, scopeRoot: root.url) { emit(f) }
        }
    }

    /// Facts for one item, or nil for folders, symlinks, hidden items and placeholders.
    nonisolated static func facts(for url: URL, scopeRoot: URL) -> ThunderFileFacts? {
        let name = url.lastPathComponent
        if name.hasPrefix(".") || name.hasSuffix(".icloud") || name.hasPrefix(ThunderPaths.tempPrefix) { return nil }
        guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
        if v.isSymbolicLink == true || v.isHidden == true { return nil }
        let isPackage = v.isPackage == true
        if v.isDirectory == true && !isPackage { return nil }
        let size = isPackage ? LibraryStore.footprint(of: url) : Int64(v.fileSize ?? 0)
        return ThunderFileFacts(url: url, scopeRoot: scopeRoot, isPackage: isPackage, size: size,
                                created: v.creationDate, modified: v.contentModificationDate,
                                added: v.addedToDirectoryDate,
                                typeIdentifier: v.contentType?.identifier ?? UTType(filenameExtension: url.pathExtension)?.identifier,
                                tags: ThunderXattr.tags(url), stamps: ThunderXattr.stamps(url),
                                meta: ThunderMetadata())
    }

    // MARK: Metadata (lazy, cached)

    /// Adds the metadata `needs` asks for, reusing cached values when size and date are unchanged.
    func enrich(_ facts: [ThunderFileFacts], needs: ThunderMetadataNeeds) async -> [ThunderFileFacts] {
        guard !needs.isEmpty else { return facts }
        var out: [ThunderFileFacts] = []
        out.reserveCapacity(facts.count)
        for var f in facts {
            if Task.isCancelled { out.append(f); continue }
            let key = ThunderNaming.key(f.url)
            let stamp = Self.versionStamp(f)
            if let hit = cache[key], hit.stamp == stamp {
                f.meta = hit.facts.meta
            }
            let missing = ThunderMetadataNeeds(rawValue: needs.rawValue & ~f.meta.loaded.rawValue)
            if !missing.isEmpty {
                f.meta = await Self.load(missing, for: f, into: f.meta)
                store(key, Entry(facts: f, stamp: stamp))
            }
            out.append(f)
        }
        return out
    }

    func invalidate(_ urls: [URL]) {
        for u in urls { cache[ThunderNaming.key(u)] = nil }
    }

    func invalidate(under root: URL) {
        let prefix = ThunderNaming.key(root) + "/"
        cache = cache.filter { !$0.key.hasPrefix(prefix) }
    }

    func clear() { cache.removeAll() }

    private func store(_ key: String, _ entry: Entry) {
        if cache.count >= maxEntries { cache.removeAll(keepingCapacity: true) }
        cache[key] = entry
    }

    private nonisolated static func versionStamp(_ f: ThunderFileFacts) -> String {
        "\(f.size)|\(f.modified?.timeIntervalSince1970 ?? 0)"
    }

    private nonisolated static func load(_ needs: ThunderMetadataNeeds, for f: ThunderFileFacts,
                             into base: ThunderMetadata) async -> ThunderMetadata {
        var m = base
        let kind = f.kind
        if needs.contains(.exif) {
            if kind == .images { readImage(f.url, into: &m) }
            m.loaded.insert(.exif)
        }
        if needs.contains(.audio) {
            if kind == .audio || kind == .videos { await readAudioTags(f.url, into: &m) }
            m.loaded.insert(.audio)
        }
        if needs.contains(.video) {
            if kind == .videos { await readVideo(f.url, into: &m) }
            m.loaded.insert(.video)
        }
        return m
    }

    private nonisolated static func readImage(_ url: URL, into m: inout ThunderMetadata) {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, opts) as? [CFString: Any] else { return }
        m.pixelWidth = props[kCGImagePropertyPixelWidth] as? Int
        m.pixelHeight = props[kCGImagePropertyPixelHeight] as? Int
        m.hasGPS = props[kCGImagePropertyGPSDictionary] != nil
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            let make = (tiff[kCGImagePropertyTIFFMake] as? String) ?? ""
            let model = (tiff[kCGImagePropertyTIFFModel] as? String) ?? ""
            let camera = model.lowercased().hasPrefix(make.lowercased()) ? model : "\(make) \(model)"
            let trimmed = camera.trimmingCharacters(in: .whitespaces)
            m.camera = trimmed.isEmpty ? nil : trimmed
        }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let raw = (exif[kCGImagePropertyExifDateTimeOriginal] as? String)
                ?? (exif[kCGImagePropertyExifDateTimeDigitized] as? String) {
            m.exifDate = parseExifDate(raw)
        }
    }

    /// "yyyy:MM:dd HH:mm:ss" in local time.
    nonisolated static func parseExifDate(_ raw: String) -> Date? {
        let parts = raw.split(whereSeparator: { $0 == ":" || $0 == " " }).compactMap { Int($0) }
        guard parts.count >= 6, parts[0] > 1900 else { return nil }
        var c = DateComponents()
        c.year = parts[0]; c.month = parts[1]; c.day = parts[2]
        c.hour = parts[3]; c.minute = parts[4]; c.second = parts[5]
        return Calendar(identifier: .gregorian).date(from: c)
    }

    private nonisolated static func readAudioTags(_ url: URL, into m: inout ThunderMetadata) async {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.commonMetadata) else { return }
        func string(_ id: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first else { return nil }
            return try? await item.load(.stringValue)
        }
        m.artist = await string(.commonIdentifierArtist)
        m.album = await string(.commonIdentifierAlbumName)
        if let created = await string(.commonIdentifierCreationDate) {
            m.year = Int(created.prefix(4))
        }
    }

    private nonisolated static func readVideo(_ url: URL, into m: inout ThunderMetadata) async {
        let asset = AVURLAsset(url: url)
        if let d = try? await asset.load(.duration), d.isNumeric { m.duration = d.seconds }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let loaded = try? await track.load(.naturalSize, .preferredTransform) {
            let r = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
            m.pixelWidth = Int(abs(r.width).rounded())
            m.pixelHeight = Int(abs(r.height).rounded())
        }
    }
}
