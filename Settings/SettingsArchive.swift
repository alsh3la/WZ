//
//  SettingsArchive.swift
//  Zip export/import for settings (settings.json + profile + background images).
//

import UIKit

// MARK: - Minimal ZIP (stored, no compression — images are already compressed)

enum MiniZip {
    enum ZipError: LocalizedError {
        case invalidArchive
        case unsupportedCompression
        var errorDescription: String? {
            switch self {
            case .invalidArchive: return "This isn't a valid settings archive."
            case .unsupportedCompression: return "Unsupported zip compression. Use a zip exported from this app."
            }
        }
    }

    static func write(_ entries: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var central = Data()

        for entry in entries {
            let name = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let offset = UInt32(out.count)
            let size = UInt32(entry.data.count)

            out.appendLE(UInt32(0x04034b50)); out.appendLE(UInt16(20)); out.appendLE(UInt16(0))
            out.appendLE(UInt16(0)); out.appendLE(UInt16(0)); out.appendLE(UInt16(0x21))
            out.appendLE(crc); out.appendLE(size); out.appendLE(size)
            out.appendLE(UInt16(name.count)); out.appendLE(UInt16(0))
            out.append(name); out.append(entry.data)

            central.appendLE(UInt32(0x02014b50)); central.appendLE(UInt16(20)); central.appendLE(UInt16(20))
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0))
            central.appendLE(UInt16(0x21))
            central.appendLE(crc); central.appendLE(size); central.appendLE(size)
            central.appendLE(UInt16(name.count)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0))
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt32(0))
            central.appendLE(offset)
            central.append(name)
        }

        let cdOffset = UInt32(out.count)
        out.append(central)
        out.appendLE(UInt32(0x06054b50)); out.appendLE(UInt16(0)); out.appendLE(UInt16(0))
        out.appendLE(UInt16(entries.count)); out.appendLE(UInt16(entries.count))
        out.appendLE(UInt32(central.count)); out.appendLE(cdOffset); out.appendLE(UInt16(0))
        return out
    }

    static func read(_ raw: Data) throws -> [String: Data] {
        let data = Data(raw) // normalize indices to 0
        guard data.count >= 22 else { throw ZipError.invalidArchive }

        var eocd = -1
        var i = data.count - 22
        while i >= max(0, data.count - 22 - 65_535) {
            if data.readLE(UInt32.self, at: i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.invalidArchive }

        let count = Int(data.readLE(UInt16.self, at: eocd + 10))
        var p = Int(data.readLE(UInt32.self, at: eocd + 16))
        var result: [String: Data] = [:]

        for _ in 0..<count {
            guard p + 46 <= data.count, data.readLE(UInt32.self, at: p) == 0x02014b50 else { throw ZipError.invalidArchive }
            let method = data.readLE(UInt16.self, at: p + 10)
            let size = Int(data.readLE(UInt32.self, at: p + 24))
            let nameLen = Int(data.readLE(UInt16.self, at: p + 28))
            let extraLen = Int(data.readLE(UInt16.self, at: p + 30))
            let commentLen = Int(data.readLE(UInt16.self, at: p + 32))
            let localOffset = Int(data.readLE(UInt32.self, at: p + 42))
            guard p + 46 + nameLen <= data.count else { throw ZipError.invalidArchive }
            let name = String(decoding: data[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            guard method == 0 else { throw ZipError.unsupportedCompression }

            guard localOffset + 30 <= data.count, data.readLE(UInt32.self, at: localOffset) == 0x04034b50 else { throw ZipError.invalidArchive }
            let lNameLen = Int(data.readLE(UInt16.self, at: localOffset + 26))
            let lExtraLen = Int(data.readLE(UInt16.self, at: localOffset + 28))
            let start = localOffset + 30 + lNameLen + lExtraLen
            guard start + size <= data.count else { throw ZipError.invalidArchive }
            result[name] = Data(data[start..<(start + size)])

            p += 46 + nameLen + extraLen + commentLen
        }
        return result
    }

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in data { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    func readLE<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        var value: T = 0
        for i in 0..<MemoryLayout<T>.size {
            value |= T(self[startIndex + offset + i]) << (8 * i)
        }
        return value
    }
}

// MARK: - AppSettingsStore export / import

extension AppSettingsStore {
    private struct Manifest: Codable {
        var userName: String
        var showBackgroundOnGameHub: Bool
        var profileImageFile: String?
        var backgroundImageFile: String?
    }

    /// Builds `RS-Settings.zip` in the temp dir: settings.json + profile.png + background.jpg.
    @MainActor
    func exportSettingsArchive() async throws -> URL {
        var entries: [(name: String, data: Data)] = []
        var manifest = Manifest(userName: userName,
                                showBackgroundOnGameHub: showBackgroundOnGameHub,
                                profileImageFile: nil, backgroundImageFile: nil)

        if let data = profileImage?.pngData() {
            manifest.profileImageFile = "profile.png"
            entries.append(("profile.png", data))
        }
        if let data = backgroundImage?.jpegData(compressionQuality: 0.9) {
            manifest.backgroundImageFile = "background.jpg"
            entries.append(("background.jpg", data))
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        entries.insert(("settings.json", try encoder.encode(manifest)), at: 0)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RS-Settings.zip")
        try? FileManager.default.removeItem(at: url)
        try MiniZip.write(entries).write(to: url, options: .atomic)
        return url
    }

    /// Restores from a zip produced by `exportSettingsArchive()`.
    @MainActor
    func importSettingsArchive(from url: URL) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let files = try MiniZip.read(try Data(contentsOf: url))
        guard let json = files["settings.json"] else { throw MiniZip.ZipError.invalidArchive }
        let manifest = try JSONDecoder().decode(Manifest.self, from: json)

        setUserName(manifest.userName)
        setShowBackgroundOnGameHub(manifest.showBackgroundOnGameHub)

        if let file = manifest.profileImageFile, let data = files[file], let image = UIImage(data: data) {
            setProfileImage(image)
        }
        if let file = manifest.backgroundImageFile, let data = files[file], let image = UIImage(data: data) {
            setBackgroundImage(image)
        }
    }

    /// Copies the zip into `Documents/Settings Backups/` (visible to the in-app File Manager
    /// if it browses the app's Documents directory — change `folderName`/base dir if yours differs).
    @MainActor
    func saveBackupToFileManager(_ zipURL: URL, folderName: String = "Settings Backups") throws -> URL {
        let docs = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = docs.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let dest = folder.appendingPathComponent("RS-Settings-\(formatter.string(from: Date())).zip")
        try FileManager.default.copyItem(at: zipURL, to: dest)
        return dest
    }
}

// MARK: - Full app backup (streaming ZIP64)

enum FullBackupError: LocalizedError {
    case notAFullBackup, tooLarge, cannotWrite, unsafePath
    case corrupted(String)
    case newerFormat
    case notEnoughSpace(UInt64)

    var errorDescription: String? {
        switch self {
        case .notAFullBackup: return "This zip isn't a full app backup."
        case .tooLarge: return "The backup is too large to process."
        case .cannotWrite: return "Couldn't create the backup file."
        case .unsafePath: return "The backup contains an invalid file path."
        case .corrupted(let name):
            return "The backup is damaged (\"\(name)\" failed its integrity check). Nothing was restored."
        case .newerFormat:
            return "This backup was made by a newer version of the app. Update the app, then try again."
        case .notEnoughSpace(let needed):
            let size = ByteCountFormatter.string(fromByteCount: Int64(needed), countStyle: .file)
            return "Not enough free storage to build the backup (needs about \(size))."
        }
    }
}

extension MiniZip {
    /// Writes a stored zip straight to disk. `memory` entries come first, then files streamed in chunks.
    /// Uses ZIP64 structures only when needed (an entry or the archive passing 4 GB, or 65,535+ entries),
    /// so small backups stay plain zips. Names are flagged UTF-8; entries are marked as Unix 0644 files.
    static func writeArchive(memory: [(name: String, data: Data)],
                             files: [(name: String, url: URL)],
                             to dest: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        guard fm.createFile(atPath: dest.path, contents: nil) else { throw FullBackupError.cannotWrite }

        let out = try FileHandle(forWritingTo: dest)
        defer { try? out.close() }

        struct Central { let name: Data; var crc: UInt32; let size: UInt64; let offset: UInt64 }
        var central: [Central] = []
        let chunk = 1 << 20
        let max32 = UInt64(UInt32.max)

        /// Writes a local header and returns its offset (needed to patch the CRC later).
        @discardableResult
        func writeHeader(name: Data, crc: UInt32, size: UInt64) throws -> UInt64 {
            let offset = try out.offset()
            let big = size >= max32
            var h = Data()
            h.appendLE(UInt32(0x04034b50)); h.appendLE(UInt16(big ? 45 : 20)); h.appendLE(UInt16(0x0800))
            h.appendLE(UInt16(0)); h.appendLE(UInt16(0)); h.appendLE(UInt16(0x21))
            h.appendLE(crc)
            h.appendLE(big ? UInt32.max : UInt32(size)); h.appendLE(big ? UInt32.max : UInt32(size))
            h.appendLE(UInt16(name.count)); h.appendLE(UInt16(big ? 20 : 0))
            h.append(name)
            if big { h.appendLE(UInt16(1)); h.appendLE(UInt16(16)); h.appendLE(size); h.appendLE(size) }
            try out.write(contentsOf: h)
            central.append(Central(name: name, crc: crc, size: size, offset: offset))
            return offset
        }

        for e in memory {
            try writeHeader(name: Data(e.name.utf8), crc: crc32(e.data), size: UInt64(e.data.count))
            try out.write(contentsOf: e.data)
        }

        for f in files {
            // Pass 1: CRC + exact size.
            var c1: UInt32 = 0xFFFFFFFF
            var total: UInt64 = 0
            let r1 = try FileHandle(forReadingFrom: f.url)
            while true {
                let d: Data? = try autoreleasepool { try r1.read(upToCount: chunk) }
                guard let d, !d.isEmpty else { break }
                c1 = crc32Update(c1, d)
                total += UInt64(d.count)
            }
            try r1.close()

            // Pass 2: header + body. The header already promises `total` bytes, so a file that
            // shrinks while we copy it is zero-padded, and if the content changed the CRC in
            // both headers is patched, which keeps the archive internally consistent.
            let headerOffset = try writeHeader(name: Data(f.name.utf8), crc: c1 ^ 0xFFFFFFFF, size: total)
            var c2: UInt32 = 0xFFFFFFFF
            let r2 = try FileHandle(forReadingFrom: f.url)
            var remaining = total
            while remaining > 0 {
                let d: Data? = try autoreleasepool { try r2.read(upToCount: Int(min(UInt64(chunk), remaining))) }
                guard let d, !d.isEmpty else { break }
                try out.write(contentsOf: d)
                c2 = crc32Update(c2, d)
                remaining -= UInt64(d.count)
            }
            try r2.close()
            if remaining > 0 {
                let zeros = Data(count: chunk)
                while remaining > 0 {
                    let n = Int(min(UInt64(chunk), remaining))
                    let pad = zeros.prefix(n)
                    try out.write(contentsOf: pad)
                    c2 = crc32Update(c2, Data(pad))
                    remaining -= UInt64(n)
                }
            }
            if c2 != c1 {
                let finalCRC = c2 ^ 0xFFFFFFFF
                let end = try out.offset()
                var patch = Data(); patch.appendLE(finalCRC)
                try out.seek(toOffset: headerOffset + 14)   // CRC field of the local header
                try out.write(contentsOf: patch)
                try out.seek(toOffset: end)
                central[central.count - 1].crc = finalCRC
            }
        }

        // Central directory.
        var cd = Data()
        for e in central {
            let bigSize = e.size >= max32
            let bigOffset = e.offset >= max32
            var extra = Data()
            if bigSize { extra.appendLE(e.size); extra.appendLE(e.size) }
            if bigOffset { extra.appendLE(e.offset) }
            let need: UInt16 = (bigSize || bigOffset) ? 45 : 20

            cd.appendLE(UInt32(0x02014b50)); cd.appendLE(UInt16(0x0300) | need); cd.appendLE(need)   // made by: Unix
            cd.appendLE(UInt16(0x0800)); cd.appendLE(UInt16(0)); cd.appendLE(UInt16(0)); cd.appendLE(UInt16(0x21))
            cd.appendLE(e.crc)
            cd.appendLE(bigSize ? UInt32.max : UInt32(e.size)); cd.appendLE(bigSize ? UInt32.max : UInt32(e.size))
            cd.appendLE(UInt16(e.name.count)); cd.appendLE(UInt16(extra.isEmpty ? 0 : extra.count + 4)); cd.appendLE(UInt16(0))
            cd.appendLE(UInt16(0)); cd.appendLE(UInt16(0)); cd.appendLE(UInt32(0x81A4_0000))          // regular file, 0644
            cd.appendLE(bigOffset ? UInt32.max : UInt32(e.offset))
            cd.append(e.name)
            if !extra.isEmpty { cd.appendLE(UInt16(1)); cd.appendLE(UInt16(extra.count)); cd.append(extra) }
        }

        let cdOffset = try out.offset()
        let count = central.count
        let needZip64 = count >= 0xFFFF || cdOffset >= max32 || UInt64(cd.count) >= max32

        var end = Data()
        if needZip64 {
            // ZIP64 end-of-central-directory record + locator.
            end.appendLE(UInt32(0x06064b50)); end.appendLE(UInt64(44)); end.appendLE(UInt16(45)); end.appendLE(UInt16(45))
            end.appendLE(UInt32(0)); end.appendLE(UInt32(0)); end.appendLE(UInt64(count)); end.appendLE(UInt64(count))
            end.appendLE(UInt64(cd.count)); end.appendLE(cdOffset)
            end.appendLE(UInt32(0x07064b50)); end.appendLE(UInt32(0))
            end.appendLE(cdOffset + UInt64(cd.count)); end.appendLE(UInt32(1))
        }
        end.appendLE(UInt32(0x06054b50)); end.appendLE(UInt16(0)); end.appendLE(UInt16(0))
        end.appendLE(needZip64 ? UInt16.max : UInt16(count)); end.appendLE(needZip64 ? UInt16.max : UInt16(count))
        end.appendLE(needZip64 ? UInt32.max : UInt32(cd.count))
        end.appendLE(needZip64 ? UInt32.max : UInt32(cdOffset))
        end.appendLE(UInt16(0))
        try out.write(contentsOf: cd)
        try out.write(contentsOf: end)
    }

    /// Walks every entry without copying them (slices of the memory-mapped file).
    /// Understands ZIP64. With `verifyCRC`, each entry is checked against its stored CRC-32
    /// and `FullBackupError.corrupted` is thrown on the first mismatch.
    static func enumerate(_ data: Data, verifyCRC: Bool = false,
                          _ body: (String, Data) throws -> Void) throws {
        guard data.count >= 22 else { throw ZipError.invalidArchive }
        let max32 = UInt32.max
        var eocd = -1
        var i = data.count - 22
        while i >= max(0, data.count - 22 - 65_535) {
            if data.readLE(UInt32.self, at: i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.invalidArchive }

        var count = Int(data.readLE(UInt16.self, at: eocd + 10))
        var p = Int(data.readLE(UInt32.self, at: eocd + 16))

        // ZIP64: the real count / directory offset live in the ZIP64 end record.
        if count == 0xFFFF || data.readLE(UInt32.self, at: eocd + 12) == max32 || UInt32(truncatingIfNeeded: p) == max32 {
            guard eocd >= 20, data.readLE(UInt32.self, at: eocd - 20) == 0x07064b50,
                  let rec = Int(exactly: data.readLE(UInt64.self, at: eocd - 20 + 8)),
                  rec >= 0, rec + 56 <= data.count,
                  data.readLE(UInt32.self, at: rec) == 0x06064b50,
                  let n = Int(exactly: data.readLE(UInt64.self, at: rec + 32)),
                  let off = Int(exactly: data.readLE(UInt64.self, at: rec + 48))
            else { throw ZipError.invalidArchive }
            count = n
            p = off
        }

        for _ in 0..<count {
            guard p >= 0, p + 46 <= data.count, data.readLE(UInt32.self, at: p) == 0x02014b50 else { throw ZipError.invalidArchive }
            let method = data.readLE(UInt16.self, at: p + 10)
            let crc = data.readLE(UInt32.self, at: p + 16)
            let csize32 = data.readLE(UInt32.self, at: p + 20)
            let usize32 = data.readLE(UInt32.self, at: p + 24)
            let nameLen = Int(data.readLE(UInt16.self, at: p + 28))
            let extraLen = Int(data.readLE(UInt16.self, at: p + 30))
            let commentLen = Int(data.readLE(UInt16.self, at: p + 32))
            let offset32 = data.readLE(UInt32.self, at: p + 42)
            guard p + 46 + nameLen + extraLen <= data.count else { throw ZipError.invalidArchive }
            let nameStart = data.startIndex + p + 46
            let name = String(decoding: data[nameStart..<(nameStart + nameLen)], as: UTF8.self)
            guard method == 0 else { throw ZipError.unsupportedCompression }

            var size = UInt64(usize32)
            var localOffset = UInt64(offset32)
            if usize32 == max32 || csize32 == max32 || offset32 == max32 {
                // ZIP64 extra field: only the fields that were 0xFFFFFFFF are present, in this order:
                // uncompressed size, compressed size, local header offset.
                var q = p + 46 + nameLen
                let extraEnd = q + extraLen
                var cursor: Int?
                while q + 4 <= extraEnd {
                    let id = data.readLE(UInt16.self, at: q)
                    let len = Int(data.readLE(UInt16.self, at: q + 2))
                    if id == 1 { cursor = q + 4; break }
                    q += 4 + len
                }
                guard var f = cursor else { throw ZipError.invalidArchive }
                if usize32 == max32 {
                    guard f + 8 <= extraEnd else { throw ZipError.invalidArchive }
                    size = data.readLE(UInt64.self, at: f); f += 8
                }
                if csize32 == max32 { f += 8 }   // stored entries: compressed size == size
                if offset32 == max32 {
                    guard f + 8 <= extraEnd else { throw ZipError.invalidArchive }
                    localOffset = data.readLE(UInt64.self, at: f)
                }
            }

            guard let lo = Int(exactly: localOffset), lo >= 0, lo + 30 <= data.count,
                  data.readLE(UInt32.self, at: lo) == 0x04034b50,
                  let sz = Int(exactly: size), sz >= 0 else { throw ZipError.invalidArchive }
            let lNameLen = Int(data.readLE(UInt16.self, at: lo + 26))
            let lExtraLen = Int(data.readLE(UInt16.self, at: lo + 28))
            let start = lo + 30 + lNameLen + lExtraLen
            guard start + sz <= data.count else { throw ZipError.invalidArchive }

            let slice = data[(data.startIndex + start)..<(data.startIndex + start + sz)]
            // `slice` is a view onto the memory-mapped file, so this streams instead of copying.
            if verifyCRC, (crc32Update(0xFFFFFFFF, slice) ^ 0xFFFFFFFF) != crc {
                throw FullBackupError.corrupted(name)
            }
            try body(name, slice)
            p += 46 + nameLen + extraLen + commentLen
        }
    }

    static func crc32Update(_ crc: UInt32, _ data: Data) -> UInt32 {
        var c = crc
        let table = crcTable   // hoisted: avoids a lazy-static check per byte
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            for b in buf { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c
    }
}

/// Backs up / restores everything the app keeps on disk (Documents, Application Support and any other
/// app-created Library folders) plus UserDefaults. Keychain items (e.g. Google sign-in tokens),
/// WebKit cookies and API keys are not included (API keys restore via R2 sync).
enum FullBackup {
    /// 1 = original release (Documents + Application Support + defaults).
    /// 2 = adds Library folders, ZIP64, UTF-8 names, richer manifest, CRC-checked restore.
    static let formatVersion = 2

    private static let manifestName = "fullbackup.json"
    private static let defaultsName = "defaults.plist"

    private struct Root {
        let name: String
        let url: URL
        /// Top-level folders (relative to `url`) that are never backed up.
        let excluded: Set<String>
    }

    private static var roots: [Root] {
        let fm = FileManager.default
        // Folders this feature writes itself, so backups never contain other backups.
        let backups: Set<String> = ["Full Backups", "Settings Backups"]
        // System-managed or re-creatable Library content. Everything else in Library is app data.
        let libraryExcluded: Set<String> = [
            "Application Support",   // its own root below
            "Caches", "Preferences", "WebKit", "HTTPStorages", "Cookies",
            "Saved Application State", "SplashBoard", "Logs", "Snapshots"
        ]
        return [
            Root(name: "Documents", url: fm.urls(for: .documentDirectory, in: .userDomainMask)[0], excluded: backups),
            Root(name: "ApplicationSupport", url: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0], excluded: ["APIKeys"]),
            Root(name: "Library", url: fm.urls(for: .libraryDirectory, in: .userDomainMask)[0], excluded: libraryExcluded)
        ]
    }

    private static var machineIdentifier: String {
        var sys = utsname()
        _ = uname(&sys)
        return withUnsafeBytes(of: &sys.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    // MARK: Export

    static func export() async throws -> URL {
        try await Task.detached(priority: .userInitiated) { try buildArchive() }.value
    }

    private static func buildArchive() throws -> URL {
        let fm = FileManager.default

        // 1. Collect files. Anything unreadable is skipped and listed in the manifest
        //    instead of aborting the whole backup.
        var files: [(name: String, url: URL)] = []
        var skipped: [String] = []
        var totalBytes: UInt64 = 0
        var perRoot: [String: Int] = [:]

        for root in roots where fm.fileExists(atPath: root.url.path) {
            let rootURL = root.url.resolvingSymlinksInPath()
            let base = rootURL.path
            guard let walker = fm.enumerator(at: rootURL,
                                             includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                             options: []) else { continue }
            for case let fileURL as URL in walker {
                let full = fileURL.resolvingSymlinksInPath().path
                guard full.hasPrefix(base + "/") else { continue }
                let rel = String(full.dropFirst(base.count + 1))
                let top = rel.split(separator: "/").first.map(String.init) ?? rel
                if root.excluded.contains(top) {
                    walker.skipDescendants()
                    continue
                }
                guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }
                let entryName = "\(root.name)/\(rel)"
                guard fm.isReadableFile(atPath: fileURL.path) else { skipped.append(entryName); continue }
                files.append((entryName, fileURL))
                totalBytes += UInt64(values.fileSize ?? 0)
                perRoot[root.name, default: 0] += 1
            }
        }

        // 2. Make sure the archive can actually be written before starting a multi-GB copy.
        if let free = try? fm.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage,
           Int64(clamping: totalBytes) > free - 50_000_000 {
            throw FullBackupError.notEnoughSpace(totalBytes)
        }

        // 3. UserDefaults + manifest.
        var memory: [(name: String, data: Data)] = []
        var defaultsKeys = 0
        if let id = Bundle.main.bundleIdentifier,
           let raw = UserDefaults.standard.persistentDomain(forName: id) {
            // API keys never go into a backup; they restore via R2 sync (APIKeyBackupFilter.swift).
            let domain = raw.filter { !APIKeyBackupFilter.isExcluded($0.key) }
            defaultsKeys = domain.count
            memory.append((defaultsName,
                           try PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0)))
        }

        let info = Bundle.main.infoDictionary
        let manifest: [String: Any] = [
            "type": "full-app-backup",
            "version": formatVersion,
            "created": ISO8601DateFormatter().string(from: Date()),
            "bundleID": Bundle.main.bundleIdentifier ?? "",
            "appVersion": info?["CFBundleShortVersionString"] as? String ?? "",
            "appBuild": info?["CFBundleVersion"] as? String ?? "",
            "device": machineIdentifier,
            "systemVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "fileCount": files.count,
            "totalBytes": totalBytes,
            "filesPerFolder": perRoot,
            "defaultsKeys": defaultsKeys,
            "skippedUnreadable": skipped
        ]
        memory.insert((manifestName,
                       try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])), at: 0)

        // 4. Write.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let dest = fm.temporaryDirectory.appendingPathComponent("Grim-Full-Backup-\(formatter.string(from: Date())).zip")
        try MiniZip.writeArchive(memory: memory, files: files, to: dest)
        return dest
    }

    // MARK: Restore

    /// Merges a full-backup zip into the app's folders and UserDefaults
    /// (matching files are overwritten, other files are left alone).
    /// The whole archive is integrity-checked first, so a damaged backup restores nothing.
    static func restore(from url: URL) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try await Task.detached(priority: .userInitiated) { try apply(url) }.value
    }

    private static func apply(_ url: URL) throws {
        let fm = FileManager.default
        let data = try Data(contentsOf: url, options: .alwaysMapped)

        // Pass 1: structure, manifest and every file's CRC. Nothing is written yet.
        var manifestData: Data?
        try MiniZip.enumerate(data, verifyCRC: true) { name, bytes in
            if name == manifestName { manifestData = Data(bytes) }
        }
        guard let manifestData else { throw FullBackupError.notAFullBackup }
        if let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any] {
            if let type = manifest["type"] as? String, type != "full-app-backup" { throw FullBackupError.notAFullBackup }
            if let version = manifest["version"] as? Int, version > formatVersion { throw FullBackupError.newerFormat }
        }

        // Pass 2: apply.
        let rootMap = Dictionary(uniqueKeysWithValues: roots.map { ($0.name, $0.url) })
        var defaults: Data?

        try MiniZip.enumerate(data) { name, bytes in
            if name == manifestName { return }
            if name == defaultsName { defaults = Data(bytes); return }

            let parts = name.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2, let rootURL = rootMap[parts[0]] else { return }
            let rest = parts.dropFirst()
            guard !rest.contains("..") && !rest.contains(".") else { throw FullBackupError.unsafePath }

            var target = rootURL
            for part in rest { target.appendPathComponent(part) }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: target, options: .atomic)
        }

        if let defaults,
           let dict = try PropertyListSerialization.propertyList(from: defaults, format: nil) as? [String: Any] {
            for (key, value) in dict where !key.hasPrefix("Apple") && !key.hasPrefix("NS")
                && !APIKeyBackupFilter.isExcluded(key) {   // old zips can't re-inject plaintext keys
                UserDefaults.standard.set(value, forKey: key)
            }
        }
    }
}
