//
//  APIKeychain.swift
//  Grim · API Keys
//
//  Generic-password Keychain helper for the engine. Every item is
//  kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly and never iCloud-synced.
//  Update in place, add only when missing (a failed add never loses the old value).
//

import Foundation
import Security

nonisolated enum APIKeychain {

    private static func base(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    static func set(_ data: Data, service: String, account: String) throws {
        let query = base(service, account)
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(attrs) { _, new in new }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw APIKeyError.keychain(status) }
    }

    static func get(service: String, account: String) throws -> Data? {
        var query = base(service, account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        switch status {
        case errSecSuccess:      return out as? Data
        case errSecItemNotFound: return nil
        default:                 throw APIKeyError.keychain(status)
        }
    }

    static func delete(service: String, account: String) throws {
        let status = SecItemDelete(base(service, account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw APIKeyError.keychain(status) }
    }

    static func setCodable<T: Encodable>(_ value: T, service: String, account: String) throws {
        try set(try JSONEncoder().encode(value), service: service, account: account)
    }

    static func codable<T: Decodable>(_ type: T.Type, service: String, account: String) -> T? {
        guard let data = try? get(service: service, account: account) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
