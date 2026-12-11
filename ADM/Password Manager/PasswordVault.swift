//
//  PasswordVault.swift
//  Grim
//
//  Keychain storage for the Password Manager, encrypted a second time with an app key.
//
//  Layout (all items: kSecClassGenericPassword, service "com.grim.passwordmanager",
//  kSecAttrAccessibleWhenUnlockedThisDeviceOnly, so never synced and never in backups):
//
//  • "vaultkey.v2" – a random 256-bit vault key. On devices with a Secure Enclave the key
//                    is stored wrapped: ECDH between a Secure Enclave P-256 key (which can't
//                    leave the chip) and a one-off ephemeral key, HKDF-SHA256, AES-256-GCM.
//                    A copy of the Keychain item is useless on any other device.
//  • "vault.v2"    – "GPV2" + AES-256-GCM(vault key, AAD "com.grim.passwordmanager/vault.v2",
//                    [UInt32 length][JSON entries][zero padding to 2 KiB]).
//                    The padding hides how many logins are stored.
//  • "vault.v1"    – the old plaintext JSON item. Migrated to v2 on first unlock and only
//                    deleted after the encrypted copy has been read back successfully.
//
//  A vault that can't be read is never overwritten: load reports an error and the store
//  refuses to save until it can read it again.
//

import Foundation
import Security
import CryptoKit

enum PasswordVaultError: LocalizedError {
    case keychain(OSStatus)
    case keyUnavailable
    case corrupt

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            if status == errSecInteractionNotAllowed {
                return "Your passwords can't be read while the device is locked."
            }
            let detail = (SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)"
            return "The Keychain couldn't be read (\(detail))."
        case .keyUnavailable:
            return "The vault key on this device couldn't be read."
        case .corrupt:
            return "The saved passwords couldn't be decrypted."
        }
    }
}

// MARK: - Keychain helpers

enum PMKeychain {
    static let service = "com.grim.passwordmanager"

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    /// `.success(nil)` means the item doesn't exist.
    static func read(_ account: String) -> Result<Data?, PasswordVaultError> {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { return .failure(.corrupt) }
            return .success(data)
        case errSecItemNotFound:
            return .success(nil)
        default:
            return .failure(.keychain(status))
        }
    }

    static func exists(_ account: String) -> Bool {
        if case .success(let data) = read(account), data != nil { return true }
        return false
    }

    @discardableResult
    static func write(_ data: Data, account: String) -> OSStatus {
        let status = SecItemUpdate(query(account) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil)
    }

    @discardableResult
    static func delete(_ account: String) -> OSStatus {
        SecItemDelete(query(account) as CFDictionary)
    }
}

// MARK: - Byte helpers

enum PMBytes {
    static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for i in bytes.indices { bytes[i] = UInt8.random(in: .min ... .max, using: &rng) }
        }
        return Data(bytes)
    }

    /// [UInt32 big-endian length][payload][zeros up to a multiple of `block`].
    static func frame(_ payload: Data, block: Int) -> Data {
        var length = UInt32(payload.count).bigEndian
        var out = withUnsafeBytes(of: &length) { Data($0) }
        out.append(payload)
        let remainder = out.count % block
        if remainder != 0 { out.append(Data(count: block - remainder)) }
        return out
    }

    static func unframe(_ framed: Data) -> Data? {
        let bytes = [UInt8](framed)
        guard bytes.count >= 4 else { return nil }
        let length = bytes[0..<4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard Int(length) <= bytes.count - 4 else { return nil }
        return Data(bytes[4..<(4 + Int(length))])
    }

    static func wipe(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = memset_s(base, raw.count, 0, raw.count)
        }
    }
}

// MARK: - Vault key

private enum VaultKey {
    static let account = "vaultkey.v2"
    private static let info = Data("com.grim.passwordmanager/vaultkey".utf8)

    private struct Blob: Codable {
        var version = 1
        var mode: String          // "secure-enclave" or "keychain"
        var seKey: Data?          // Secure Enclave key handle, only usable by this device's chip
        var ephemeral: Data?      // ephemeral P-256 public key (x9.63)
        var salt: Data?
        var wrapped: Data?        // AES-GCM combined (nonce + ciphertext + tag)
        var raw: Data?            // only without a Secure Enclave (Simulator)
    }

    static var protectionDescription: String {
        guard case .success(let data?) = PMKeychain.read(account),
              let blob = try? JSONDecoder().decode(Blob.self, from: data) else { return "Not created yet" }
        return blob.mode == "secure-enclave" ? "Secure Enclave" : "Keychain (no Secure Enclave)"
    }

    static func existing() -> Result<SymmetricKey?, PasswordVaultError> {
        switch PMKeychain.read(account) {
        case .failure(let error):
            return .failure(error)
        case .success(nil):
            return .success(nil)
        case .success(let data?):
            guard let blob = try? JSONDecoder().decode(Blob.self, from: data),
                  let key = unwrap(blob) else { return .failure(.keyUnavailable) }
            return .success(key)
        }
    }

    /// Never replaces a key that encrypted data depends on.
    static func existingOrCreate(vaultAccount: String) throws -> SymmetricKey {
        switch existing() {
        case .failure(let error):
            throw error
        case .success(let key?):
            return key
        case .success(nil):
            if PMKeychain.exists(vaultAccount) { throw PasswordVaultError.keyUnavailable }
            let key = SymmetricKey(size: .bits256)
            let blob = wrap(key)
            let data = try JSONEncoder().encode(blob)
            let status = PMKeychain.write(data, account: account)
            guard status == errSecSuccess else { throw PasswordVaultError.keychain(status) }
            return key
        }
    }

