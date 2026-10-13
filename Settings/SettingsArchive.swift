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
