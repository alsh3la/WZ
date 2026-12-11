//
//  PasswordManager.swift
//  Grim
//
//  Local password vault.
//  • PasswordEntry       – one saved login (+ 2FA, backup codes, tags, history)
//  • PasswordStore       – unlock state (Face ID / Touch ID / passcode), auto-lock, CRUD,
//                          Recently Deleted, import merge, security health
//  • PasswordManagerView – presented from the Browser tab's long-press menu (MainTab.swift)
//
//  Related files:
//  • PasswordVault.swift     – encrypted Keychain storage (Secure Enclave wrapped key)
//  • PasswordAutofill.swift  – browser autofill for WKWebView
//  • PasswordSecurity.swift  – generator, strength, health audit, categories, TOTP, clipboard
//  • PasswordViews.swift     – editor, generator, 2FA, backup codes, shared UI pieces
//  • PasswordDashboard.swift – Security Check, Recently Deleted, Settings
//  • PasswordTransferError.swift – encrypted backup (.grimpw), CSV import/export
//  • PasswordWordlist.swift  – passphrase words
//

import SwiftUI
import UIKit
import LocalAuthentication

// MARK: - Model

struct PasswordEntry: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String = ""
    var website: String = ""
    var username: String = ""
    var password: String = ""
    var notes: String = ""
    /// The site asks for the username on one screen and the password on the next
    /// (Google, Microsoft, ...). The browser then offers to fill each screen in turn.
    var twoStepLogin: Bool = false
    var createdAt = Date()
    var updatedAt = Date()

    // Added with vault v2. All optional on disk, so older data and v1 backups still load.
    /// nil = picked automatically from the website (SmartCategorizer).
    var category: PasswordCategory? = nil
    var tags: [String] = []
    var isFavorite: Bool = false
    var totp: TOTPConfig? = nil
    var recoveryCodes: [RecoveryCode] = []
    /// Newest first, at most `PasswordStore.historyLimit`.
    var passwordHistory: [PasswordHistoryItem] = []
    var passwordChangedAt: Date? = nil
    var lastUsedAt: Date? = nil
    /// Set while the login is in Recently Deleted.
    var deletedAt: Date? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, website, username, password, notes, twoStepLogin, createdAt, updatedAt
        case category, tags, isFavorite, totp, recoveryCodes, passwordHistory
        case passwordChangedAt, lastUsedAt, deletedAt
    }

    /// Letter shown on the row's tile.
    var initial: String {
        let source = title.isEmpty ? website : title
        guard let first = source.trimmingCharacters(in: .whitespaces).first else { return "?" }
        return String(first).uppercased()
    }

    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { return t }
        let w = website.trimmingCharacters(in: .whitespaces)
        return w.isEmpty ? "Untitled" : (PasswordAutofill.normalizedHost(w) ?? w)
    }

    var unusedRecoveryCodes: Int { recoveryCodes.filter { !$0.isUsed }.count }
}

extension PasswordEntry {
    /// Tolerant decoding, so logins saved by older versions still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        website = try c.decodeIfPresent(String.self, forKey: .website) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        twoStepLogin = try c.decodeIfPresent(Bool.self, forKey: .twoStepLogin) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        // New fields never fail the whole login: an unknown value just falls back.
        category = (try? c.decodeIfPresent(String.self, forKey: .category)).flatMap { $0 }
            .flatMap(PasswordCategory.init(rawValue:))
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        isFavorite = (try? c.decodeIfPresent(Bool.self, forKey: .isFavorite)) ?? false
        totp = (try? c.decodeIfPresent(TOTPConfig.self, forKey: .totp)) ?? nil
        recoveryCodes = (try? c.decodeIfPresent([RecoveryCode].self, forKey: .recoveryCodes)) ?? []
        passwordHistory = (try? c.decodeIfPresent([PasswordHistoryItem].self, forKey: .passwordHistory)) ?? []
        passwordChangedAt = (try? c.decodeIfPresent(Date.self, forKey: .passwordChangedAt)) ?? nil
        lastUsedAt = (try? c.decodeIfPresent(Date.self, forKey: .lastUsedAt)) ?? nil
        deletedAt = (try? c.decodeIfPresent(Date.self, forKey: .deletedAt)) ?? nil
    }
}

