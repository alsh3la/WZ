//
//  R2KeychainStore.swift
//  R2Engine
//
//  Thin Keychain wrapper (renamed from KeychainStore — a password manager in the
//  host app very likely has its own `KeychainStore`).
//

import Foundation
import Security

public final class R2KeychainStore: @unchecked Sendable {

    public static let shared = R2KeychainStore()

    public let service: String
    public let accessGroup: String?

    public init(service: String = "com.r2engine.credentials", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    /// Update-in-place, add only when missing. (The old delete-then-add lost the
    /// existing credentials if the add failed.)
    public func set(_ data: Data, for key: String) throws {
        let query = baseQuery(key)
        // Re-assert accessibility on update so items written by older builds move to this-device-only.
        let update: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        switch status {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var attrs = query
            attrs[kSecValueData as String] = data
            attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let add = SecItemAdd(attrs as CFDictionary, nil)
            guard add == errSecSuccess else { throw R2Error.keychainFailure(add) }
        default:
            throw R2Error.keychainFailure(status)
        }
    }

    public func data(for key: String) throws -> Data? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:      return result as? Data
        case errSecItemNotFound: return nil
        default:                 throw R2Error.keychainFailure(status)
        }
    }

    public func delete(for key: String) throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw R2Error.keychainFailure(status)
        }
    }

    public func setCodable<T: Encodable>(_ value: T, for key: String) throws {
        try set(try JSONEncoder().encode(value), for: key)
    }

    public func codable<T: Decodable>(_ type: T.Type, for key: String) throws -> T? {
        guard let data = try data(for: key) else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }
}
