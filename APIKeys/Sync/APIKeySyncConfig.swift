//
//  APIKeySyncConfig.swift
//  Grim · API Keys
//
//  Where keys.json lives and how to reach it. Stored in the Keychain (it can hold a dedicated
//  read-only R2 key pair), never in UserDefaults, so it stays out of Full App Backups.
//

import Foundation

nonisolated struct APIKeySyncConfig: Codable, Sendable, Equatable {
    enum CredentialSource: String, Codable, Sendable, CaseIterable, Identifiable {
        /// Reuse the R2 browser sign-in (R2AuthManager). Default.
        case r2SignIn
        /// A separate, ideally read-only, S3 key pair just for keys.json.
        case dedicated
        var id: String { rawValue }
        var title: String { self == .r2SignIn ? "R2 Sign-in" : "Read-only Key" }
    }

    var bucket: String = ""
    var objectKey: String = "config/keys.json"
    var source: CredentialSource = .r2SignIn
    var dedicated: R2Credentials? = nil
    /// kid → base64 raw Ed25519 public key. Non-empty = signature required.
    var trustedSigningKeys: [String: String] = [:]

    var isConfigured: Bool {
        !bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !objectKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var trustedKeyData: [String: Data] { trustedSigningKeys.compactMapValues { Data(base64Encoded: $0) } }

    var locationText: String { "\(bucket)/\(objectKey)" }
}

/// Keychain items behind sync: config, passphrase and a cached derived key.
nonisolated enum APIKeySyncSecrets {
    static let service = "com.grim.apikeys.sync"
    private static let configAccount = "config"
    private static let passphraseAccount = "passphrase"
    private static let derivedAccount = "derived"

    private struct Derived: Codable { var salt: String; var iterations: Int; var key: Data }

    static func loadConfig() -> APIKeySyncConfig? {
        APIKeychain.codable(APIKeySyncConfig.self, service: service, account: configAccount)
    }

    static func saveConfig(_ config: APIKeySyncConfig) throws {
        try APIKeychain.setCodable(config, service: service, account: configAccount)
    }

    static func loadPassphrase() -> String? {
        guard let data = try? APIKeychain.get(service: service, account: passphraseAccount) else { return nil }
        let s = String(decoding: data, as: UTF8.self)
        return s.isEmpty ? nil : s
    }

    static var hasPassphrase: Bool { loadPassphrase() != nil }

    static func savePassphrase(_ passphrase: String) throws {
        guard passphrase.count >= 8 else { throw APIKeyError.passphraseTooShort }
        try APIKeychain.set(Data(passphrase.utf8), service: service, account: passphraseAccount)
        try? APIKeychain.delete(service: service, account: derivedAccount)   // old cached key no longer matches
    }

    /// Derived AES key for (passphrase, salt, iterations). Cached so PBKDF2 runs once per salt.
    static func derivedKey(passphrase: String, salt: Data, iterations: Int) throws -> Data {
        let saltText = salt.base64EncodedString()
        if let cached = APIKeychain.codable(Derived.self, service: service, account: derivedAccount),
           cached.salt == saltText, cached.iterations == iterations {
            return cached.key
        }
        let key = try KeysCrypto.deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        try? APIKeychain.setCodable(Derived(salt: saltText, iterations: iterations, key: key),
                                    service: service, account: derivedAccount)
        return key
    }

    static func clearAll() {
        for account in [configAccount, passphraseAccount, derivedAccount] {
            try? APIKeychain.delete(service: service, account: account)
        }
    }
}