/// What an import did (or would do).
struct PasswordMergeResult {
    var added = 0
    var updated = 0
    var skipped = 0

    var summary: String {
        var parts: [String] = []
        parts.append("\(added) new")
        if updated > 0 { parts.append("\(updated) updated") }
        if skipped > 0 { parts.append("\(skipped) already saved") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Store

@MainActor
final class PasswordStore: ObservableObject {
    static let shared = PasswordStore()
    static let trashRetentionDays = 30
    static let historyLimit = 10

    /// Active logins (not in Recently Deleted).
    @Published private(set) var entries: [PasswordEntry] = []
    /// Recently Deleted, newest first.
    @Published private(set) var trash: [PasswordEntry] = []
    @Published private(set) var isUnlocked = false
    @Published private(set) var isAuthenticating = false
    @Published private(set) var health = PasswordHealthReport.empty
    @Published var authError: String?
    /// Set when the last change couldn't be written to the Keychain.
    @Published var saveError: String?

    private var all: [PasswordEntry] = []
    private var autoLockTask: Task<Void, Never>?

    private init() {}

    // MARK: Lock

    /// Face ID / Touch ID, falling back to the device passcode.
    func unlock() {
        guard !isUnlocked, !isAuthenticating else { return }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            authError = "Set a device passcode in Settings to use the Password Manager."
            return
        }
        isAuthenticating = true
        context.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: "Unlock your saved passwords") { success, evalError in
            let code = (evalError as? LAError)?.code
            let quiet = code == .userCancel || code == .appCancel || code == .systemCancel
            let message: String? = success || quiet ? nil : evalError?.localizedDescription
            Task { @MainActor in
                self.isAuthenticating = false
                if success {
                    self.finishUnlock()
                } else {
                    self.authError = message
                }
            }
        }
    }

    private func finishUnlock() {
        switch PasswordVault.loadResult() {
        case .success(let list):
            all = list
            isUnlocked = true
            authError = nil
            saveError = nil
            if purgeExpiredTrash() { persist() }
            publish()
            scheduleAutoLock()
        case .failure(let error):
            // Stay locked: saving now would overwrite logins we couldn't read.
            authError = (error.errorDescription ?? "The vault couldn't be read.") + " Nothing was changed."
        }
    }

    /// Clears decrypted data from memory.
    func lock() {
        autoLockTask?.cancel()
        autoLockTask = nil
        all = []
        entries = []
        trash = []
        health = .empty
        isUnlocked = false
    }

    /// Restarts the auto-lock timer. Call on user activity.
    func touch() {
        scheduleAutoLock()
    }

    private func scheduleAutoLock() {
        autoLockTask?.cancel()
        let minutes = PasswordSettings.shared.autoLockMinutes
        guard isUnlocked, minutes > 0 else { return }
        autoLockTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.lock()
        }
    }

    // MARK: Read

    func contains(_ id: UUID) -> Bool {
        all.contains { $0.id == id }
    }

    func entry(_ id: UUID) -> PasswordEntry? {
        all.first { $0.id == id }
    }

