//
//  KeysEnvelope.swift
//  Grim · API Keys
//
//  Encrypted wrapper stored on R2 as keys.json (ROADMAP.md §D.2):
//    key  = HKDF-SHA256(PBKDF2-SHA256(passphrase, salt, iter), info: "grim.keys.v1", 32 bytes)
//    body = AES-256-GCM(document JSON), AAD binds the header
//    sig  = optional Ed25519 over AAD || nonce || ciphertext
//  The same format is used by Export, by tools/publish-keys and by in-app Publish.
//

import Foundation
import CryptoKit
import CommonCrypto

nonisolated struct KeysEnvelope: Codable, Sendable, Equatable {
    static let format = "grim.keys.envelope"
    static let version = 1

    struct KDF: Codable, Sendable, Equatable { var alg: String; var iter: Int; var salt: String }
    struct Enc: Codable, Sendable, Equatable { var alg: String; var nonce: String }
    struct Sig: Codable, Sendable, Equatable { var alg: String; var kid: String; var value: String }

    var format: String
    var v: Int
    var kdf: KDF
    var hkdfInfo: String
    var enc: Enc
    var ct: String
    var sig: Sig?
}

nonisolated enum KeysCrypto {
    static let defaultIterations = 600_000
    static let hkdfInfo = "grim.keys.v1"
    private static let tagLength = 16

    // MARK: Key derivation

    static func randomSalt() -> Data {
        SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    static func pbkdf2(_ passphrase: String, salt: Data, iterations: Int, length: Int = 32) throws -> Data {
        guard !salt.isEmpty, iterations > 0 else { throw APIKeyError.corrupt("bad key parameters") }
        var out = Data(count: length)
        let pwLen = passphrase.utf8.count
        let status: Int32 = out.withUnsafeMutableBytes { (outBuf: UnsafeMutableRawBufferPointer) -> Int32 in
            salt.withUnsafeBytes { (saltBuf: UnsafeRawBufferPointer) -> Int32 in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     passphrase, pwLen,
                                     saltBuf.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                     UInt32(iterations),
                                     outBuf.bindMemory(to: UInt8.self).baseAddress, length)
            }
        }
        guard status == Int32(kCCSuccess) else { throw APIKeyError.corrupt("key derivation failed") }
        return out
    }

    /// 32-byte AES key. Slow on purpose (PBKDF2): call off the main thread.
    static func deriveKey(passphrase: String, salt: Data, iterations: Int, info: String = hkdfInfo) throws -> Data {
        let ikm = try pbkdf2(passphrase, salt: salt, iterations: iterations)
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm),
                                         info: Data(info.utf8), outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    // MARK: Envelope

    static func aad(for e: KeysEnvelope) -> Data {
        let parts = [e.format, String(e.v), e.kdf.alg, String(e.kdf.iter), e.kdf.salt, e.hkdfInfo, e.sig?.kid ?? ""]
        return Data(parts.joined(separator: "|").utf8)
    }

    static func seal(_ plaintext: Data, keyData: Data, salt: Data, iterations: Int,
                     signer: Curve25519.Signing.PrivateKey? = nil, kid: String = "default") throws -> KeysEnvelope {
        let nonce = AES.GCM.Nonce()
        let nonceData = Data(nonce)
        var env = KeysEnvelope(
            format: KeysEnvelope.format, v: KeysEnvelope.version,
            kdf: .init(alg: "pbkdf2-sha256", iter: iterations, salt: salt.base64EncodedString()),
            hkdfInfo: hkdfInfo,
            enc: .init(alg: "aes-256-gcm", nonce: nonceData.base64EncodedString()),
            ct: "",
            sig: signer == nil ? nil : .init(alg: "ed25519", kid: kid, value: ""))
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: keyData), nonce: nonce, authenticating: aad(for: env))
        let ct = box.ciphertext + box.tag
        env.ct = ct.base64EncodedString()
        if let signer {
            let signature = try signer.signature(for: aad(for: env) + nonceData + ct)
            env.sig?.value = signature.base64EncodedString()
        }
        return env
    }

    /// Verifies (when `trusted` is non-empty) and decrypts. `trusted` maps kid → raw Ed25519 public key.
    static func open(_ env: KeysEnvelope, keyData: Data, trusted: [String: Data]) throws -> Data {
        guard env.format == KeysEnvelope.format else { throw APIKeyError.corrupt("not a keys envelope") }
        guard env.v <= KeysEnvelope.version else { throw APIKeyError.schemaTooNew(env.v) }
        guard env.enc.alg == "aes-256-gcm", env.kdf.alg == "pbkdf2-sha256" else {
            throw APIKeyError.corrupt("unsupported algorithm")
        }
        guard let nonceData = Data(base64Encoded: env.enc.nonce),
              let ct = Data(base64Encoded: env.ct), ct.count > tagLength else {
            throw APIKeyError.corrupt("bad encoding")
        }
        if !trusted.isEmpty {
            guard let sig = env.sig, sig.alg == "ed25519",
                  let pubData = trusted[sig.kid],
                  let sigData = Data(base64Encoded: sig.value),
                  let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: pubData),
                  pub.isValidSignature(sigData, for: aad(for: env) + nonceData + ct) else {
                throw APIKeyError.signatureInvalid
            }
        }
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonceData),
                                            ciphertext: ct.prefix(ct.count - tagLength),
                                            tag: ct.suffix(tagLength))
            return try AES.GCM.open(box, using: SymmetricKey(data: keyData), authenticating: aad(for: env))
        } catch {
            throw APIKeyError.decryptFailed
        }
    }

    // MARK: Documents

    static func decodeEnvelope(_ data: Data) throws -> KeysEnvelope {
        do { return try JSONDecoder().decode(KeysEnvelope.self, from: data) }
        catch { throw APIKeyError.corrupt("not JSON") }
    }

    static func sealDocument(_ doc: KeysDocument, keyData: Data, salt: Data, iterations: Int = defaultIterations,
                             signer: Curve25519.Signing.PrivateKey? = nil, kid: String = "default") throws -> Data {
        let plain = try KeysCoding.encoder().encode(doc)
        let env = try seal(plain, keyData: keyData, salt: salt, iterations: iterations, signer: signer, kid: kid)
        return try KeysCoding.encoder(pretty: true).encode(env)
    }

    /// `key` derives (or returns a cached) AES key for the envelope's salt + iteration count.
    static func openDocument(_ data: Data, trusted: [String: Data],
                             key: (_ salt: Data, _ iterations: Int) throws -> Data) throws -> KeysDocument {
        let env = try decodeEnvelope(data)
        guard let salt = Data(base64Encoded: env.kdf.salt) else { throw APIKeyError.corrupt("bad salt") }
        let plain = try open(env, keyData: try key(salt, env.kdf.iter), trusted: trusted)
        let decoder = KeysCoding.decoder()
        guard let header = try? decoder.decode(KeysDocumentHeader.self, from: plain) else {
            throw APIKeyError.corrupt("missing schemaVersion")
        }
        guard header.schemaVersion <= KeysDocument.supportedSchema else {
            throw APIKeyError.schemaTooNew(header.schemaVersion)
        }
        guard header.schemaVersion >= 1 else { throw APIKeyError.corrupt("schemaVersion \(header.schemaVersion)") }
        do { return try decoder.decode(KeysDocument.self, from: plain) }
        catch { throw APIKeyError.corrupt("bad document") }
    }
}
