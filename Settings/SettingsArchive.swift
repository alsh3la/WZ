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

// MARK: - Full app backup (streaming zip)

enum FullBackupError: LocalizedError {
    case notAFullBackup, tooLarge, cannotWrite, unsafePath
    var errorDescription: String? {
        switch self {
        case .notAFullBackup: return "This zip isn't a full app backup."
        case .tooLarge: return "The backup is too large for this zip format (4 GB / 65,535 files)."
        case .cannotWrite: return "Couldn't create the backup file."
        case .unsafePath: return "The backup contains an invalid file path."
        }
    }
}

extension MiniZip {
    /// Writes a stored zip straight to disk. `memory` entries come first, then files streamed in chunks.
    static func writeArchive(memory: [(name: String, data: Data)],
                             files: [(name: String, url: URL)],
                             to dest: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        guard fm.createFile(atPath: dest.path, contents: nil) else { throw FullBackupError.cannotWrite }
        guard memory.count + files.count <= 65_535 else { throw FullBackupError.tooLarge }

        let out = try FileHandle(forWritingTo: dest)
        defer { try? out.close() }

        struct Central { let name: Data; let crc: UInt32; let size: UInt32; let offset: UInt32 }
        var central: [Central] = []
        let chunk = 1 << 20
        let limit = UInt64(UInt32.max)

        func writeHeader(name: Data, crc: UInt32, size: UInt32) throws {
            let offset = try out.offset()
            guard offset < limit else { throw FullBackupError.tooLarge }
            var h = Data()
            h.appendLE(UInt32(0x04034b50)); h.appendLE(UInt16(20)); h.appendLE(UInt16(0))
            h.appendLE(UInt16(0)); h.appendLE(UInt16(0)); h.appendLE(UInt16(0x21))
            h.appendLE(crc); h.appendLE(size); h.appendLE(size)
            h.appendLE(UInt16(name.count)); h.appendLE(UInt16(0))
            h.append(name)
            try out.write(contentsOf: h)
            central.append(Central(name: name, crc: crc, size: size, offset: UInt32(offset)))
        }

        for e in memory {
            guard UInt64(e.data.count) < limit else { throw FullBackupError.tooLarge }
            try writeHeader(name: Data(e.name.utf8), crc: crc32(e.data), size: UInt32(e.data.count))
            try out.write(contentsOf: e.data)
        }

        for f in files {
            // Pass 1: CRC + exact size.
            var c: UInt32 = 0xFFFFFFFF
            var total: UInt64 = 0
            let r1 = try FileHandle(forReadingFrom: f.url)
            while true {
                let d: Data? = try autoreleasepool { try r1.read(upToCount: chunk) }
                guard let d, !d.isEmpty else { break }
                c = crc32Update(c, d)
                total += UInt64(d.count)
            }
            try r1.close()
            guard total < limit else { throw FullBackupError.tooLarge }

            // Pass 2: header + body.
            try writeHeader(name: Data(f.name.utf8), crc: c ^ 0xFFFFFFFF, size: UInt32(total))
            let r2 = try FileHandle(forReadingFrom: f.url)
            var remaining = total
            while remaining > 0 {
                let d: Data? = try autoreleasepool { try r2.read(upToCount: Int(min(UInt64(chunk), remaining))) }
                guard let d, !d.isEmpty else { break }
                try out.write(contentsOf: d)
                remaining -= UInt64(d.count)
            }
            try r2.close()
        }

        var cd = Data()
        for e in central {
            cd.appendLE(UInt32(0x02014b50)); cd.appendLE(UInt16(20)); cd.appendLE(UInt16(20))
            cd.appendLE(UInt16(0)); cd.appendLE(UInt16(0)); cd.appendLE(UInt16(0))
            cd.appendLE(UInt16(0x21))
            cd.appendLE(e.crc); cd.appendLE(e.size); cd.appendLE(e.size)
            cd.appendLE(UInt16(e.name.count)); cd.appendLE(UInt16(0)); cd.appendLE(UInt16(0))
            cd.appendLE(UInt16(0)); cd.appendLE(UInt16(0)); cd.appendLE(UInt32(0))
            cd.appendLE(e.offset)
            cd.append(e.name)
        }
        let cdOffset = try out.offset()
        guard cdOffset < limit else { throw FullBackupError.tooLarge }
        var end = Data()
        end.appendLE(UInt32(0x06054b50)); end.appendLE(UInt16(0)); end.appendLE(UInt16(0))
        end.appendLE(UInt16(central.count)); end.appendLE(UInt16(central.count))
        end.appendLE(UInt32(cd.count)); end.appendLE(UInt32(cdOffset)); end.appendLE(UInt16(0))
        try out.write(contentsOf: cd)
        try out.write(contentsOf: end)
    }

