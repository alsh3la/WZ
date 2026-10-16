//
//  PasswordManager.swift
//  Wz
//
//  Local password vault.
//  • PasswordEntry      – one saved login
//  • PasswordVault      – Keychain storage (this device only, never synced or backed up)
//  • PasswordStore      – unlock state (Face ID / Touch ID / passcode) + CRUD
//  • PasswordGenerator  – random password generator
//  • SecureClipboard    – copies with a 30 second expiry, local-only
//  • PasswordManagerView – presented from the Browser tab's long-press menu (MainTab.swift)
//
//  Info.plist: add NSFaceIDUsageDescription so Face ID can be used
//  (without it iOS falls back to the device passcode).
//

import SwiftUI
import UIKit
import Security
import LocalAuthentication
import WebKit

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

    enum CodingKeys: String, CodingKey {
        case id, title, website, username, password, notes, twoStepLogin, createdAt, updatedAt
    }

    /// Letter shown on the row's tile.
    var initial: String {
        let source = title.isEmpty ? website : title
        guard let first = source.trimmingCharacters(in: .whitespaces).first else { return "?" }
        return String(first).uppercased()
    }
}

extension PasswordEntry {
    /// Tolerant decoding, so logins saved before `twoStepLogin` existed still load.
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
    }
}

// MARK: - Keychain storage

enum PasswordVault {
    private static let service = "com.grim.passwordmanager"
    private static let account = "vault.v1"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static func load() -> [PasswordEntry] {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return [] }
        return (try? JSONDecoder().decode([PasswordEntry].self, from: data)) ?? []
    }

    @discardableResult
    static func save(_ entries: [PasswordEntry]) -> Bool {
        guard let data = try? JSONEncoder().encode(entries) else { return false }
        let status = SecItemUpdate(baseQuery as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }
}

// MARK: - Store

@MainActor
final class PasswordStore: ObservableObject {
    static let shared = PasswordStore()

    @Published private(set) var entries: [PasswordEntry] = []
    @Published private(set) var isUnlocked = false
    @Published var authError: String?

    private init() {}

    /// Face ID / Touch ID, falling back to the device passcode.
    func unlock() {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            authError = "Set a device passcode in Settings to use the Password Manager."
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: "Unlock your saved passwords") { success, evalError in
            let cancelled = (evalError as? LAError)?.code == .userCancel
            let message: String? = success || cancelled ? nil : evalError?.localizedDescription
            Task { @MainActor in
                if success {
                    self.entries = PasswordVault.load()
                    self.isUnlocked = true
                    self.authError = nil
                } else {
                    self.authError = message
                }
            }
        }
    }

    /// Clears decrypted data from memory.
    func lock() {
        entries = []
        isUnlocked = false
    }

    func upsert(_ entry: PasswordEntry) {
        if let i = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[i] = entry
        } else {
            entries.append(entry)
        }
        PasswordVault.save(entries)
    }

    func delete(_ id: UUID) {
        entries.removeAll { $0.id == id }
        PasswordVault.save(entries)
    }

    func contains(_ id: UUID) -> Bool {
        entries.contains { $0.id == id }
    }

    /// Adds imported logins in one save, skipping any you already have
    /// (same site, username and password). Does nothing while locked, so an
    /// import can never overwrite the vault with a partial list.
    func merge(_ imported: [PasswordEntry]) -> (added: Int, skipped: Int) {
        guard isUnlocked else { return (0, imported.count) }
        var added = 0
        var skipped = 0
        for var item in imported {
            let site = PasswordAutofill.normalizedHost(item.website)
            let duplicate = entries.contains {
                $0.username == item.username
                    && $0.password == item.password
                    && PasswordAutofill.normalizedHost($0.website) == site
            }
            if duplicate {
                skipped += 1
            } else {
                item.id = UUID()
                item.updatedAt = Date()
                entries.append(item)
                added += 1
            }
        }
        if added > 0 { PasswordVault.save(entries) }
        return (added, skipped)
    }
}

// MARK: - Generator

