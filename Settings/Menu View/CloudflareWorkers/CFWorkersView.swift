//
//  CFWorkersView.swift
//  Grim · Cloudflare Workers
//
//  Menu › Developer › Cloudflare Workers (next to API Manager). Same tokens, rows and header as API Manager.
//    CFWorkersView        account, workers.dev subdomain, every Worker (pull to refresh), New Worker
//    CFWorkerDetailView   workers.dev address on / off, Edit Code, secrets (names only), details, Delete
//    CFWorkerCodeView     the deployed code in a plain code editor (no smart quotes), Deploy
//    CFNewWorkerSheet     name, template, optional KV binding, workers.dev on → creates and deploys
//    CFUploadSiteSheet    (CFWorkersAssets.swift) index.html / .js / folders as static assets → deploys
//
//  The token is API Manager's "Cloudflare Workers" key; a missing key shows the Add key card.
//  Nothing here prints the token or a secret's value.
//

import SwiftUI
import UIKit

// MARK: - Model

/// What to do about a code-10000 answer, worked out by `CFWorkersModel.diagnose`.
enum CFWorkersFix: Equatable {
    /// The token sees other account(s), not the one in use.
    case useAccount(id: String, name: String)
    /// The token sees this account but lacks the Workers permission.
    case editToken
}

@MainActor
@Observable
final class CFWorkersModel {
    private(set) var workers: [CFWorkerScript] = []
    private(set) var subdomain: String?
    /// The subdomain lookup failed (shown as unknown, not as "none").
    private(set) var subdomainUnknown = false
    private(set) var fix: CFWorkersFix?
    private(set) var loading = false
    private(set) var loaded = false
    var error: String?

    var accountID: String? { CFWorkersAccount.known }