    /// Every custom tag in use, sorted.
    var allTags: [String] {
        PMTags.normalized(entries.flatMap(\.tags))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Other active logins that use this exact password.
    func reuseCount(of password: String, excluding id: UUID) -> Int {
        guard !password.isEmpty else { return 0 }
        return entries.filter { $0.id != id && $0.password == password }.count
    }

    // MARK: Write
    //
    // Every change is refused while locked. Before, saving an editor that was still open
    // after the app auto-locked wrote a one-item list over the whole vault.

    func upsert(_ entry: PasswordEntry) {
        guard isUnlocked else { return }
        var e = entry
        if let i = all.firstIndex(where: { $0.id == e.id }) {
            let old = all[i]
            if old.password != e.password {
                if !old.password.isEmpty {
                    e.passwordHistory.insert(PasswordHistoryItem(password: old.password), at: 0)
                }
                e.passwordChangedAt = Date()
            }
            let current = e.password
            e.passwordHistory.removeAll { $0.password == current }
            e.passwordHistory = Array(e.passwordHistory.prefix(Self.historyLimit))
            all[i] = e
        } else {
            if e.passwordChangedAt == nil { e.passwordChangedAt = Date() }
            all.append(e)
        }
        commit()
    }

    /// Moves a login to Recently Deleted (kept for 30 days).
    func delete(_ id: UUID) {
        guard isUnlocked, let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].deletedAt = Date()
        commit()
    }