enum PasswordGenerator {
    static func make(length: Int = 20, symbols: Bool = true) -> String {
        let lower = Array("abcdefghijkmnopqrstuvwxyz")
        let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let digits = Array("23456789")
        let special = Array("!@#$%^&*-_=+?")

        var pools: [[Character]] = [lower, upper, digits]
        if symbols { pools.append(special) }
        let all = pools.flatMap { $0 }

        // One from every pool so the result always mixes character types.
        var chars: [Character] = pools.compactMap { $0.randomElement() }
        while chars.count < max(length, pools.count) {
            if let c = all.randomElement() { chars.append(c) }
        }
        chars.shuffle()
        return String(chars)
    }
}

// MARK: - Clipboard

enum SecureClipboard {
    static let seconds: TimeInterval = 30

    static func copy(_ text: String) {
        UIPasteboard.general.setItems(
            [["public.utf8-plain-text": text]],
            options: [.localOnly: true,
                      .expirationDate: Date().addingTimeInterval(seconds)]
        )
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

// MARK: - Browser autofill

/// Used by the in-app browser (BrowserViewModel.swift) to fill saved logins.
/// Finding out *whether* a login exists for a site needs no unlock, but the
/// username and password are only read and typed into the page after
/// Face ID / Touch ID / passcode succeeds.
enum PasswordAutofill {

    /// "https://www.Example.com/login" -> "example.com"
    static func normalizedHost(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let host = URL(string: s)?.host, !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Two-part endings such as "co.uk", so "bbc.co.uk" is treated as one site.
    private static let multiPartSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "com.au", "net.au", "org.au", "co.nz",
        "co.jp", "co.in", "co.kr", "co.il", "co.za", "com.br", "com.mx", "com.ar",
        "com.tr", "com.sa", "com.eg", "com.bh", "com.sg", "com.my", "com.hk", "com.cn", "com.pk"
    ]

    /// Hosting domains where unrelated people own sibling subdomains
    /// ("alice.github.io" and "bob.github.io"). These only match exactly.
    private static let sharedHostSuffixes: [String] = [
        "github.io", "gitlab.io", "blogspot.com", "herokuapp.com", "vercel.app", "netlify.app",
        "pages.dev", "workers.dev", "web.app", "firebaseapp.com", "appspot.com",
        "azurewebsites.net", "cloudfront.net", "amazonaws.com", "glitch.me", "repl.co",
        "onrender.com", "wordpress.com", "wixsite.com", "weebly.com", "tumblr.com",
        "fly.dev", "ngrok.io", "ngrok-free.app", "trycloudflare.com"
    ]

    /// "accounts.google.com" -> "google.com", "news.bbc.co.uk" -> "bbc.co.uk"
    private static func siteKey(_ host: String) -> String {
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count > 2 else { return host }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if multiPartSuffixes.contains(lastTwo) { return labels.suffix(3).joined(separator: ".") }
        return lastTwo
    }

    /// A saved login matches the page when:
    /// - the hosts are the same, or the page is a subdomain of the saved site, or
    /// - both belong to the same site: a login saved for "myaccount.google.com" also
    ///   works on "accounts.google.com", where Google's sign-in form lives.
    /// Look-alikes ("example.com.evil.com"), IP addresses and shared hosting
    /// domains never match across different subdomains.
    static func matches(_ entry: PasswordEntry, host: String) -> Bool {
        guard let saved = normalizedHost(entry.website), !entry.password.isEmpty else { return false }
        var page = host.lowercased()
        if page.hasPrefix("www.") { page = String(page.dropFirst(4)) }

        if page == saved || page.hasSuffix("." + saved) { return true }

        // IP addresses (and IPv6): exact match only.
        let numeric = CharacterSet(charactersIn: "0123456789.:")
        if saved.unicodeScalars.allSatisfy({ numeric.contains($0) }) { return false }
        if page.unicodeScalars.allSatisfy({ numeric.contains($0) }) { return false }

        // Shared hosting: exact match only.
        for suffix in sharedHostSuffixes {
            if page == suffix || page.hasSuffix("." + suffix) { return false }
            if saved == suffix || saved.hasSuffix("." + suffix) { return false }
        }
        return siteKey(page) == siteKey(saved)
    }

    /// Only logins saved for the site you are on.
    static func entries(forHost host: String) -> [PasswordEntry] {
        PasswordVault.load().filter { matches($0, host: host) }
    }

    /// Only autofills over HTTPS (or localhost), so credentials never go to a plain-HTTP page.
    static func isFillable(_ url: URL?) -> Bool {
        guard let url, let host = url.host else { return false }
        return url.scheme == "https" || host == "localhost"
    }

    /// Face ID / Touch ID / passcode. `completion` always runs on the main actor.
    static func authenticate(completion: @escaping @MainActor (Bool) -> Void) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            Task { @MainActor in completion(false) }
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: "Fill your saved password") { success, _ in
            Task { @MainActor in completion(success) }
        }
    }

