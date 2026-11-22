//
//  APIProviderDetailView.swift
//  Grim · API Keys
//
//  One provider: masked key (reveal needs Face ID / passcode, hides after 30 s, blurs while the
//  screen is recorded), copy (local-only, 60 s), local override edit / clear, Test key, Used by.
//

import SwiftUI
import LocalAuthentication

struct APIProviderDetailView: View {
    let id: APIProviderID

    @Environment(\.menuTokens) private var tokens
    @Environment(\.streamBottomInset) private var bottomInset
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var accent = AccentThemeManager.shared

    @State private var detail = APIKeyDetail()
    @State private var revealed: String?
    @State private var hideTask: Task<Void, Never>?
    @State private var isCaptured = false
    @State private var showEditor = false
    @State private var draft = ""
    @State private var testing = false
    @State private var testResult: APIKeyValidationResult?
    @State private var confirmCostlyTest = false
    @State private var confirmClear = false
    @State private var toast: String?
    @State private var errorText: String?

    private var provider: APIProvider? { APIProviderRegistry.provider(id) }
    private var name: String { provider?.displayName ?? id.rawValue }
    private var isExternal: Bool { provider?.isKeyed == false }
    private var liveStatus: APIKeyStatus { APIKeyStatusCenter.shared.status(id) }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                header
                if isExternal { externalSection } else { keySection; actionsSection }
                usedBySection
                aboutSection
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24 + bottomInset)
        }
        .scrollIndicators(.hidden)
        .menuScreenBackground(image: nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .onChange(of: liveStatus) { _, _ in Task { await reload() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { hide() } }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            isCaptured = Self.screenIsCaptured
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            hide()
        }
        .onAppear { isCaptured = Self.screenIsCaptured }
        .onDisappear { hide() }
        .sheet(isPresented: $showEditor, onDismiss: { draft = "" }) { editor }
        .confirmationDialog("Test \(name) key?", isPresented: $confirmCostlyTest, titleVisibility: .visible) {
            Button("Run Test") { runTest() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if case .costly(let cost) = provider?.validation { Text(cost) }
        }
        .confirmationDialog("Clear local override?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { setOverride(nil) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(detail.hasSynced ? "The synced key from R2 is used again." : "No synced key exists, so \(name) will be missing.")
        }
        .alert(name, isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorText ?? "") }
        .overlay(alignment: .bottom) { toastView }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("API KEY · \(name.uppercased())")
                .font(tokens.typography.eyebrow)
                .tracking(tokens.typography.eyebrowTracking)
                .foregroundStyle(LinearGradient(colors: tokens.colors.eyebrowGradient,
                                                startPoint: .leading, endPoint: .trailing))
            Text(name)
                .font(tokens.typography.largeTitle)
                .foregroundColor(tokens.colors.textPrimary)
        }
        .padding(.top, 4)
    }

    private func sectionTitle(_ s: String) -> some View { Text(s).menuSectionHeaderStyle() }

    // MARK: Key

    private var masked: String {
        guard let n = detail.length else { return "No key" }
        return "••••••••  ·  \(n) characters"
    }

    private var sourceText: String {
        switch detail.source {
        case .override?:
            if let d = detail.overrideUpdatedAt { return "Local override on this device · \(APIKeyStatusCenter.relative(d))" }
            return "Local override on this device"
        case .synced?:
            var s = "From keys.json on R2"
            if let d = detail.syncedUpdatedAt { s += " · updated \(APIKeyStatusCenter.relative(d))" }
            if let e = detail.syncedExpiresAt { s += " · expires \(e.formatted(date: .abbreviated, time: .omitted))" }
            return s
        case .legacy?:
            return "Old copy from Search Settings (migrating)"
        case nil:
            if detail.syncedDisabled { return "Disabled in keys.json" }
            return "Not set. Add an override, or publish it in keys.json."
        }
    }

    private var keySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Key")
            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 10) {
                    Text(revealed ?? masked)
                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                        .foregroundColor(tokens.colors.textPrimary)
                        .textSelection(.disabled)
                        .lineLimit(revealed == nil ? 1 : nil)
                        .privacySensitive()
                        .blur(radius: revealed != nil && isCaptured ? 14 : 0)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(revealed == nil ? "Key hidden, \(detail.length ?? 0) characters" : "Key shown")
                    HStack(spacing: 10) {
                        pill(revealed == nil ? "Reveal" : "Hide", revealed == nil ? "eye" : "eye.slash") {
                            if revealed == nil { reveal() } else { hide() }
                        }
                        .disabled(detail.length == nil)
                        pill("Copy", "doc.on.doc") { copy() }
                            .disabled(detail.length == nil)
                        Spacer(minLength: 0)
                    }
                    if revealed != nil, isCaptured {
                        Text("Hidden while the screen is being recorded or mirrored.")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.destructive)
                    }
                }
                .padding(.vertical, tokens.spacing.rowVerticalPadding)
                .padding(.horizontal, tokens.spacing.rowHorizontalPadding)

                MenuRowDivider()

                APIInfoRow(icon: "info.circle", title: detail.status.label, subtitle: sourceText,
                           subtitleColor: detail.status.needsAttention ? tokens.colors.destructive : nil)
            }
        }
    }

    // MARK: Actions

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Actions")
            MenuGroupedSection {
                Button { draft = ""; showEditor = true } label: {
                    SettingsRow(icon: "pencil", title: detail.hasOverride ? "Edit Local Override" : "Add Local Override",
                                subtitle: "Used on this device instead of the synced key")
                }
                .buttonStyle(PressableRowStyle())

                if detail.hasOverride {
                    MenuRowDivider()
                    Button { confirmClear = true } label: {
                        SettingsRow(icon: "arrow.uturn.backward", title: "Clear Local Override",
                                    subtitle: detail.hasSynced ? "Go back to the synced key" : "No synced key to fall back to")
                    }
                    .buttonStyle(PressableRowStyle())
                }

                MenuRowDivider()
                testRow
            }
        }
    }

    private var testRow: some View {
        Button {
            switch provider?.validation {
            case .costly?: confirmCostlyTest = true
            default: runTest()
            }
        } label: {
            HStack(spacing: 12) {
                SettingsIconBadge(icon: "checkmark.seal")
                VStack(alignment: .leading, spacing: 1) {
                    Text("Test Key")
                        .font(tokens.typography.title)
                        .foregroundColor(tokens.colors.textPrimary)
                    Text(testSubtitle)
                        .font(tokens.typography.subtitle)
                        .foregroundColor(testColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                if testing { ProgressView() }
            }
            .padding(.vertical, tokens.spacing.rowVerticalPadding)
            .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableRowStyle())
        .disabled(testing || (!isExternal && detail.length == nil))
    }

    private var testSubtitle: String {
        if let testResult { return testResult.label }
        switch provider?.validation {
        case .unavailable(let why)?: return why
        case .costly(let cost)?: return cost
        default: return "Checks the key with \(name)"
        }
    }

    private var testColor: Color {
        switch testResult {
        case .valid?: return accent.current.soft
        case .invalid?: return tokens.colors.destructive
        default: return tokens.colors.textSecondary
        }
    }

    // MARK: External (R2 sign-in)

    private var externalSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Status")
            MenuGroupedSection {
                APIInfoRow(icon: "person.badge.key", title: liveStatus.label, subtitle: externalNote)
                MenuRowDivider()
                testRow
            }
        }
    }

    private var externalNote: String {
        if case .external(let why)? = provider?.management { return why }
        return ""
    }

    // MARK: Used by / About

    private var usedBySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Used By")
            MenuGroupedSection {
                let consumers = provider?.consumers ?? []
                ForEach(Array(consumers.enumerated()), id: \.offset) { i, c in
                    APIInfoRow(icon: c.kind == .service ? "gearshape.2" : "rectangle.on.rectangle",
                               title: c.name, subtitle: "\(c.file) · \(c.kind.rawValue)")
                    if i < consumers.count - 1 { MenuRowDivider() }
                }
            }
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("About")
            MenuGroupedSection {
                APIInfoRow(icon: "questionmark.circle", title: "Getting a key", subtitle: provider?.howToGet ?? "")
                if let url = provider?.docsURL {
                    MenuRowDivider()
                    Link(destination: url) {
                        SettingsRow(icon: "safari", title: "Open \(name) Dashboard", subtitle: url.host ?? url.absoluteString)
                    }
                    .buttonStyle(PressableRowStyle())
                }
                if let note = detail.syncedNote, !note.isEmpty {
                    MenuRowDivider()
                    APIInfoRow(icon: "note.text", title: "Note from keys.json", subtitle: note)
                }
            }
        }
    }

    // MARK: Editor

    private var editor: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Paste the \(name) key", text: $draft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                        .privacySensitive()
                } footer: {
                    Text("Stored in this device's Keychain only. It wins over the synced key until you clear it. To share it with other devices, use Publish Keys to R2.")
                }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { showEditor = false } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") { setOverride(draft); showEditor = false }
                        .fontWeight(.semibold)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
        .preferredColorScheme(.dark)
    }

    // MARK: Pieces

    private func pill(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Capsule().fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var toastView: some View {
        if let toast {
            Text(toast)
                .font(tokens.typography.subtitle.weight(.semibold))
                .foregroundColor(tokens.colors.textPrimary)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Capsule().fill(tokens.colors.groupBackground))
                .overlay(Capsule().strokeBorder(tokens.colors.divider, lineWidth: 0.5))
                .padding(.bottom, 24 + bottomInset)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func flash(_ text: String) {
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { toast = nil }
        }
    }

    private static var screenIsCaptured: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.contains { $0.screen.isCaptured }
    }

    // MARK: Logic

    private func reload() async {
        detail = await APIKeyResolver.shared.detail(for: id)
    }

    private func authenticate() async -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = "Use Passcode"
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                    localizedReason: "Show the \(name) API key")
        } catch let e as LAError where e.code == .passcodeNotSet {
            errorText = "Set a device passcode to reveal or copy keys."
            return false
        } catch {
            return false
        }
    }

    private func reveal() {
        Task {
            guard await authenticate() else { return }
            revealed = await APIKeyResolver.shared.reveal(id)
            hideTask?.cancel()
            hideTask = Task {
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled { revealed = nil }
            }
        }
    }

    private func hide() {
        hideTask?.cancel()
        hideTask = nil
        revealed = nil
    }

    private func copy() {
        Task {
            if revealed == nil { guard await authenticate() else { return } }
            guard let value = await APIKeyResolver.shared.reveal(id) else { return }
            GSecureClipboard.copy(value)
            flash("Copied · clears in 60 s · this device only")
        }
    }

    private func setOverride(_ value: String?) {
        Task {
            do {
                try await APIKeyResolver.shared.setOverride(id, value: value)
                hide()
                testResult = nil
                await reload()
                flash(value == nil ? "Override cleared" : "Override saved")
            } catch {
                errorText = APIKeySync.describe(error)
            }
            draft = ""
        }
    }

    private func runTest() {
        testing = true
        testResult = nil
        Task {
            defer { testing = false }
            let key = await APIKeyResolver.shared.key(for: id)
            let result = await APIKeyValidator.validate(id, key: key)
            testResult = result
            switch result {
            case .valid: await APIKeyResolver.shared.markValid(id)
            case .invalid(let code): await APIKeyResolver.shared.markInvalid(id, status: code)
            case .unknown: break
            }
            await reload()
        }
    }
}