    func restore(_ id: UUID) {
        guard isUnlocked, let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].deletedAt = nil
        commit()
    }

    func deletePermanently(_ id: UUID) {
        guard isUnlocked else { return }
        all.removeAll { $0.id == id }
        commit()
    }

    func emptyTrash() {
        guard isUnlocked else { return }
        all.removeAll { $0.deletedAt != nil }
        commit()
    }

    func setFavorite(_ id: UUID, _ value: Bool) {
        guard isUnlocked, let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].isFavorite = value
        commit()
    }

    /// Called by browser autofill after a successful fill. Works while locked too:
    /// it then reads, changes and writes the vault directly (and only if it could read it).
    func recordUse(_ id: UUID) {
        if isUnlocked {
            guard let i = all.firstIndex(where: { $0.id == id }) else { return }
            all[i].lastUsedAt = Date()
            publish()
            persist()
        } else if case .success(var list) = PasswordVault.loadResult(),
                  let i = list.firstIndex(where: { $0.id == id }) {
            list[i].lastUsedAt = Date()
            PasswordVault.save(list)
        }
    }

    /// Keeps one login of a duplicate group and moves the others to Recently Deleted.
    /// Tags, backup codes, 2FA and notes the kept login lacks are carried over.
    func keepOnly(_ keepID: UUID, of group: [UUID]) {
        guard isUnlocked, let k = all.firstIndex(where: { $0.id == keepID }) else { return }
        var kept = all[k]
        for id in group where id != keepID {
            guard let i = all.firstIndex(where: { $0.id == id }) else { continue }
            let other = all[i]
            kept.tags = PMTags.normalized(kept.tags + other.tags)
            if kept.totp == nil { kept.totp = other.totp }
            let known = Set(kept.recoveryCodes.map { $0.code.lowercased() })
            kept.recoveryCodes += other.recoveryCodes.filter { !known.contains($0.code.lowercased()) }
            if !other.notes.isEmpty && !kept.notes.contains(other.notes) {
                kept.notes += (kept.notes.isEmpty ? "" : "\n\n") + other.notes
            }
            if other.password != kept.password, !other.password.isEmpty,
               !kept.passwordHistory.contains(where: { $0.password == other.password }) {
                kept.passwordHistory.append(PasswordHistoryItem(password: other.password))
            }
            all[i].deletedAt = Date()
        }
        kept.passwordHistory = Array(kept.passwordHistory.prefix(Self.historyLimit))
        kept.updatedAt = Date()
        all[k] = kept
        commit()
    }

    // MARK: Import

    /// Adds imported logins in one save, skipping any you already have
    /// (same site, username and password). Does nothing while locked, so an
    /// import can never overwrite the vault with a partial list.
    /// `added` includes logins updated from a newer copy in a backup.
    func merge(_ imported: [PasswordEntry]) -> (added: Int, skipped: Int) {
        guard let result = importEntries(imported) else { return (0, imported.count) }
        return (result.added + result.updated, result.skipped)
    }

    /// What `importEntries` would do, without changing anything.
    func previewImport(_ imported: [PasswordEntry]) -> PasswordMergeResult? {
        guard isUnlocked else { return nil }
        var copy = all
        return Self.merge(imported, into: &copy)
    }

    /// Merges and saves. Returns nil while locked.
    @discardableResult
    func importEntries(_ imported: [PasswordEntry]) -> PasswordMergeResult? {
        guard isUnlocked else { return nil }
        let result = Self.merge(imported, into: &all)
        if result.added + result.updated > 0 { commit() }
        return result
    }

    /// - Same id as a saved login (a backup of this vault): the newer copy wins, and the
    ///   older password goes into history. A login in Recently Deleted is brought back.
    /// - Same site, username and password as a saved login, or as an earlier row of the
    ///   same import: skipped.
    /// - Anything else is added.
    private static func merge(_ imported: [PasswordEntry], into list: inout [PasswordEntry]) -> PasswordMergeResult {
        var result = PasswordMergeResult()
        var seen = Set(list.filter { $0.deletedAt == nil }.map(dedupKey))
        for var item in imported {
            item.deletedAt = nil
            if let i = list.firstIndex(where: { $0.id == item.id }) {
                let existing = list[i]
                let restoring = existing.deletedAt != nil
                if item.updatedAt > existing.updatedAt || restoring {
                    if item.updatedAt <= existing.updatedAt { item = existing; item.deletedAt = nil }
                    if existing.password != item.password, !existing.password.isEmpty,
                       !item.passwordHistory.contains(where: { $0.password == existing.password }) {
                        item.passwordHistory.insert(PasswordHistoryItem(password: existing.password), at: 0)
                        item.passwordHistory = Array(item.passwordHistory.prefix(historyLimit))
                    }
                    list[i] = item
                    seen.insert(dedupKey(item))
                    result.updated += 1
                } else {
                    result.skipped += 1
                }
                continue
            }
            let key = dedupKey(item)
            guard !seen.contains(key) else {
                result.skipped += 1
                continue
            }
            seen.insert(key)
            if item.title.trimmingCharacters(in: .whitespaces).isEmpty {
                item.title = PasswordAutofill.normalizedHost(item.website) ?? "Untitled"
            }
            item.tags = PMTags.normalized(item.tags)
            list.append(item)
            result.added += 1
        }
        return result
    }

    private static func dedupKey(_ e: PasswordEntry) -> String {
        let site = PasswordAutofill.normalizedHost(e.website) ?? e.website.lowercased()
        return "\(site)\u{1F}\(e.username.lowercased())\u{1F}\(e.password)"
    }

    // MARK: Internals

    /// Removes logins that have been in Recently Deleted for more than 30 days.
    private func purgeExpiredTrash() -> Bool {
        let cutoff = Date().addingTimeInterval(-Double(Self.trashRetentionDays) * 86_400)
        let before = all.count
        all.removeAll { ($0.deletedAt ?? .distantFuture) < cutoff }
        return all.count != before
    }

    private func publish() {
        entries = all.filter { $0.deletedAt == nil }
        trash = all.filter { $0.deletedAt != nil }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        health = PasswordHealthReport.analyze(entries)
    }

    @discardableResult
    private func persist() -> Bool {
        if PasswordVault.save(all) {
            saveError = nil
            return true
        }
        saveError = "Your last change couldn't be saved to the Keychain. Try again, or export a backup."
        return false
    }

    private func commit() {
        publish()
        persist()
        touch()
    }
}

// MARK: - Main view

private enum PMFilter: Hashable {
    case all, favorites, twoFactor
    case category(PasswordCategory)
    case tag(String)
}

private enum PMSheet: String, Identifiable {
    case transfer, health, settings, trash, generator
    var id: String { rawValue }
}