    func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false; loaded = true }
        fix = nil
        async let sub = Self.subdomainLookup()
        do {
            workers = try await CFWorkersAPI.shared.listWorkers()
            error = nil
        } catch CFWorkersError.permission {
            workers = []
            await diagnose()
        } catch {
            self.error = Self.message(error)
        }
        let s = await sub
        subdomainUnknown = !s.ok
        subdomain = s.value
    }

    /// ok = false when Cloudflare refused or failed (then the subdomain is unknown, not "none").
    nonisolated private static func subdomainLookup() async -> (ok: Bool, value: String?) {
        do { return (true, try await CFWorkersAPI.shared.accountSubdomain()) } catch { return (false, nil) }
    }

    /// Code 10000 means "valid token, not allowed here". Find out which: wrong account, or missing permission.
    private func diagnose() async {
        let inUse = CFWorkersAccount.known ?? ""
        let short = inUse.count > 12 ? "\(inUse.prefix(6))…\(inUse.suffix(4))" : inUse
        if let problem = await CFWorkersAPI.shared.tokenProblem() {
            error = "The token didn't verify: \(problem)"
            fix = .editToken
            return
        }
        if let accounts = try? await CFWorkersAPI.shared.accounts(), !accounts.isEmpty,
           !accounts.contains(where: { $0.id == inUse }) {
            let names = accounts.map { $0.name ?? $0.id }.joined(separator: ", ")
            error = "This token belongs to \(names), not account \(short) (from the R2 sign-in)."
            if let first = accounts.first { fix = .useAccount(id: first.id, name: first.name ?? first.id) }
            return
        }
        error = "The token is active and can see account \(short), but it has no Workers permission. Edit the token: Account › Workers Scripts › Edit."
        fix = .editToken
    }

    func useAccount(_ id: String) async {
        CFWorkersAccount.save(id)
        await load()
    }

    func url(for name: String) -> URL? {
        guard let subdomain else { return nil }
        return URL(string: "https://\(name).\(subdomain).workers.dev")
    }

    nonisolated static func message(_ error: Error) -> String {
        APIKeyRedaction.scrub((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }

    static func relative(_ date: Date?) -> String? {
        guard let date else { return nil }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Shared pieces

private struct CFSectionHeader: View {
    let title: String
    let symbol: String
    @ObservedObject private var accent = AccentThemeManager.shared

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(accent.current.soft)
            Text(title).menuSectionHeaderStyle()
        }
    }
}

private struct CFFooter: View {
    let text: String
    @Environment(\.menuTokens) private var tokens

    var body: some View {
        Text(text)
            .font(tokens.typography.subtitle)
            .foregroundColor(tokens.colors.textSecondary)
            .padding(.horizontal, 6)
            .padding(.top, 2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CFHeader: View {
    let eyebrow: String
    let title: String
    @Environment(\.menuTokens) private var tokens

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(eyebrow)
                .font(tokens.typography.eyebrow)
                .tracking(tokens.typography.eyebrowTracking)
                .foregroundStyle(LinearGradient(colors: tokens.colors.eyebrowGradient,
                                                startPoint: .leading, endPoint: .trailing))
            Text(title)
                .font(tokens.typography.largeTitle)
                .foregroundColor(tokens.colors.textPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
        }
        .padding(.top, 4)
    }
}

/// Icon, title, subtitle and any trailing control, in the Settings row style.
private struct CFRow<Trailing: View>: View {
    let icon: String
    let title: String
    let subtitle: String?
    var subtitleColor: Color? = nil
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.menuTokens) private var tokens

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconBadge(icon: icon)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(2)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(tokens.typography.subtitle)
                        .foregroundColor(subtitleColor ?? tokens.colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            trailing()
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .contentShape(Rectangle())
    }
}

private extension CFRow where Trailing == EmptyView {
    init(icon: String, title: String, subtitle: String?, subtitleColor: Color? = nil) {
        self.init(icon: icon, title: title, subtitle: subtitle, subtitleColor: subtitleColor) { EmptyView() }
    }
}

// MARK: - List

struct CFWorkersView: View {
    @Environment(\.menuTokens) private var tokens
    @Environment(\.streamBottomInset) private var bottomInset
    @State private var model = CFWorkersModel()
    @State private var selected: CFWorkerScript?
    @State private var showNew = false
    @State private var editAccount = false
    @State private var accountDraft = ""
    @State private var query = ""

    private var shown: [CFWorkerScript] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? model.workers : model.workers.filter { $0.id.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                CFHeader(eyebrow: "CLOUDFLARE · DEVELOPER", title: "Workers")
                accountSection
                workersSection
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24 + bottomInset)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await model.load() }
        .apiKeyGate(.cloudflareWorkers)
        .menuScreenBackground(image: nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selected) { script in
            CFWorkerDetailView(script: script, model: model)
        }
        .sheet(isPresented: $showNew) {
            CFNewWorkerSheet(existing: model.workers.map(\.id)) { name in
                Task {
                    await model.load()
                    selected = model.workers.first { $0.id == name }
                }
            }
        }
        .alert("Cloudflare Account ID", isPresented: $editAccount) {
            TextField("32-character Account ID", text: $accountDraft)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Save") {
                CFWorkersAccount.save(accountDraft)
                Task { await model.load() }
            }
            Button("Use Automatic", role: .destructive) {
                CFWorkersAccount.save(nil)
                Task { await model.load() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Shown on the Workers & Pages overview in the Cloudflare dashboard. Leave it automatic to use your R2 sign-in's account, or the only account the token can see.")
        }
        // Runs again when the token is added in API Manager (the gate then shows this screen).
        .task(id: APIKeyStatusCenter.shared.status(.cloudflareWorkers).isUsable) {
            await APIKeyStatusCenter.shared.start()
            if APIKeyStatusCenter.shared.status(.cloudflareWorkers).isUsable { await model.load() }
        }
    }

    // MARK: Account

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            CFSectionHeader(title: "Account", symbol: "person.crop.square")
            MenuGroupedSection {
                Button {
                    accountDraft = CFWorkersAccount.saved ?? ""
                    editAccount = true
                } label: {
                    CFRow(icon: "number", title: "Account ID",
                          subtitle: accountSubtitle) {
                        Image(systemName: "pencil")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                }
                .buttonStyle(PressableRowStyle())
                MenuRowDivider()
                CFRow(icon: "globe", title: "workers.dev",
                      subtitle: model.subdomain.map { "\($0).workers.dev" }
                        ?? (model.loading ? "Loading…"
                            : model.subdomainUnknown ? "Unknown until the token can read Workers."
                            : "No workers.dev subdomain yet. Pick one in the Cloudflare dashboard."))
            }
        }
    }

    private var accountSubtitle: String {
        guard let id = model.accountID else { return "Automatic: found from the token on first load" }
        let short = id.count > 12 ? "\(id.prefix(6))…\(id.suffix(4))" : id
        return (CFWorkersAccount.saved != nil ? "Custom: " : "From R2 sign-in: ") + short
    }

    // MARK: Workers

    private var workersSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            CFSectionHeader(title: "Workers" + (model.workers.isEmpty ? "" : " · \(model.workers.count)"),
                            symbol: "bolt.horizontal")
            if model.workers.count > 6 {
                TextField("Filter", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tokens.colors.groupBackground))
            }
            MenuGroupedSection {
                if let error = model.error {
                    CFRow(icon: "exclamationmark.triangle", title: "Couldn't load Workers",
                          subtitle: error, subtitleColor: tokens.colors.destructive)
                    MenuRowDivider()
                    switch model.fix {
                    case .useAccount(let id, let name):
                        Button { Task { await model.useAccount(id) } } label: {
                            SettingsRow(icon: "arrow.triangle.swap", title: "Use \(name)",
                                        subtitle: "Switch Workers to the token's account")
                        }
                        .buttonStyle(PressableRowStyle())
                        MenuRowDivider()
                    case .editToken:
                        Link(destination: URL(string: "https://dash.cloudflare.com/profile/api-tokens")!) {
                            SettingsRow(icon: "safari", title: "Open API Tokens",
                                        subtitle: "Add Account › Workers Scripts › Edit to the token")
                        }
                        .buttonStyle(PressableRowStyle())
                        MenuRowDivider()
                        Button { Task { await model.load() } } label: {
                            SettingsRow(icon: "arrow.clockwise", title: "Try Again", subtitle: "After editing the token")
                        }
                        .buttonStyle(PressableRowStyle())
                        MenuRowDivider()
                    case nil:
                        EmptyView()
                    }
                }
                if model.loading && model.workers.isEmpty {
                    CFRow(icon: "hourglass", title: "Loading…", subtitle: nil) { ProgressView() }
                    MenuRowDivider()
                } else if model.workers.isEmpty && model.error == nil && model.loaded {
                    CFRow(icon: "tray", title: "No Workers yet", subtitle: "Create one below.")
                    MenuRowDivider()
                }
                ForEach(shown) { w in
                    Button { selected = w } label: {
                        SettingsRow(icon: "bolt.horizontal", title: w.id, subtitle: subtitle(w))
                    }
                    .buttonStyle(PressableRowStyle())
                    MenuRowDivider()
                }
                Button { showNew = true } label: {
                    SettingsRow(icon: "plus", title: "New Worker", subtitle: "Name, template, KV binding · deploys right away")
                }
                .buttonStyle(PressableRowStyle())
            }
            CFFooter(text: "Free plan: 100 Workers, 100,000 requests a day across all of them. Pull down to refresh.")
        }
    }

    private func subtitle(_ w: CFWorkerScript) -> String {
        var bits: [String] = []
        if let r = CFWorkersModel.relative(w.modifiedDate) { bits.append("Edited \(r)") }
        if let h = w.handlers, !h.isEmpty { bits.append(h.joined(separator: ", ")) }
        return bits.joined(separator: " · ")
    }
}