    /// Walks every entry without copying them (slices of the memory-mapped file).
    static func enumerate(_ data: Data, _ body: (String, Data) throws -> Void) throws {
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
            try body(name, data[(data.startIndex + start)..<(data.startIndex + start + size)])
            p += 46 + nameLen + extraLen + commentLen
        }
    }

    static func crc32Update(_ crc: UInt32, _ data: Data) -> UInt32 {
        var c = crc
        for b in data { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c
    }
}

/// Backs up / restores everything the app keeps on disk: Documents, Application Support
/// and UserDefaults. Keychain items (e.g. Google sign-in tokens) are not included.
enum FullBackup {
    private static let manifestName = "fullbackup.json"
    private static let defaultsName = "defaults.plist"
    /// Top-level folders skipped so backups don't contain other backups.
    private static let excluded: Set<String> = ["Full Backups", "Settings Backups", "Inbox"]

    private static var roots: [(name: String, url: URL)] {
        let fm = FileManager.default
        return [
            ("Documents", fm.urls(for: .documentDirectory, in: .userDomainMask)[0]),
            ("ApplicationSupport", fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
        ]
    }

    // MARK: Export

    static func export() async throws -> URL {
        try await Task.detached(priority: .userInitiated) { try buildArchive() }.value
    }

    private static func buildArchive() throws -> URL {
        let fm = FileManager.default

        let manifest: [String: Any] = [
            "type": "full-app-backup",
            "version": 1,
            "created": ISO8601DateFormatter().string(from: Date())
        ]
        var memory: [(name: String, data: Data)] = [
            (manifestName, try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]))
        ]
        if let id = Bundle.main.bundleIdentifier,
           let domain = UserDefaults.standard.persistentDomain(forName: id) {
            memory.append((defaultsName,
                           try PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0)))
        }

        var files: [(name: String, url: URL)] = []
        for root in roots where fm.fileExists(atPath: root.url.path) {
            let base = root.url.resolvingSymlinksInPath().path
            guard let walker = fm.enumerator(at: root.url.resolvingSymlinksInPath(),
                                             includingPropertiesForKeys: [.isRegularFileKey],
                                             options: []) else { continue }
            for case let fileURL as URL in walker {
                let full = fileURL.resolvingSymlinksInPath().path
                guard full.hasPrefix(base + "/") else { continue }
                let rel = String(full.dropFirst(base.count + 1))
                let top = rel.split(separator: "/").first.map(String.init) ?? rel
                if excluded.contains(top) {
                    walker.skipDescendants()
                    continue
                }
                guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                files.append(("\(root.name)/\(rel)", fileURL))
            }
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let dest = fm.temporaryDirectory.appendingPathComponent("Grim-Full-Backup-\(formatter.string(from: Date())).zip")
        try MiniZip.writeArchive(memory: memory, files: files, to: dest)
        return dest
    }

    // MARK: Restore

    /// Merges a full-backup zip into the app's folders and UserDefaults
    /// (matching files are overwritten, other files are left alone).
    static func restore(from url: URL) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try await Task.detached(priority: .userInitiated) { try apply(url) }.value
    }

    private static func apply(_ url: URL) throws {
        let fm = FileManager.default
        let data = try Data(contentsOf: url, options: .alwaysMapped)

        var isFull = false
        try MiniZip.enumerate(data) { name, _ in if name == manifestName { isFull = true } }
        guard isFull else { throw FullBackupError.notAFullBackup }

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
            for (key, value) in dict where !key.hasPrefix("Apple") && !key.hasPrefix("NS") {
                UserDefaults.standard.set(value, forKey: key)
            }
        }
    }
}