private struct PMToast: Equatable {
    var text: String
    var undoID: UUID?
}

private struct PMCategoryCount: Identifiable {
    let category: PasswordCategory
    let count: Int
    var id: String { category.rawValue }
}

private struct PMSection: Identifiable {
    let category: PasswordCategory
    let entries: [PasswordEntry]
    var id: String { category.rawValue }
}

struct PasswordManagerView: View {
    @ObservedObject private var store = PasswordStore.shared
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @ObservedObject private var settings = PasswordSettings.shared
    @ObservedObject private var capture = PMScreenCapture.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var search = ""
    @State private var filter: PMFilter = .all
    @State private var editing: PasswordEntry?
    @State private var sheet: PMSheet?
    @State private var toast: PMToast?
    @State private var toastTask: Task<Void, Never>?
    @State private var wasBackgrounded = false

    // MARK: Filtering

    private var query: String { search.trimmingCharacters(in: .whitespaces) }

    private var filtered: [PasswordEntry] {
        var list = store.entries
        switch filter {
        case .all:                 break
        case .favorites:           list = list.filter(\.isFavorite)
        case .twoFactor:           list = list.filter { $0.totp != nil }
        case .category(let c):     list = list.filter { SmartCategorizer.category(for: $0) == c }
        case .tag(let t):          list = list.filter { PMTags.contains($0.tags, t) }
        }
        let q = query
        if !q.isEmpty {
            list = list.filter { e in
                e.title.localizedCaseInsensitiveContains(q)
                    || e.website.localizedCaseInsensitiveContains(q)
                    || e.username.localizedCaseInsensitiveContains(q)
                    || e.notes.localizedCaseInsensitiveContains(q)
                    || e.tags.contains { $0.localizedCaseInsensitiveContains(q) }
                    || SmartCategorizer.category(for: e).title.localizedCaseInsensitiveContains(q)
            }
        }
        return sorted(list)
    }

    private func sorted(_ list: [PasswordEntry]) -> [PasswordEntry] {
        let byName: (PasswordEntry, PasswordEntry) -> Bool = {
            $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
        }
        switch settings.sortOrder {
        case .name:
            return list.sorted(by: byName)
        case .recentlyUpdated:
            return list.sorted { $0.updatedAt > $1.updatedAt }
        case .recentlyUsed:
            return list.sorted {
                let a = $0.lastUsedAt ?? .distantPast, b = $1.lastUsedAt ?? .distantPast
                return a == b ? byName($0, $1) : a > b
            }
        case .newest:
            return list.sorted { $0.createdAt > $1.createdAt }
        }
    }

    private var showsSections: Bool {
        settings.groupByCategory && filter == .all && query.isEmpty
    }

    private func sections(_ list: [PasswordEntry]) -> [PMSection] {
        let grouped = Dictionary(grouping: list) { SmartCategorizer.category(for: $0) }
        return PasswordCategory.allCases.compactMap { c in
            guard let items = grouped[c], !items.isEmpty else { return nil }
            return PMSection(category: c, entries: items)
        }
    }

