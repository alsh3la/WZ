import Foundation
import Security

protocol TraktTokenStoring: Sendable {
    func load() throws -> TraktTokens?
    func save(_ tokens: TraktTokens) throws
    func clear() throws
}

enum TraktKeychainError: Error, LocalizedError, Sendable {
    case unhandled(OSStatus)
    case corruptData

    var errorDescription: String? {
        switch self {
        case .unhandled(let status): return "Keychain error (\(status))."
        case .corruptData: return "Stored Trakt credentials are unreadable."
        }
    }
}

/// Stores the Trakt token pair as one Keychain item. Never logs values.
struct TraktKeychainManager: TraktTokenStoring {
    private let service: String
    private let account = "oauth-tokens"

    init(service: String = (Bundle.main.bundleIdentifier ?? "grim") + ".trakt") {
        self.service = service
    }

    func load() throws -> TraktTokens? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data,
                  let tokens = try? JSONDecoder().decode(TraktTokens.self, from: data) else {
                throw TraktKeychainError.corruptData
            }
            return tokens
        case errSecItemNotFound:
            return nil
        default:
            throw TraktKeychainError.unhandled(status)
        }
    }

    func save(_ tokens: TraktTokens) throws {
        let data = try JSONEncoder().encode(tokens)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            // Readable after first unlock so background sync/scrobble works; never leaves this device.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(baseQuery() as CFDictionary, attributes as CFDictionary)
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var addQuery = baseQuery()
            addQuery.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw TraktKeychainError.unhandled(addStatus) }
        default:
            throw TraktKeychainError.unhandled(updateStatus)
        }
    }

    func clear() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw TraktKeychainError.unhandled(status)
        }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