    private static func wrap(_ key: SymmetricKey) -> Blob {
        let raw = key.withUnsafeBytes { Data($0) }
        if SecureEnclave.isAvailable,
           let enclaveKey = try? SecureEnclave.P256.KeyAgreement.PrivateKey() {
            let ephemeral = P256.KeyAgreement.PrivateKey()
            let salt = PMBytes.random(32)
            if let shared = try? ephemeral.sharedSecretFromKeyAgreement(with: enclaveKey.publicKey) {
                let wrapKey = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                                             sharedInfo: info, outputByteCount: 32)
                if let sealed = try? AES.GCM.seal(raw, using: wrapKey).combined {
                    let blob = Blob(mode: "secure-enclave",
                                    seKey: enclaveKey.dataRepresentation,
                                    ephemeral: ephemeral.publicKey.x963Representation,
                                    salt: salt,
                                    wrapped: sealed,
                                    raw: nil)
                    // Only trust the wrapped form after it unwraps to the same key.
                    if let check = unwrap(blob), check.withUnsafeBytes({ Data($0) }) == raw { return blob }
                }
            }
        }
        return Blob(mode: "keychain", seKey: nil, ephemeral: nil, salt: nil, wrapped: nil, raw: raw)
    }

    private static func unwrap(_ blob: Blob) -> SymmetricKey? {
        if blob.mode == "keychain" {
            guard let raw = blob.raw, raw.count == 32 else { return nil }
            return SymmetricKey(data: raw)
        }
        guard let handle = blob.seKey, let eph = blob.ephemeral, let salt = blob.salt, let wrapped = blob.wrapped,
              let enclaveKey = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: handle),
              let ephemeralPublic = try? P256.KeyAgreement.PublicKey(x963Representation: eph),
              let shared = try? enclaveKey.sharedSecretFromKeyAgreement(with: ephemeralPublic) else { return nil }
        let wrapKey = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                                     sharedInfo: info, outputByteCount: 32)
        guard let box = try? AES.GCM.SealedBox(combined: wrapped),
              let raw = try? AES.GCM.open(box, using: wrapKey), raw.count == 32 else { return nil }
        return SymmetricKey(data: raw)
    }
}

// MARK: - Vault

enum PasswordVault {
    private static let legacyAccount = "vault.v1"
    private static let vaultAccount = "vault.v2"
    private static let magic = Data("GPV2".utf8)
    private static let associatedData = Data("com.grim.passwordmanager/vault.v2".utf8)
    private static let paddingBlock = 2048

    /// "Secure Enclave" or "Keychain", for Settings.
    static var protectionDescription: String { VaultKey.protectionDescription }

    /// Every saved login, or an empty list if there are none or the vault can't be read.
    /// Used by browser autofill. The store uses `loadResult()` so it can tell the two apart.
    static func load() -> [PasswordEntry] {
        (try? loadResult().get()) ?? []
    }

    static func loadResult() -> Result<[PasswordEntry], PasswordVaultError> {
        switch PMKeychain.read(vaultAccount) {
        case .failure(let error):
            return .failure(error)
        case .success(let blob?):
            return decrypt(blob)
        case .success(nil):
            return migrateLegacy()
        }
    }

    /// Encrypts and stores the whole list. Returns false if nothing was written.
    @discardableResult
    static func save(_ entries: [PasswordEntry]) -> Bool {
        do {
            let key = try VaultKey.existingOrCreate(vaultAccount: vaultAccount)
            let json = try JSONEncoder().encode(entries)
            let sealed = try AES.GCM.seal(PMBytes.frame(json, block: paddingBlock),
                                          using: key, authenticating: associatedData)
            guard let combined = sealed.combined else { return false }
            return PMKeychain.write(magic + combined, account: vaultAccount) == errSecSuccess
        } catch {
            return false
        }
    }

    private static func decrypt(_ blob: Data) -> Result<[PasswordEntry], PasswordVaultError> {
        guard blob.count > magic.count, blob.prefix(magic.count) == magic else { return .failure(.corrupt) }
        let key: SymmetricKey
        switch VaultKey.existing() {
        case .failure(let error): return .failure(error)
        case .success(nil):       return .failure(.keyUnavailable)
        case .success(let k?):    key = k
        }
        guard let box = try? AES.GCM.SealedBox(combined: Data(blob.dropFirst(magic.count))),
              let framed = try? AES.GCM.open(box, using: key, authenticating: associatedData),
              let json = PMBytes.unframe(framed),
              let entries = try? JSONDecoder().decode([PasswordEntry].self, from: json) else {
            return .failure(.corrupt)
        }
        return .success(entries)
    }

    private static func migrateLegacy() -> Result<[PasswordEntry], PasswordVaultError> {
        switch PMKeychain.read(legacyAccount) {
        case .failure(let error):
            return .failure(error)
        case .success(nil):
            return .success([])
        case .success(let data?):
            guard let entries = try? JSONDecoder().decode([PasswordEntry].self, from: data) else {
                return .failure(.corrupt)
            }
            // Remove the plaintext copy only once the encrypted one reads back in full.
            if save(entries),
               case .success(let check) = loadResult(),
               check.map(\.id) == entries.map(\.id) {
                PMKeychain.delete(legacyAccount)
            }
            return .success(entries)
        }
    }
}