    /// Which screen of a login the page is showing.
    enum Step {
        case username   // two-step sites: username/email screen
        case password   // password screen (or a single-step form)
    }

    /// JavaScript shared by detection and filling: finds a visible username/email field.
    private static let pageHelpersJS = """
    const isVisible = function(el) {
      const r = el.getBoundingClientRect();
      const s = getComputedStyle(el);
      return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none';
    };
    const findUsernameField = function(scope) {
      const inputs = Array.from((scope || document).querySelectorAll('input')).filter(function(i) {
        const t = (i.getAttribute('type') || 'text').toLowerCase();
        return isVisible(i) && ['text', 'email', 'tel'].indexOf(t) !== -1 && !i.disabled && !i.readOnly;
      });
      const hint = /user|e-?mail|login|account|identifier|phone|mobile/i;
      const notHint = /search|query|coupon|zip|postal|captcha/i;
      for (let n = 0; n < inputs.length; n++) {
        const i = inputs[n];
        const t = (i.getAttribute('type') || 'text').toLowerCase();
        const d = [i.name, i.id, i.getAttribute('autocomplete'), i.getAttribute('aria-label'), i.placeholder].join(' ');
        if (notHint.test(d)) { continue; }
        if (t === 'email' || hint.test(d)) { return i; }
      }
      return null;
    };
    """

    /// Detects which login screen is showing. The username screen is only reported
    /// when `wantsUsernameStep` is true (a saved two-step login exists for this site).
    @MainActor
    static func detectStep(_ webView: WKWebView,
                           wantsUsernameStep: Bool,
                           completion: @escaping @MainActor (Step?) -> Void) {
        let js = """
        (function() {
          \(pageHelpersJS)
          const pw = Array.from(document.querySelectorAll('input[type=password]')).filter(isVisible);
          if (pw.length > 0) { return 'password'; }
          if (\(wantsUsernameStep ? "true" : "false") && findUsernameField(document)) { return 'username'; }
          return 'none';
        })();
        """
        webView.evaluateJavaScript(js) { result, _ in
            let step: Step?
            switch result as? String {
            case "password": step = .password
            case "username": step = .username
            default:         step = nil
            }
            Task { @MainActor in completion(step) }
        }
    }

