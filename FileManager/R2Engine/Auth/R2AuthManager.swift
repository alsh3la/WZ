//
//  R2AuthManager.swift
//  R2Engine
//
//  Authentication facade (renamed from AuthManager to avoid clashing with the host
//  app's own auth types, e.g. Google Drive sign-in).
//
//  Two ways in:
//    1. API token  — paste ONE Cloudflare API token; S3 keys are derived from it.
//    2. Access keys — R2 Access Key ID + Secret (+ optional token for bucket management).
//  (OAuth sign-in was removed: Cloudflare's third-party scopes can't mint R2 S3 credentials.)
//
//  Nothing is persisted unless the credential set is complete, so a failed sign-in can
//  never leave the app "signed in" with empty keys.
//

import Foundation
import Combine

public enum R2AuthMethod: String, Codable, Sendable {
    case apiToken      // token-derived keys (also what older builds stored for manual keys)
    case accessKeys
    case oauth
}

public struct R2AuthRecord: Codable, Equatable, Sendable {
    public let method: R2AuthMethod
    public let credentials: R2Credentials
    public let oauth: R2OAuthTokens?

    public init(method: R2AuthMethod, credentials: R2Credentials, oauth: R2OAuthTokens? = nil) {
        self.method = method
        self.credentials = credentials
        self.oauth = oauth
    }
}

public final class R2AuthManager: ObservableObject, @unchecked Sendable {

    public static let shared = R2AuthManager()

    @Published public private(set) var authRecord: R2AuthRecord?
    @Published public private(set) var isAuthenticating: Bool = false
    @Published public var lastError: R2Error?

    private let recordKey = "r2.authRecord"
    private let keychain: R2KeychainStore
    private let lock = NSLock()
    private var current: R2AuthRecord?     // lock-protected mirror readable from any thread

    public init(keychain: R2KeychainStore = .shared) {
        self.keychain = keychain
        if let rec = try? keychain.codable(R2AuthRecord.self, for: recordKey) {
            if rec.credentials.isComplete {
                current = rec
                authRecord = rec
            } else {
                // Left behind by the old "persist empty credentials after failed OAuth" bug.
                try? keychain.delete(for: recordKey)
            }
        }
    }

    // MARK: - Sign in

    /// Paste a Cloudflare API token (R2 read/write). The S3 Access Key ID is the token's id and
    /// the Secret is the SHA-256 of the token value — no separate R2 key pair needed.
    public func signIn(apiToken: String, accountId: String? = nil, jurisdiction: String? = nil) async throws {
        let token = apiToken.r2Trimmed
        guard !token.isEmpty else { throw R2Error.missingApiToken }
        try await run {
            let account: String
            if let a = accountId?.r2Trimmed, !a.isEmpty { account = a }
            else { account = try await CloudflareAPI.soleAccountId(token: token) }
            let keyId = try await CloudflareAPI.verifyToken(token, accountId: account)
            let creds = R2Credentials(accountId: account,
                                      accessKeyId: keyId,
                                      secretAccessKey: AWSV4Signer.sha256Hex(token),
                                      apiToken: token,
                                      jurisdiction: Self.clean(jurisdiction))
            try await self.persist(R2AuthRecord(method: .apiToken, credentials: creds))
        }
    }

    /// Manual R2 S3 credentials. `apiToken` is optional (only for create/delete bucket).
    public func signInWithAccessKeys(accountId: String,
                                     accessKeyId: String,
                                     secretAccessKey: String,
                                     apiToken: String? = nil,
                                     jurisdiction: String? = nil) async throws {
        let creds = R2Credentials(accountId: accountId.r2Trimmed,
                                  accessKeyId: accessKeyId.r2Trimmed,
                                  secretAccessKey: secretAccessKey.r2Trimmed,
                                  apiToken: apiToken?.r2Trimmed.nilIfEmpty,
                                  jurisdiction: Self.clean(jurisdiction))
        guard creds.isComplete else { throw R2Error.missingCredentials }
        try await run { try await self.persist(R2AuthRecord(method: .accessKeys, credentials: creds)) }
    }

    public func signOut() {
        try? keychain.delete(for: recordKey)
        setCurrent(nil)
        DispatchQueue.main.async { [weak self] in
            self?.authRecord = nil
            self?.lastError = nil
        }
    }

    // MARK: - Access

    public func requireCredentials() throws -> R2Credentials {
        guard let rec = snapshot() else { throw R2Error.missingCredentials }
        return rec.credentials
    }

    public func requireAuthRecord() throws -> R2AuthRecord {
        guard let rec = snapshot() else { throw R2Error.missingCredentials }
        return rec
    }

    // MARK: - Internals

    private func run(_ work: () async throws -> Void) async throws {
        await MainActor.run { self.isAuthenticating = true; self.lastError = nil }
        do {
            try await work()
            await MainActor.run { self.isAuthenticating = false }
        } catch {
            let mapped = R2Error.from(error)
            await MainActor.run {
                self.isAuthenticating = false
                if mapped != .cancelled { self.lastError = mapped }
            }
            throw mapped
        }
    }

    private func persist(_ record: R2AuthRecord) async throws {
        guard record.credentials.isComplete else { throw R2Error.missingCredentials }
        try keychain.setCodable(record, for: recordKey)
        setCurrent(record)
        await MainActor.run {
            self.authRecord = record
            self.lastError = nil
        }
    }

    private func snapshot() -> R2AuthRecord? {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    private func setCurrent(_ r: R2AuthRecord?) {
        lock.lock(); current = r; lock.unlock()
    }

    private static func clean(_ jurisdiction: String?) -> String? {
        guard let j = jurisdiction?.r2Trimmed.lowercased(), !j.isEmpty, j != "default" else { return nil }
        return j
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
