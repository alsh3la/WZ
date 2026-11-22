//
//  APIKeyStore.swift
//  Grim · API Keys
//
//  Local overrides only (one Keychain item per provider). Synced keys live in APIKeyCache.
//

import Foundation
import Security
import os

nonisolated struct APIKeyOverride: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var value: String
    var updatedAt: Date
    /// true when copied from the old plaintext UserDefaults storage. A synced key with the same
    /// value replaces it automatically, so migrated keys show as "Synced" once keys.json has them.
    var migrated: Bool?

    var description: String { "APIKeyOverride(<redacted>, updatedAt: \(updatedAt))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

nonisolated enum APIKeyStore {
    static let service = "com.grim.apikeys.overrides"

    static func load(_ id: APIProviderID) -> APIKeyOverride? {
        APIKeychain.codable(APIKeyOverride.self, service: service, account: id.rawValue)
    }

    static func save(_ value: APIKeyOverride, for id: APIProviderID) throws {
        try APIKeychain.setCodable(value, service: service, account: id.rawValue)
    }

    static func delete(_ id: APIProviderID) throws {
        try APIKeychain.delete(service: service, account: id.rawValue)
    }

    static func loadAll() -> [APIProviderID: APIKeyOverride] {
        var out: [APIProviderID: APIKeyOverride] = [:]
        for p in APIProviderRegistry.keyed { if let o = load(p.id) { out[p.id] = o } }
        return out
    }
}

/// The old key storage each file used before the engine: plaintext UserDefaults
/// (ReverseImageSearch, OMDB, TMDB) and per-file Keychain items (Gemini, Free.ai).
/// Read during migration and as the last fallback; purged by API Manager › Remove Old Key Copies.
nonisolated enum LegacyKeyReader {
    /// v1 = the three Reverse Image Search keys (first build). Ids migrated since are in `migratedIDsKey`.
    static let migrationFlag = "apikeys.migratedLegacy.v1"
    static let migratedIDsKey = "apikeys.migratedLegacy.ids"
    private static let v1IDs: Set<String> = ["imgbb", "openWebNinja", "serpApi"]

    /// Keychain reads are cached (the resolver asks on every lookup). Cleared by purge.
    private static let keychainCache = OSAllocatedUnfairLock(initialState: [LegacyKeychainItem: String?]())

    static func value(for provider: APIProvider) -> String? {
        if let key = provider.legacyDefaultsKey,
           let raw = UserDefaults.standard.string(forKey: key),
           let v = clean(raw) { return v }
        if let item = provider.legacyKeychain { return keychainValue(item) }
        return nil
    }

    private static func keychainValue(_ item: LegacyKeychainItem) -> String? {
        if let hit = keychainCache.withLock({ $0[item] }) { return hit }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: item.service,
                                    kSecAttrAccount as String: item.account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        let value = (status == errSecSuccess ? (out as? Data) : nil)
            .flatMap { String(data: $0, encoding: .utf8) }.flatMap(clean)
        // errSecInteractionNotAllowed (locked before first unlock) is not cached, so it is retried.
        if status == errSecSuccess || status == errSecItemNotFound {
            keychainCache.withLock { $0[item] = .some(value) }
        }
        return value
    }

    private static func clean(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static var hasAny: Bool { APIProviderRegistry.keyed.contains { value(for: $0) != nil } }

    /// UserDefaults names only (APIKeyBackupFilter keeps them out of Full Backup).
    static var allKeyNames: [String] { APIProviderRegistry.all.compactMap(\.legacyDefaultsKey) }

    // MARK: Migration bookkeeping

    static func migratedIDs() -> Set<String> {
        let d = UserDefaults.standard
        var ids = Set(d.stringArray(forKey: migratedIDsKey) ?? [])
        if d.bool(forKey: migrationFlag) { ids.formUnion(v1IDs) }
        return ids
    }

    static func markMigrated(_ ids: Set<String>) {
        UserDefaults.standard.set(Array(ids).sorted(), forKey: migratedIDsKey)
        UserDefaults.standard.set(true, forKey: migrationFlag)
    }

    static func purge() {
        for name in allKeyNames { UserDefaults.standard.removeObject(forKey: name) }
        for item in APIProviderRegistry.all.compactMap(\.legacyKeychain) {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: item.service,
                           kSecAttrAccount as String: item.account] as CFDictionary)
        }
        keychainCache.withLock { $0.removeAll() }
    }
}