    /// Types the username and password into the page's login form. Runs in
    /// an isolated JavaScript world, so scripts on the page can't read the values.
    ///
    /// - `.username` step: fills only the username/email (two-step sites, first screen).
    /// - `.password` step: fills the password; for two-step logins that is the password
    ///   only, otherwise the username next to it as well.
    @MainActor
    static func fill(_ entry: PasswordEntry, in webView: WKWebView, step: Step) {
        let mode: String
        switch step {
        case .username: mode = "username"
        case .password: mode = entry.twoStepLogin ? "password" : "both"
        }
        let script = """
        \(pageHelpersJS)
        const setValue = function(el, v) {
          const setter = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), 'value').set;
          setter.call(el, v);
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
        };
        if (mode === 'username') {
          const field = findUsernameField(document);
          if (!field || !u) { return false; }
          setValue(field, u);
          return true;
        }
        const pwFields = Array.from(document.querySelectorAll('input[type=password]')).filter(isVisible);
        if (pwFields.length === 0) { return false; }
        const pw = pwFields[0];
        if (mode === 'both' && u) {
          const scope = pw.form || document;
          const allowed = ['text', 'email', 'tel', ''];
          let user = null;
          Array.from(scope.querySelectorAll('input')).filter(function(i) {
            return isVisible(i) && allowed.indexOf((i.getAttribute('type') || '').toLowerCase()) !== -1;
          }).forEach(function(c) {
            if (c.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING) { user = c; }
          });
          if (user) { setValue(user, u); }
        }
        setValue(pw, p);
        return true;
        """
        webView.callAsyncJavaScript(script,
                                    arguments: ["u": entry.username, "p": entry.password, "mode": mode],
                                    in: nil,
                                    in: .defaultClient,
                                    completionHandler: nil)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

// MARK: - Main view

struct PasswordManagerView: View {
    @ObservedObject private var store = PasswordStore.shared
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var search = ""
    @State private var editing: PasswordEntry?
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var showTransfer = false

    private var filtered: [PasswordEntry] {
        let sorted = store.entries.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return sorted }
        return sorted.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.website.localizedCaseInsensitiveContains(q)
                || $0.username.localizedCaseInsensitiveContains(q)
        }
    }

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
        .sheet(isPresented: $showTransfer) { PasswordTransferView() }
        .sheet(item: $editing) { entry in
            PasswordEditorSheet(
                entry: entry,
                isNew: !store.contains(entry.id),
                onSave: { store.upsert($0) },
                onDelete: { store.delete(entry.id) },
                onCopy: { copy($0, label: $1) }
            )
        }
        .onAppear {
            if !store.isUnlocked { store.unlock() }
        }
        // Re-lock as soon as the app leaves the foreground or the screen closes.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { store.lock() }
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
                    circleButton("arrow.up.arrow.down") { showTransfer = true }
                    circleButton("plus") { editing = PasswordEntry() }
                    circleButton("lock.fill") { store.lock() }
                }
                circleButton("xmark") { dismiss() }
            }
            .padding(.top, 6)
        }
    }

    private func circleButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }

    // MARK: Locked

    private var lockedContent: some View {
        VStack(spacing: 14) {
            Spacer()
            iconTile(side: 64, symbol: "lock.fill")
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
                Label("Unlock", systemImage: "faceid")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 11)
                    .background(Capsule().fill(Color.blue))
            }
            .buttonStyle(.plain)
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
                iconTile(side: 64, symbol: "key.fill")
                Text("No passwords yet.\nTap + to save your first login.")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.5))
                    .multilineTextAlignment(.center)
                Button { editing = PasswordEntry() } label: {
                    Text("Add Password")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.blue))
                }
                .buttonStyle(.plain)
                Spacer()
                Spacer()
            }
            .padding(.horizontal, 30)
            .frame(maxWidth: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    searchField
                    if filtered.isEmpty {
                        Text("No matches")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.5))
                            .padding(.top, 30)
                    }
                    ForEach(filtered) { entry in
                        row(entry)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.white.opacity(0.4))
            TextField("Search", text: $search)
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
    }

    private func row(_ entry: PasswordEntry) -> some View {
        HStack(spacing: 12) {
            Button { editing = entry } label: {
                HStack(spacing: 14) {
                    Text(entry.initial)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .frame(width: 46, height: 46)
                        .background(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(Color(red: 0.09, green: 0.16, blue: 0.30))
                        )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.title.isEmpty ? (entry.website.isEmpty ? "Untitled" : entry.website) : entry.title)
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(entry.username.isEmpty ? "No username" : entry.username)
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button { copy(entry.password, label: "Password") } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.75))
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.06)))
        .contextMenu {
            if !entry.username.isEmpty {
                Button { copy(entry.username, label: "Username") } label: {
                    Label("Copy Username", systemImage: "person")
                }
            }
            Button { copy(entry.password, label: "Password") } label: {
                Label("Copy Password", systemImage: "key")
            }
            Button { editing = entry } label: { Label("Edit", systemImage: "pencil") }
            Button(role: .destructive) { store.delete(entry.id) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func iconTile(side: CGFloat, symbol: String) -> some View {
        RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)
            .fill(Color(red: 0.09, green: 0.16, blue: 0.30))
            .frame(width: side, height: side)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: side * 0.42, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(colors: AppHeaderTheme.eyebrowGradient, startPoint: .top, endPoint: .bottom)
                    )
            )
    }

    // MARK: Copy + toast

    private func copy(_ text: String, label: String) {
        guard !text.isEmpty else { return }
        SecureClipboard.copy(text)
        showToast("\(label) copied · clears in \(Int(SecureClipboard.seconds))s")
    }

    private func showToast(_ text: String) {
        toastTask?.cancel()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { toast = text }
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { toast = nil }
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            Text(toast)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(Capsule().fill(Color(red: 0.16, green: 0.16, blue: 0.18)))
                .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                .padding(.bottom, 30)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Editor

private struct PasswordEditorSheet: View {
    let isNew: Bool
    let onSave: (PasswordEntry) -> Void
    let onDelete: () -> Void
    let onCopy: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: PasswordEntry
    @State private var reveal: Bool
    @State private var length = 20
    @State private var confirmDelete = false

    init(entry: PasswordEntry,
         isNew: Bool,
         onSave: @escaping (PasswordEntry) -> Void,
         onDelete: @escaping () -> Void,
         onCopy: @escaping (String, String) -> Void) {
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCopy = onCopy
        _draft = State(initialValue: entry)
        _reveal = State(initialValue: isNew)
    }

    private var canSave: Bool {
        let hasName = !draft.title.trimmingCharacters(in: .whitespaces).isEmpty
            || !draft.website.trimmingCharacters(in: .whitespaces).isEmpty
        return hasName && !draft.password.isEmpty
    }

    private struct Strength {
        let label: String
        let color: Color
        let fraction: Double
    }

    private var strength: Strength? {
        let p = draft.password
        guard !p.isEmpty else { return nil }
        var score = 0
        if p.count >= 8 { score += 1 }
        if p.count >= 12 { score += 1 }
        if p.count >= 16 { score += 1 }
        if p.rangeOfCharacter(from: .lowercaseLetters) != nil,
           p.rangeOfCharacter(from: .uppercaseLetters) != nil { score += 1 }
        if p.rangeOfCharacter(from: .decimalDigits) != nil { score += 1 }
        if p.rangeOfCharacter(from: CharacterSet.alphanumerics.inverted) != nil { score += 1 }
        switch score {
        case 0...2: return Strength(label: "Weak", color: .red, fraction: 0.25)
        case 3...4: return Strength(label: "Fair", color: .orange, fraction: 0.55)
        case 5:     return Strength(label: "Good", color: .yellow, fraction: 0.8)
        default:    return Strength(label: "Strong", color: .green, fraction: 1)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $draft.title)
                    TextField("Website", text: $draft.website)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        TextField("Username or email", text: $draft.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !draft.username.isEmpty {
                            Button { onCopy(draft.username, "Username") } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Toggle("Two-step login", isOn: $draft.twoStepLogin)
                } header: {
                    Text("Login")
                } footer: {
                    Text("Turn on for sites that ask for the username first and the password on the next screen. The browser then offers to fill each screen in turn.")
                }
                .listRowBackground(Color.white.opacity(0.06))

                Section("Password") {
                    HStack(spacing: 12) {
                        Group {
                            if reveal {
                                TextField("Password", text: $draft.password)
                            } else {
                                SecureField("Password", text: $draft.password)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))

                        Button { reveal.toggle() } label: {
                            Image(systemName: reveal ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)

                        if !draft.password.isEmpty {
                            Button { onCopy(draft.password, "Password") } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    if let s = strength {
                        HStack(spacing: 10) {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.white.opacity(0.12))
                                    Capsule().fill(s.color)
                                        .frame(width: geo.size.width * s.fraction)
                                }
                            }
                            .frame(height: 6)
                            Text(s.label)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(s.color)
                        }
                    }

                    Stepper("Length: \(length)", value: $length, in: 8...40)

                    Button {
                        draft.password = PasswordGenerator.make(length: length)
                        reveal = true
                    } label: {
                        Label("Generate Strong Password", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.borderless)
                }
                .listRowBackground(Color.white.opacity(0.06))

                Section("Notes") {
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...8)
                }
                .listRowBackground(Color.white.opacity(0.06))

                if !isNew {
                    Section {
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label("Delete Password", systemImage: "trash")
                        }
                    }
                    .listRowBackground(Color.white.opacity(0.06))
                }
            }
            .scrollContentBackground(.hidden)
            .background { AppHeaderTheme.backgroundView() }
            .navigationTitle(isNew ? "New Password" : "Edit Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
            .confirmationDialog("Delete this password?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    onDelete()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .tint(.white)
        .preferredColorScheme(.dark)
    }

    private func save() {
        var entry = draft
        if entry.title.trimmingCharacters(in: .whitespaces).isEmpty { entry.title = entry.website }
        entry.updatedAt = Date()
        onSave(entry)
        dismiss()
    }
}
