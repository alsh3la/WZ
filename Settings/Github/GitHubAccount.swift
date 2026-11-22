//
//  GitHubAccount.swift
//  Grim
//
//  Created by rs on 22/11/2026.
//


//
//  GitHubAccounts.swift
//  Grim
//
//  GitHub tool: several GitHub accounts, one of them active. Replaces GitHubTokenStore.swift.
//
//  • GitHubAccount: login, name, avatar, token scopes (nil = fine-grained token), dates.
//    The list lives in UserDefaults "github_accounts"; the active id in "github_active_account".
//  • GitHubTokenStore (nonisolated): one Keychain item per account (service
//    "com.grim.github.accounts", account = account id). `load()` still returns "the token", now
//    the active account's, so uploads, releases, Gists and Clone Automation follow the active
//    account with no other changes.
//  • GitHubAccountStore (@MainActor, shared): add (verifies the token with GET /user; adding a
//    login that already exists replaces its token), switch, verify again, remove.
//  • Repository settings (primary / secondary repo, tags) are kept per account.
//
//  Migration: the single token saved by earlier versions (Keychain account
//  "github_uploader_token") and its repository settings become the first account automatically.
//
//  API Manager: GitHub is an `.external` provider. It shows "Signed in" when an account exists,
//  Test re-verifies the active account, and every stored token is fed to the log redactor.
//  Tokens are kept AfterFirstUnlockThisDeviceOnly (still readable by automations after the first
//  unlock, never in backups); items saved by older builds are upgraded once.
//

import SwiftUI
import Security

// MARK: - Model

nonisolated struct GitHubAccount: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var login: String
    var name: String?
    var avatarURL: String?
    /// Classic token scopes from X-OAuth-Scopes; nil for fine-grained tokens (GitHub doesn't report them).
    var scopes: [String]?
    var added: Date
    var lastVerified: Date?

    var displayName: String { login.isEmpty ? "GitHub Account" : "@\(login)" }
    var isFineGrained: Bool { scopes == nil }
    func has(_ scope: String) -> Bool { scopes?.contains(scope) ?? true }
}

nonisolated enum GitHubAccountError: LocalizedError {
    case emptyToken
    case invalidToken
    case http(Int, String?)
    case unreadable
    case keychain

    var errorDescription: String? {
        switch self {
        case .emptyToken:          return "Paste a token first."
        case .invalidToken:        return "GitHub rejected this token. Check it hasn't expired or been revoked."
        case .http(let c, let m):  return "GitHub returned HTTP \(c)" + (m.map { ": \($0)" } ?? ".")
        case .unreadable:          return "GitHub sent an unreadable response."
        case .keychain:            return "Couldn't save the token in the Keychain."
        }
    }
}

// MARK: - Token store (Keychain)

nonisolated enum GitHubTokenStore {
    static let service = "com.grim.github.accounts"
    static let accountsKey = "github_accounts"
    static let activeKey = "github_active_account"
    private static let legacyAccount = "github_uploader_token"
    private static let legacySettingsKey = "github_uploader_settings"
    private static let accessibilityFlag = "github_tokens_thisDeviceOnly.v1"

    // MARK: Active token (used everywhere a token is needed)

    /// The active account's token ("" when there is none).
    static func load() -> String {
        migrateIfNeeded()
        return token(for: activeID)
    }

    static var activeID: UUID? {
        UserDefaults.standard.string(forKey: activeKey).flatMap(UUID.init(uuidString:))
    }

    static func setActiveID(_ id: UUID?) {
        if let id { UserDefaults.standard.set(id.uuidString, forKey: activeKey) }
        else { UserDefaults.standard.removeObject(forKey: activeKey) }
    }

    // MARK: Accounts list

    static func loadAccounts() -> [GitHubAccount] {
        guard let data = UserDefaults.standard.data(forKey: accountsKey),
              let list = try? JSONDecoder().decode([GitHubAccount].self, from: data) else { return [] }
        return list
    }

    static func saveAccounts(_ list: [GitHubAccount]) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: accountsKey) }
    }

    // MARK: Per-account Keychain items

    static func token(for id: UUID?) -> String {
        guard let id else { return "" }
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecReturnData as String:  true,
            kSecMatchLimit as String:  kSecMatchLimitOne
        ]
        var result: AnyObject?
        SecItemCopyMatching(query as CFDictionary, &result)
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else { return "" }
        return value
    }

    /// Updates the item in place (adds it when missing), so a failed write never loses the old token.
    @discardableResult
    static func setToken(_ value: String, for id: UUID) -> Bool {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString
        ]
        let attrs: [String: Any] = [
            kSecValueData as String:      Data(value.utf8),
            // Automations still run after the first unlock; ThisDeviceOnly keeps it out of backups.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attrs) { _, new in new } as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    /// Every stored token (for the API Manager log redactor only).
    static func allTokens() -> [String] {
        loadAccounts().map { token(for: $0.id) }.filter { !$0.isEmpty }
    }

    /// Items written by builds before API Manager were AfterFirstUnlock (included in backups).
    private static func upgradeAccessibilityIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: accessibilityFlag) else { return }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service]
        let attrs: [String: Any] = [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        // Retried next launch if the Keychain was locked (errSecInteractionNotAllowed).
        if status == errSecSuccess || status == errSecItemNotFound {
            UserDefaults.standard.set(true, forKey: accessibilityFlag)
        }
    }

    static func deleteToken(for id: UUID) {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Per-account repository settings key.
    static func settingsKey(for id: UUID?) -> String {
        id.map { "\(legacySettingsKey).\($0.uuidString)" } ?? legacySettingsKey
    }

    // MARK: Migration from the single-token version

    static func migrateIfNeeded() {
        upgradeAccessibilityIfNeeded()
        guard loadAccounts().isEmpty else { return }
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: legacyAccount,
            kSecReturnData as String:  true,
            kSecMatchLimit as String:  kSecMatchLimitOne
        ]
        var result: AnyObject?
        SecItemCopyMatching(query as CFDictionary, &result)
        guard let data = result as? Data, let legacy = String(data: data, encoding: .utf8), !legacy.isEmpty else { return }

        let account = GitHubAccount(id: UUID(), login: "", name: nil, avatarURL: nil, scopes: [],
                                    added: Date(), lastVerified: nil)
        setToken(legacy, for: account.id)
        saveAccounts([account])
        setActiveID(account.id)
        if let settings = UserDefaults.standard.data(forKey: legacySettingsKey) {
            UserDefaults.standard.set(settings, forKey: settingsKey(for: account.id))
        }
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrAccount as String: legacyAccount] as CFDictionary)
    }
}

