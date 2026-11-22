//
//  APIKeyCache.swift
//  Grim · API Keys
//
//  Last good synced set, encrypted on disk (Application Support/APIKeys), plus one previous
//  set for rollback. The AES key is a random 256-bit Keychain item (this device only), so a
//  copied file is useless elsewhere. The folder is excluded from iCloud/Finder backups.
//

import Foundation
import CryptoKit

nonisolated struct APIKeyCacheMeta: Codable, Sendable, Equatable {
    var etag: String?
    var lastCheckedAt: Date?
    var lastAppliedAt: Date?
    var documentUpdatedAt: Date?
}

nonisolated enum APIKeyCache {
    private static let keyService = "com.grim.apikeys.cache"
    private static let keyAccount = "aes"

    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("APIKeys", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        return dir
    }

    private static var currentURL: URL { directory.appendingPathComponent("synced.bin") }
    private static var previousURL: URL { directory.appendingPathComponent("synced.prev.bin") }
    private static var metaURL: URL { directory.appendingPathComponent("meta.json") }

    private static func cacheKey(create: Bool) -> SymmetricKey? {
        if let data = try? APIKeychain.get(service: keyService, account: keyAccount), data.count == 32 {
            return SymmetricKey(data: data)
        }
        guard create else { return nil }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        guard (try? APIKeychain.set(data, service: keyService, account: keyAccount)) != nil else { return nil }
        return key
    }

    private static func read(_ url: URL) -> KeysDocument? {
        guard let blob = try? Data(contentsOf: url), let key = cacheKey(create: false),
              let box = try? AES.GCM.SealedBox(combined: blob),
              let plain = try? AES.GCM.open(box, using: key) else { return nil }
        return try? KeysCoding.decoder().decode(KeysDocument.self, from: plain)
    }

    private static func write(_ doc: KeysDocument, to url: URL) throws {
        guard let key = cacheKey(create: true) else { throw APIKeyError.keychain(-1) }
        let plain = try KeysCoding.encoder().encode(doc)
        guard let combined = try AES.GCM.seal(plain, using: key).combined else { throw APIKeyError.corrupt("seal") }
        try combined.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func loadDocument() -> KeysDocument? { read(currentURL) }
    static func loadPrevious() -> KeysDocument? { read(previousURL) }

    /// Atomic apply: the current set becomes `.prev`, then the new one is written.
    static func save(_ doc: KeysDocument, meta: APIKeyCacheMeta) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: currentURL.path) {
            try? fm.removeItem(at: previousURL)
            try? fm.copyItem(at: currentURL, to: previousURL)
        }
        try write(doc, to: currentURL)
        saveMeta(meta)
    }

    /// Swaps the previous set back in. Returns it (nil when there is none).
    static func rollback() throws -> KeysDocument? {
        guard let prev = loadPrevious() else { return nil }
        let current = loadDocument()
        try write(prev, to: currentURL)
        if let current { try? write(current, to: previousURL) }
        var meta = loadMeta()
        meta.etag = nil                    // next sync re-downloads and re-decides
        meta.documentUpdatedAt = prev.updatedAt
        saveMeta(meta)
        return prev
    }

    static func loadMeta() -> APIKeyCacheMeta {
        guard let data = try? Data(contentsOf: metaURL),
              let meta = try? KeysCoding.decoder().decode(APIKeyCacheMeta.self, from: data) else { return APIKeyCacheMeta() }
        return meta
    }

    static func saveMeta(_ meta: APIKeyCacheMeta) {
        guard let data = try? KeysCoding.encoder().encode(meta) else { return }
        try? data.write(to: metaURL, options: .atomic)
    }

    static func clear() {
        for url in [currentURL, previousURL, metaURL] { try? FileManager.default.removeItem(at: url) }
    }
}