// MARK: - Detail

struct CFWorkerDetailView: View {
    let script: CFWorkerScript
    let model: CFWorkersModel

    @Environment(\.menuTokens) private var tokens
    @Environment(\.streamBottomInset) private var bottomInset
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var onWorkersDev: Bool?
    @State private var secrets: [CFWorkerSecret] = []
    @State private var secretsError: String?
    @State private var busy = false
    @State private var note: String?
    @State private var confirmDelete = false
    @State private var showSecret = false
    @State private var secretName = ""
    @State private var secretValue = ""
    @State private var secretToDelete: CFWorkerSecret?
    @State private var showUpload = false

    private var url: URL? { model.url(for: script.id) }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                CFHeader(eyebrow: "WORKER", title: script.id)
                if let note {
                    Text(note)
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                        .padding(.horizontal, 6)
                }
                addressSection
                codeSection
                secretsSection
                detailsSection
                deleteSection
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24 + bottomInset)
        }
        .scrollIndicators(.hidden)
        .refreshable { await load() }
        .menuScreenBackground(image: nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(isPresented: $showUpload) {
            CFUploadSiteSheet(script: script, siteURL: onWorkersDev == true ? url : nil) {
                Task { await model.load() }
            }
        }
        .alert("Add or Replace Secret", isPresented: $showSecret) {
            TextField("NAME (e.g. UPLOAD_TOKEN)", text: $secretName)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.characters)
            SecureField("Value", text: $secretValue)
            Button("Save") { saveSecret() }
            Button("Cancel", role: .cancel) { secretValue = "" }
        } message: {
            Text("Sent once to Cloudflare. Grim doesn't keep the value and can't show it again.")
        }
        .confirmationDialog("Delete \(secretToDelete?.name ?? "secret")?",
                            isPresented: Binding(get: { secretToDelete != nil }, set: { if !$0 { secretToDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Secret", role: .destructive) {
                if let s = secretToDelete { deleteSecret(s) }
            }
        } message: {
            Text("The Worker loses access to it right away.")
        }
        .confirmationDialog("Delete \(script.id)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Worker", role: .destructive) { deleteWorker() }
        } message: {
            Text("The Worker, its code and its secrets are removed from Cloudflare. Its workers.dev address stops working. This can't be undone.")
        }
    }

    // MARK: Sections

    private var addressSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            CFSectionHeader(title: "Address", symbol: "link")
            MenuGroupedSection {
                CFRow(icon: "globe", title: "workers.dev",
                      subtitle: url?.absoluteString ?? "No workers.dev subdomain on this account") {
                    if let on = onWorkersDev {
                        Toggle("", isOn: Binding(get: { on }, set: { setWorkersDev($0) }))
                            .labelsHidden()
                            .disabled(busy || url == nil)
                    } else {
                        ProgressView()
                    }
                }
                if let url, onWorkersDev == true {
                    MenuRowDivider()
                    Button { openURL(url) } label: {
                        SettingsRow(icon: "safari", title: "Open", subtitle: url.host ?? "")
                    }
                    .buttonStyle(PressableRowStyle())
                    MenuRowDivider()
                    Button {
                        UIPasteboard.general.string = url.absoluteString
                        flash("Copied the address.")
                    } label: {
                        CFRow(icon: "doc.on.doc", title: "Copy Address", subtitle: nil)
                    }
                    .buttonStyle(PressableRowStyle())
                }
            }
            CFFooter(text: "Off: the Worker only answers on routes or custom domains you set in the dashboard.")
        }
    }

    private var codeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            CFSectionHeader(title: "Code", symbol: "curlybraces")
            MenuGroupedSection {
                NavigationLink {
                    CFWorkerCodeView(script: script)
                } label: {
                    SettingsRow(icon: "pencil.and.list.clipboard", title: "Edit Code",
                                subtitle: "Opens the deployed code · Deploy replaces it live")
                }
                .buttonStyle(PressableRowStyle())
                MenuRowDivider()
                Button { showUpload = true } label: {
                    SettingsRow(icon: "square.and.arrow.up.on.square", title: "Upload Site",
                                subtitle: "index.html, .js, .css or a folder · served as static files")
                }
                .buttonStyle(PressableRowStyle())
            }
            CFFooter(text: "Static files don't count against the 100,000 requests a day. Uploading keeps secrets and KV bindings.")
        }
    }

    private var secretsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            CFSectionHeader(title: "Secrets" + (secrets.isEmpty ? "" : " · \(secrets.count)"), symbol: "lock")
            MenuGroupedSection {
                if let secretsError {
                    CFRow(icon: "exclamationmark.triangle", title: "Couldn't load secrets",
                          subtitle: secretsError, subtitleColor: tokens.colors.destructive)
                    MenuRowDivider()
                }
                ForEach(secrets) { s in
                    CFRow(icon: "key", title: s.name, subtitle: s.type == "secret_text" ? "Secret" : s.type)
                        .contextMenu {
                            Button {
                                secretName = s.name
                                secretValue = ""
                                showSecret = true
                            } label: { Label("Replace Value", systemImage: "arrow.triangle.2.circlepath") }
                            Button(role: .destructive) { secretToDelete = s } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    MenuRowDivider()
                }
                Button {
                    secretName = ""
                    secretValue = ""
                    showSecret = true
                } label: {
                    SettingsRow(icon: "plus", title: "Add or Replace Secret", subtitle: "e.g. UPLOAD_TOKEN for Edge Push")
                }
                .buttonStyle(PressableRowStyle())
                .disabled(busy)
            }
            CFFooter(text: "Only names are shown; Cloudflare never returns a secret's value. Press and hold a secret to replace or delete it.")
        }
    }

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            CFSectionHeader(title: "Details", symbol: "info.circle")
            MenuGroupedSection {
                CFRow(icon: "calendar", title: "Created",
                      subtitle: script.createdDate?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                MenuRowDivider()
                CFRow(icon: "clock.arrow.circlepath", title: "Last Edited",
                      subtitle: script.modifiedDate?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                MenuRowDivider()
                CFRow(icon: "bolt", title: "Handlers",
                      subtitle: (script.handlers ?? []).isEmpty ? "—" : (script.handlers ?? []).joined(separator: ", "))
                MenuRowDivider()
                CFRow(icon: "calendar.badge.checkmark", title: "Compatibility Date",
                      subtitle: script.compatibility_date ?? "—")
                if let usage = script.usage_model, !usage.isEmpty {
                    MenuRowDivider()
                    CFRow(icon: "gauge.with.dots.needle.33percent", title: "Usage Model", subtitle: usage.capitalized)
                }
            }
        }
    }

    private var deleteSection: some View {
        MenuGroupedSection {
            Button(role: .destructive) { confirmDelete = true } label: {
                CFRow(icon: "trash", title: "Delete Worker", subtitle: "Removes it from Cloudflare",
                      subtitleColor: tokens.colors.destructive)
            }
            .buttonStyle(PressableRowStyle())
            .disabled(busy)
        }
    }

    // MARK: Actions

    private func flash(_ text: String) {
        note = text
        Task {
            try? await Task.sleep(for: .seconds(4))
            if note == text { note = nil }
        }
    }

    private func load() async {
        async let dev = try? CFWorkersAPI.shared.isOnWorkersDev(script.id)
        do {
            secrets = try await CFWorkersAPI.shared.secrets(script.id)
            secretsError = nil
        } catch {
            secretsError = CFWorkersModel.message(error)
        }
        onWorkersDev = await dev ?? false
    }

    private func setWorkersDev(_ on: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await CFWorkersAPI.shared.setWorkersDev(script.id, enabled: on)
                onWorkersDev = on
                flash(on ? "Live on workers.dev." : "Removed from workers.dev.")
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                flash(CFWorkersModel.message(error))
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }

    private func saveSecret() {
        let name = secretName.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = secretValue
        secretValue = ""
        guard !name.isEmpty, !value.isEmpty else { flash("Enter a name and a value."); return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await CFWorkersAPI.shared.putSecret(script.id, name: name, value: value)
                flash("Saved \(name).")
                secrets = (try? await CFWorkersAPI.shared.secrets(script.id)) ?? secrets
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                flash(CFWorkersModel.message(error))
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }

    private func deleteSecret(_ s: CFWorkerSecret) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await CFWorkersAPI.shared.deleteSecret(script.id, name: s.name)
                secrets.removeAll { $0.name == s.name }
                flash("Deleted \(s.name).")
            } catch {
                flash(CFWorkersModel.message(error))
            }
        }
    }

    private func deleteWorker() {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await CFWorkersAPI.shared.delete(script.id)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                await model.load()
                dismiss()
            } catch {
                flash(CFWorkersModel.message(error))
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }
}

