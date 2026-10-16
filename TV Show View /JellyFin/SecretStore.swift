//
//  SecretStore.swift
//  RS Infinity
//
//  Created by rs on 12/10/2026.
//


//
//  SecretStore.swift
//  RS Infinity
//
//  Thin Keychain wrapper for API keys and tokens (OMDb, YouTube, TMDB,
//  Jellyfin). These used to live in plain UserDefaults, which is readable
//  from any device backup and unencrypted at rest.
//
//  Migration is automatic and one-way: the first read that finds nothing in
//  the Keychain but a legacy UserDefaults value copies it into the Keychain
//  and only then deletes the legacy copy. If the Keychain write fails, the
//  legacy value is left in place, so nothing is ever lost.
//

import Foundation
import Security

enum SecretStore {

    private static let service = "com.infinity.secrets"

    private static func baseQuery(_ account: String) -> [String: Any] {
        [kSecClass as String:       kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    // MARK: Raw data

    static func getData(_ account: String) -> Data? {
        var query = baseQuery(account)
        query[kSecReturnData as String]  = true
        query[kSecMatchLimit as String]  = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    static func setData(_ data: Data, for account: String) -> Bool {
        let query = baseQuery(account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            // AfterFirstUnlock: still readable by background refresh tasks.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }

        var add = query
        add[kSecValueData as String]      = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func remove(_ account: String) {
        SecItemDelete(baseQuery(account) as CFDictionary)
    }

    // MARK: Strings

    static func getString(_ account: String) -> String? {
        getData(account).flatMap { String(data: $0, encoding: .utf8) }
    }

    @discardableResult
    static func setString(_ value: String, for account: String) -> Bool {
        setData(Data(value.utf8), for: account)
    }

    // MARK: Migration helpers

    /// Keychain first; otherwise moves a legacy UserDefaults string in.
    static func migratingString(account: String, legacyDefaultsKey: String) -> String? {
        if let value = getString(account), !value.isEmpty { return value }
        guard let legacy = UserDefaults.standard.string(forKey: legacyDefaultsKey),
              !legacy.isEmpty else { return nil }
        if setString(legacy, for: account) {
            UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
        }
        return legacy
    }

    /// Keychain first; otherwise moves a legacy UserDefaults blob in.
    static func migratingData(account: String, legacyDefaultsKey: String) -> Data? {
        if let data = getData(account) { return data }
        guard let legacy = UserDefaults.standard.data(forKey: legacyDefaultsKey) else { return nil }
        if setData(legacy, for: account) {
            UserDefaults.standard.removeObject(forKey: legacyDefaultsKey)
        }
        return legacy
    }
}