// MARK: - Account store

@MainActor
final class GitHubAccountStore: ObservableObject {
    static let shared = GitHubAccountStore()

    @Published private(set) var accounts: [GitHubAccount] = []
    @Published private(set) var activeID: UUID?
    @Published private(set) var verifying: Set<UUID> = []

    var active: GitHubAccount? { accounts.first { $0.id == activeID } }
    var activeToken: String { GitHubTokenStore.token(for: activeID) }
    var hasAccounts: Bool { !accounts.isEmpty }

    private init() {
        GitHubTokenStore.migrateIfNeeded()
        accounts = GitHubTokenStore.loadAccounts()
        activeID = GitHubTokenStore.activeID
        if active == nil, let first = accounts.first { switchTo(first.id) }
        // A migrated account has no login yet: look it up once.
        for a in accounts where a.login.isEmpty {
            Task { await verify(a.id) }
        }
    }

    // MARK: Add / switch / remove

    /// Verifies the token with GitHub, then adds it (or replaces the token of the same login) and
    /// makes it the active account.
    @discardableResult
    func add(token raw: String) async throws -> GitHubAccount {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw GitHubAccountError.emptyToken }
        let info = try await Self.lookup(token)

        var account: GitHubAccount
        if let i = accounts.firstIndex(where: { $0.login.caseInsensitiveCompare(info.login) == .orderedSame }) {
            accounts[i].name = info.name
            accounts[i].avatarURL = info.avatarURL
            accounts[i].scopes = info.scopes
            accounts[i].lastVerified = Date()
            account = accounts[i]
        } else {
            account = GitHubAccount(id: UUID(), login: info.login, name: info.name, avatarURL: info.avatarURL,
                                    scopes: info.scopes, added: Date(), lastVerified: Date())
        }
        guard GitHubTokenStore.setToken(token, for: account.id) else {
            throw GitHubAccountError.keychain
        }
        if !accounts.contains(where: { $0.id == account.id }) { accounts.append(account) }
        persist()
        switchTo(account.id)
        Self.notifyAPIManager()
        return account
    }

    func switchTo(_ id: UUID) {
        guard accounts.contains(where: { $0.id == id }) else { return }
        activeID = id
        GitHubTokenStore.setActiveID(id)
    }

    /// Removes the account, its Keychain token and its repository settings.
    func remove(_ id: UUID) {
        GitHubTokenStore.deleteToken(for: id)
        UserDefaults.standard.removeObject(forKey: GitHubTokenStore.settingsKey(for: id))
        accounts.removeAll { $0.id == id }
        persist()
        if activeID == id {
            activeID = accounts.first?.id
            GitHubTokenStore.setActiveID(activeID)
        }
        Self.notifyAPIManager()
    }

    /// API Manager status row + redactor follow account changes.
    private static func notifyAPIManager() {
        Task.detached(priority: .utility) { await APIKeyResolver.shared.externalChanged() }
    }

    /// Re-checks the stored token (login, avatar, scopes). Returns an error message, or nil.
    @discardableResult
    func verify(_ id: UUID) async -> String? {
        let token = GitHubTokenStore.token(for: id)
        guard !token.isEmpty else { return "No token is stored for this account." }
        verifying.insert(id)
        defer { verifying.remove(id) }
        do {
            let info = try await Self.lookup(token)
            guard let i = accounts.firstIndex(where: { $0.id == id }) else { return nil }
            accounts[i].login = info.login
            accounts[i].name = info.name
            accounts[i].avatarURL = info.avatarURL
            accounts[i].scopes = info.scopes
            accounts[i].lastVerified = Date()
            persist()
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func persist() { GitHubTokenStore.saveAccounts(accounts) }

    // MARK: GitHub

    private struct UserInfo {
        let login: String
        let name: String?
        let avatarURL: String?
        let scopes: [String]?
    }

    private static func lookup(_ token: String) async throws -> UserInfo {
        guard let url = URL(string: "https://api.github.com/user") else { throw GitHubAccountError.unreadable }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)",             forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28",                  forHTTPHeaderField: "X-GitHub-Api-Version")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitHubAccountError.unreadable }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard http.statusCode == 200 else {
            if http.statusCode == 401 { throw GitHubAccountError.invalidToken }
            throw GitHubAccountError.http(http.statusCode, json?["message"] as? String)
        }
        guard let login = json?["login"] as? String else { throw GitHubAccountError.unreadable }
        let scopes = (http.value(forHTTPHeaderField: "X-OAuth-Scopes"))
            .map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        return UserInfo(login: login,
                        name: (json?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                        avatarURL: json?["avatar_url"] as? String,
                        scopes: scopes)
    }
}