// MARK: - Code

struct CFWorkerCodeView: View {
    let script: CFWorkerScript

    @Environment(\.menuTokens) private var tokens
    @State private var code: CFWorkerCode?
    @State private var text = ""
    @State private var error: String?
    @State private var deploying = false
    @State private var confirmDeploy = false
    @State private var note: String?

    private var dirty: Bool { code.map { $0.text != text } ?? false }

    var body: some View {
        VStack(spacing: 0) {
            statusBar
            if let code {
                CFCodeEditor(text: $text, editable: code.editable && !deploying)
                    .background(tokens.colors.groupBackground)
            } else if let error {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.title2)
                    Text(error).multilineTextAlignment(.center)
                    Button("Try Again") { Task { await load() } }
                }
                .foregroundColor(tokens.colors.textSecondary)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .menuScreenBackground(image: nil)
        .navigationTitle(script.id)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    confirmDeploy = true
                } label: {
                    if deploying { ProgressView() } else { Text("Deploy").bold() }
                }
                .disabled(!dirty || deploying || !(code?.editable ?? false))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { if let code { text = code.text } } label: {
                        Label("Revert Changes", systemImage: "arrow.uturn.backward")
                    }
                    .disabled(!dirty)
                    Button { UIPasteboard.general.string = text } label: {
                        Label("Copy All", systemImage: "doc.on.doc")
                    }
                    Button { Task { await load() } } label: {
                        Label("Reload From Cloudflare", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("Deploy to \(script.id)?", isPresented: $confirmDeploy, titleVisibility: .visible) {
            Button("Deploy Now") { deploy() }
        } message: {
            Text("The new code is live as soon as it uploads. Bindings, secrets and routes stay as they are.")
        }
        .task { if code == nil { await load() } }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Image(systemName: code?.editable == false ? "lock" : "curlybraces")
            Text(statusText)
                .lineLimit(2)
            Spacer(minLength: 0)
            if dirty { Text("Edited").bold().foregroundColor(tokens.colors.accent) }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundColor(tokens.colors.textSecondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var statusText: String {
        if let note { return note }
        guard let code else { return error == nil ? "Loading code…" : "Not loaded" }
        if !code.editable {
            return "Read only: this Worker has more files (\(code.otherParts.joined(separator: ", "))). Deploying one file would drop them."
        }
        let size = ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file)
        return "\(code.fileName) · \(code.isModule ? "ES module" : "Service worker") · \(size)"
    }

    private func load() async {
        error = nil
        do {
            let c = try await CFWorkersAPI.shared.code(script.id, hasModules: script.has_modules)
            code = c
            text = c.text
        } catch {
            self.error = CFWorkersModel.message(error)
        }
    }

    private func deploy() {
        guard var c = code else { return }
        c.text = text
        deploying = true
        Task {
            defer { deploying = false }
            do {
                try await CFWorkersAPI.shared.replaceCode(script.id, code: c)
                code = c
                note = "Deployed. Live now."
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                note = CFWorkersModel.message(error)
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            try? await Task.sleep(for: .seconds(5))
            note = nil
        }
    }
}

/// UITextView for code: monospaced, no smart quotes / dashes / autocorrect (they would break JavaScript),
/// with a keyboard bar for Tab and Done.
struct CFCodeEditor: UIViewRepresentable {
    @Binding var text: String
    var editable: Bool

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        tv.backgroundColor = .clear
        tv.textColor = .white
        tv.keyboardAppearance = .dark
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.spellCheckingType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        tv.alwaysBounceVertical = true
        tv.keyboardDismissMode = .interactive
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 40, right: 10)

        let bar = UIToolbar()
        bar.sizeToFit()
        bar.items = [
            UIBarButtonItem(title: "Tab", style: .plain, target: context.coordinator, action: #selector(Coordinator.tab)),
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(barButtonSystemItem: .done, target: context.coordinator, action: #selector(Coordinator.done)),
        ]
        tv.inputAccessoryView = bar
        context.coordinator.textView = tv
        tv.text = text
        tv.isEditable = editable
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.parent = self
        if tv.text != text { tv.text = text }
        tv.isEditable = editable
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CFCodeEditor
        weak var textView: UITextView?
        init(_ parent: CFCodeEditor) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) { parent.text = textView.text }

        @objc func tab() { textView?.insertText("  ") }
        @objc func done() { textView?.resignFirstResponder() }
    }
}

// MARK: - New Worker

struct CFNewWorkerSheet: View {
    let existing: [String]
    let onCreated: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuTokens) private var tokens

    private enum Template: String, CaseIterable, Identifiable {
        case hello = "Hello World", json = "JSON API", kv = "KV Reader", empty = "Empty"
        var id: String { rawValue }
        func code(binding: String) -> String {
            switch self {
            case .hello:
                return """
                export default {
                  async fetch(request, env, ctx) {
                    return new Response("Hello from Grim!");
                  },
                };
                """
            case .json:
                return """
                export default {
                  async fetch(request, env, ctx) {
                    const url = new URL(request.url);
                    return Response.json({ ok: true, path: url.pathname, time: new Date().toISOString() });
                  },
                };
                """
            case .kv:
                return """
                export default {
                  async fetch(request, env, ctx) {
                    const key = new URL(request.url).pathname.slice(1);
                    if (!key) return new Response("Add a key to the path", { status: 400 });
                    const value = await env.\(binding).get(key);
                    return value === null ? new Response("Not found", { status: 404 }) : new Response(value);
                  },
                };
                """
            case .empty:
                return """
                export default {
                  async fetch(request, env, ctx) {
                    return new Response("OK");
                  },
                };
                """
            }
        }
    }

    @State private var name = ""
    @State private var template: Template = .hello
    @State private var workersDev = true
    @State private var bindKV = false
    @State private var binding = "KV"
    @State private var namespaces: [CFKVNamespace] = []
    @State private var namespaceID = ""
    @State private var kvError: String?
    @State private var loadingKV = false
    @State private var deploying = false
    @State private var error: String?

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private var nameProblem: String? {
        if cleanName.isEmpty { return nil }
        if !CFWorkersAPI.isValidName(cleanName) { return CFWorkersError.badName.errorDescription }
        if existing.contains(cleanName) { return CFWorkersError.exists(cleanName).errorDescription }
        return nil
    }
    private var bindingOK: Bool {
        binding.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil
    }
    private var canDeploy: Bool {
        !cleanName.isEmpty && nameProblem == nil && !deploying
            && (!bindKV || (!namespaceID.isEmpty && bindingOK))
            && (template != .kv || bindKV)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("my-worker", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                    if let nameProblem {
                        Text(nameProblem).font(.footnote).foregroundColor(tokens.colors.destructive)
                    }
                } header: {
                    Text("Name")
                } footer: {
                    Text("Lowercase letters, numbers and dashes. It becomes part of the address.")
                }

                Section("Template") {
                    Picker("Template", selection: $template) {
                        ForEach(Template.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Text(template.code(binding: binding))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                }

                Section {
                    Toggle("Bind a KV Namespace", isOn: $bindKV.animation())
                    if bindKV {
                        if loadingKV {
                            HStack { ProgressView(); Text("Loading namespaces…").foregroundColor(.secondary) }
                        } else if let kvError {
                            Text(kvError).font(.footnote).foregroundColor(tokens.colors.destructive)
                        } else {
                            Picker("Namespace", selection: $namespaceID) {
                                Text("Choose…").tag("")
                                ForEach(namespaces) { Text($0.title).tag($0.id) }
                            }
                        }
                        TextField("Variable name", text: $binding)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                    }
                } header: {
                    Text("Storage")
                } footer: {
                    Text(template == .kv && !bindKV
                         ? "The KV Reader template needs a KV binding."
                         : "Read in code as env.\(binding.isEmpty ? "KV" : binding). Needs Workers KV Storage access on the token.")
                }

                Section {
                    Toggle("Enable workers.dev Address", isOn: $workersDev)
                } footer: {
                    Text("Off: the Worker only answers on routes or custom domains you add in the dashboard.")
                }

                if let error {
                    Section { Text(error).foregroundColor(tokens.colors.destructive) }
                }
            }
            .navigationTitle("New Worker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button { deploy() } label: {
                        if deploying { ProgressView() } else { Text("Deploy").bold() }
                    }
                    .disabled(!canDeploy)
                }
            }
            .onChange(of: bindKV) { _, on in if on && namespaces.isEmpty { Task { await loadKV() } } }
            .interactiveDismissDisabled(deploying)
        }
        .preferredColorScheme(.dark)
    }

    private func loadKV() async {
        loadingKV = true
        defer { loadingKV = false }
        do {
            namespaces = try await CFWorkersAPI.shared.kvNamespaces()
            kvError = namespaces.isEmpty ? "No KV namespaces on this account yet." : nil
        } catch {
            kvError = CFWorkersModel.message(error)
        }
    }

    private func deploy() {
        let n = cleanName
        let kv = bindKV ? (binding: binding, namespaceID: namespaceID) : nil
        let code = template.code(binding: binding)
        let enable = workersDev
        deploying = true
        error = nil
        Task {
            defer { deploying = false }
            do {
                try await CFWorkersAPI.shared.create(n, code: code, kv: kv, existing: existing)
                if enable { try? await CFWorkersAPI.shared.setWorkersDev(n, enabled: true) }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onCreated(n)
                dismiss()
            } catch {
                self.error = CFWorkersModel.message(error)
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }
}