    private var categoryCounts: [PMCategoryCount] {
        let grouped = Dictionary(grouping: store.entries) { SmartCategorizer.category(for: $0) }
        return PasswordCategory.allCases.compactMap { c in
            guard let n = grouped[c]?.count, n > 0 else { return nil }
            return PMCategoryCount(category: c, count: n)
        }
    }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 28)

            if store.isUnlocked {
                unlockedContent
            } else {
                lockedContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AppHeaderTheme.backgroundView(image: settingsStore.backgroundImage) }
        .overlay(alignment: .bottom) { toastView }
        .pmPrivacyShield()
        .sheet(item: $sheet) { which in
            switch which {
            case .transfer:  PasswordTransferView()
            case .health:    PMHealthView()
            case .settings:  PMSettingsView()
            case .trash:     PMTrashView()
            case .generator: PMGeneratorSheet()
            }
        }
        .sheet(item: $editing) { entry in
            PasswordEditorSheet(
                entry: entry,
                isNew: !store.contains(entry.id),
                onSave: { store.upsert($0) },
                onDelete: { moveToTrash(entry) },
                onCopy: { copy($0, label: $1) }
            )
        }
        .onAppear {
            if store.isUnlocked { store.touch() } else { store.unlock() }
        }
        // Re-lock as soon as the app leaves the foreground or the screen closes.
        // Coming back from the background asks for Face ID again. (Not after .inactive:
        // the Face ID prompt itself makes the app inactive, and that would loop.)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                store.lock()
                wasBackgrounded = true
            case .active:
                if wasBackgrounded {
                    wasBackgrounded = false
                    if !store.isUnlocked { store.unlock() }
                }
            default:
                break
            }
        }
        // Locking closes anything that shows passwords.
        .onChange(of: store.isUnlocked) { _, unlocked in
            if !unlocked {
                editing = nil
                if sheet != .generator { sheet = nil }
                search = ""
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            if store.isUnlocked { showToast("Screenshot taken. It may show private details.") }
        }
        .onDisappear { store.lock() }
        .preferredColorScheme(.dark)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                AppHeaderTheme.eyebrowText("BROWSER · VAULT")
                Text("Passwords")
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundColor(.white)
                if store.isUnlocked {
                    Label("\(store.entries.count) saved", systemImage: "lock.open.fill")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.white.opacity(0.5))
                        .padding(.top, 2)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                if store.isUnlocked {
                    PMCircleButton(symbol: "plus") { newEntry() }
                    Menu { moreMenu } label: { PMCircleLabel(symbol: "ellipsis") }
                    PMCircleButton(symbol: "lock.fill") { store.lock() }
                }
                PMCircleButton(symbol: "xmark") { dismiss() }
            }
            .padding(.top, 6)
        }
    }

    @ViewBuilder
    private var moreMenu: some View {
        Button { sheet = .health } label: { Label("Security Check", systemImage: "checkmark.shield") }
        Button { sheet = .generator } label: { Label("Password Generator", systemImage: "wand.and.stars") }
        Button { sheet = .transfer } label: { Label("Export & Import", systemImage: "arrow.up.arrow.down") }
        Button { sheet = .trash } label: {
            Label(store.trash.isEmpty ? "Recently Deleted" : "Recently Deleted (\(store.trash.count))",
                  systemImage: "trash")
        }
        Divider()
        Picker(selection: $settings.sortOrder) {
            ForEach(PasswordSortOrder.allCases) { Text($0.title).tag($0) }
        } label: {
            Label("Sort By", systemImage: "arrow.up.arrow.down")
        }
        .pickerStyle(.menu)
        Toggle(isOn: $settings.groupByCategory) {
            Label("Group by Category", systemImage: "square.grid.2x2")
        }
        Divider()
        Button { sheet = .settings } label: { Label("Settings", systemImage: "gearshape") }
    }

    // MARK: Locked

    private var lockedContent: some View {
        VStack(spacing: 14) {
            Spacer()
            PMIconTile(side: 64, symbol: "lock.fill")
            Text("Your passwords are locked.")
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.5))
            if let error = store.authError {
                Text(error)
                    .font(.footnote)
                    .foregroundColor(.red.opacity(0.85))
                    .multilineTextAlignment(.center)
            }
            Button { store.unlock() } label: {
                Label(store.isAuthenticating ? "Unlocking…" : "Unlock", systemImage: "faceid")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 11)
                    .background(Capsule().fill(Color.blue))
            }
            .buttonStyle(.plain)
            .disabled(store.isAuthenticating)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity)
    }

    // MARK: Unlocked

    @ViewBuilder
    private var unlockedContent: some View {
        if store.entries.isEmpty {
            VStack(spacing: 14) {
                Spacer()
                if let error = store.saveError { PMBanner(text: error, symbol: "exclamationmark.triangle.fill", tint: .red) }
                PMIconTile(side: 64, symbol: "key.fill")
                Text("No passwords yet.\nTap + to save your first login, or import a backup.")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.5))
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button { newEntry() } label: { PMCapsuleLabel(title: "Add Password", fill: .blue) }
                        .buttonStyle(.plain)
                    Button { sheet = .transfer } label: { PMCapsuleLabel(title: "Import", fill: Color.white.opacity(0.12)) }
                        .buttonStyle(.plain)
                }
                if !store.trash.isEmpty {
                    Button { sheet = .trash } label: {
                        Text("Recently Deleted (\(store.trash.count))")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.white.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Spacer()
            }
            .padding(.horizontal, 30)
            .frame(maxWidth: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let error = store.saveError {
                        PMBanner(text: error, symbol: "exclamationmark.triangle.fill", tint: .red)
                    }
                    if capture.isCaptured {
                        PMBanner(text: "Screen recording or mirroring is on. Passwords stay hidden.",
                                 symbol: "record.circle", tint: .orange)
                    }
                    healthCard
                    searchField
                    filterChips
                    listContent
                }
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var healthCard: some View {
        let report = store.health
        return Button { sheet = .health } label: {
            HStack(spacing: 14) {
                PMScoreRing(score: report.score, color: report.gradeColor, size: 50, lineWidth: 5)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Security Check · \(report.grade)")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                    Text(report.summaryLine)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.5))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white.opacity(0.35))
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(PMStyle.card))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.white.opacity(0.4))
            TextField("Search names, sites, tags", text: $search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundColor(.white)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.white.opacity(0.4))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .onChange(of: search) { _, _ in store.touch() }
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(.all, title: "All", symbol: nil, count: store.entries.count, tint: .white)
                let favorites = store.entries.filter(\.isFavorite).count
                if favorites > 0 || filter == .favorites {
                    chip(.favorites, title: "Favorites", symbol: "star.fill", count: favorites, tint: .yellow)
                }
                let withTOTP = store.entries.filter { $0.totp != nil }.count
                if withTOTP > 0 || filter == .twoFactor {
                    chip(.twoFactor, title: "2FA", symbol: "clock.badge.checkmark", count: withTOTP, tint: .mint)
                }
                ForEach(categoryCounts) { item in
                    chip(.category(item.category), title: item.category.title, symbol: item.category.symbol,
                         count: item.count, tint: item.category.color)
                }
                ForEach(store.allTags, id: \.self) { tag in
                    chip(.tag(tag), title: "#" + tag, symbol: nil,
                         count: store.entries.filter { PMTags.contains($0.tags, tag) }.count, tint: .white)
                }
            }
            .padding(.horizontal, 20)
        }
        .padding(.horizontal, -20)
    }

    private func chip(_ value: PMFilter, title: String, symbol: String?, count: Int, tint: Color) -> some View {
        PMChip(title: title, symbol: symbol, count: count, tint: tint, selected: filter == value) {
            withAnimation(.easeOut(duration: 0.15)) { filter = (filter == value && value != .all) ? .all : value }
            store.touch()
        }
    }

    @ViewBuilder
    private var listContent: some View {
        let items = filtered
        if items.isEmpty {
            Text("No matches")
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.5))
                .frame(maxWidth: .infinity)
                .padding(.top, 30)
        } else if showsSections {
            ForEach(sections(items)) { section in
                HStack(spacing: 6) {
                    Image(systemName: section.category.symbol)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(section.category.color)
                    Text(section.category.title.uppercased())
                        .font(.system(size: 12, weight: .heavy, design: .rounded))
                        .foregroundColor(.white.opacity(0.5))
                    Text("\(section.entries.count)")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.3))
                }
                .padding(.top, 8)
                .padding(.leading, 4)
                ForEach(section.entries) { row($0) }
            }
        } else {
            ForEach(items) { row($0) }
        }
    }

    private func row(_ entry: PasswordEntry) -> some View {
        let category = SmartCategorizer.category(for: entry)
        let issues = store.health.issues(for: entry.id)
        return HStack(spacing: 12) {
            Button { open(entry) } label: {
                HStack(spacing: 14) {
                    PMEntryTile(initial: entry.initial, category: category, side: 46)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(entry.displayTitle)
                                .font(.system(size: 17, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            if entry.isFavorite {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.yellow)
                            }
                        }
                        HStack(spacing: 6) {
                            Text(entry.username.isEmpty ? "No username" : entry.username)
                                .font(.subheadline)
                                .foregroundColor(.white.opacity(0.5))
                                .lineLimit(1)
                            if let worst = issues.first, worst.weight >= 0.3 {
                                Image(systemName: worst.symbol)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(worst.color)
                            }
                            if !entry.recoveryCodes.isEmpty {
                                Image(systemName: "list.number")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.white.opacity(0.35))
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let totp = entry.totp {
                Button { copyCode(totp) } label: {
                    Image(systemName: "clock.badge.checkmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.mint.opacity(0.9))
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy 2FA code")
            }

            Button { copy(entry.password, label: "Password") } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.75))
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy password")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(PMStyle.card))
        .contextMenu {
            if !entry.username.isEmpty {
                Button { copy(entry.username, label: "Username") } label: {
                    Label("Copy Username", systemImage: "person")
                }
            }
            Button { copy(entry.password, label: "Password") } label: {
                Label("Copy Password", systemImage: "key")
            }
            if let totp = entry.totp {
                Button { copyCode(totp) } label: { Label("Copy 2FA Code", systemImage: "clock.badge.checkmark") }
            }
            Button { store.setFavorite(entry.id, !entry.isFavorite) } label: {
                Label(entry.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                      systemImage: entry.isFavorite ? "star.slash" : "star")
            }
            Button { open(entry) } label: { Label("Edit", systemImage: "pencil") }
            Button(role: .destructive) { moveToTrash(entry) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    // MARK: Actions

    private func newEntry() {
        var entry = PasswordEntry()
        switch filter {
        case .favorites:         entry.isFavorite = true
        case .category(let c):   entry.category = c
        case .tag(let t):        entry.tags = [t]
        default:                 break
        }
        editing = entry
        store.touch()
    }

    private func open(_ entry: PasswordEntry) {
        editing = entry
        store.touch()
    }

    private func moveToTrash(_ entry: PasswordEntry) {
        store.delete(entry.id)
        showToast("Moved to Recently Deleted", undo: entry.id)
    }

    // MARK: Copy + toast

    private func copy(_ text: String, label: String) {
        guard !text.isEmpty else { return }
        SecureClipboard.copy(text)
        store.touch()
        showToast("\(label) copied · clears in \(Int(SecureClipboard.seconds))s")
    }

    private func copyCode(_ totp: TOTPConfig) {
        guard let code = totp.code() else { return }
        let left = totp.secondsRemaining()
        copy(code, label: left < 6 ? "Code (changes in \(left)s)" : "Code")
    }

    private func showToast(_ text: String, undo: UUID? = nil) {
        toastTask?.cancel()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { toast = PMToast(text: text, undoID: undo) }
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: undo == nil ? 2_000_000_000 : 4_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { toast = nil }
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            HStack(spacing: 12) {
                Text(toast.text)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                if let id = toast.undoID {
                    Button {
                        store.restore(id)
                        withAnimation(.easeOut(duration: 0.2)) { self.toast = nil }
                    } label: {
                        Text("Undo")
                            .font(.system(size: 14, weight: .heavy, design: .rounded))
                            .foregroundColor(.blue)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(Capsule().fill(PMStyle.toast))
            .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
            .padding(.bottom, 30)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
