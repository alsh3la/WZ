//
//  APIKeyManager.swift
//  Security — one place that answers "which credential does provider X use?".
//
//  • Gemini keeps using the existing API Manager path (GeminiKeychain → APIKeySnapshot), unchanged.
//  • OpenAI / Claude keys are stored in the Keychain, this device only, never in source or UserDefaults.
//  • Any provider can instead point at a backend proxy (e.g. a free Cloudflare Worker) that adds the
//    key server-side. With a proxy set, no key is sent from the device at all.
//
//  If API Manager gains .openAI / .anthropic providers later, route them here and nothing else changes.
//

import Foundation
import Security

enum APIKeyManager {

    enum Provider: String, CaseIterable, Sendable {
        case gemini, openAI, anthropic
    }

    private static let service = "grim.ai.providerKeys"

    // MARK: Keys

    static func key(for provider: Provider) -> String? {
        switch provider {
        case .gemini:
            return GeminiKeychain.load()
        case .openAI, .anthropic:
            return readKeychain(account: provider.rawValue)
        }
    }

    static func hasKey(for provider: Provider) -> Bool {
        guard let k = key(for: provider) else { return false }
        return !k.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @discardableResult
    static func setKey(_ value: String, for provider: Provider) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        switch provider {
        case .gemini:               return GeminiKeychain.save(trimmed)
        case .openAI, .anthropic:   return writeKeychain(account: provider.rawValue, value: trimmed)
        }
    }

    static func removeKey(for provider: Provider) {
        switch provider {
        case .gemini:               GeminiKeychain.delete()
        case .openAI, .anthropic:   deleteKeychain(account: provider.rawValue)
        }
    }

    // MARK: Backend proxy

    /// Optional HTTPS base URL of a proxy that injects the key server-side.
    static func proxyBaseURL(for provider: Provider) -> URL? {
        guard let raw = UserDefaults.standard.string(forKey: "ai.proxy.\(provider.rawValue)"),
              let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return url
    }

    static func setProxyBaseURL(_ url: URL?, for provider: Provider) {
        let key = "ai.proxy.\(provider.rawValue)"
        if let url, url.scheme?.lowercased() == "https" {
            UserDefaults.standard.set(url.absoluteString, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    // MARK: Keychain

    private static func baseQuery(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func readKeychain(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func writeKeychain(account: String, value: String) -> Bool {
        let data = Data(value.utf8)
        let query = baseQuery(account: account)
        let update: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query
        add.merge(update) { $1 }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    private static func deleteKeychain(account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }
}
