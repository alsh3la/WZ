//
//  PasswordViews.swift
//  Grim
//
//  Password Manager UI pieces (dark style, same look as PasswordManagerView):
//  • PMStyle + small components (tiles, chips, score ring, banners, flow layout)
//  • pmPrivacyShield()     – hides the screen whenever the app isn't active
//  • PasswordEditorSheet   – add / edit a login
//  • PMGeneratorPanel      – random password and passphrase generator
//  • PMTOTPSetupView, PMTOTPCodeView – authenticator (2FA) codes
//  • PMRecoveryCodesView   – 2FA backup codes, mark as used
//  • PMPasswordHistoryView – earlier passwords of a login
//  • PMTagEditor           – custom tags
//

import SwiftUI
import UIKit
import PhotosUI

// MARK: - Style

enum PMStyle {
    static let card = Color.white.opacity(0.06)
    static let tile = Color(red: 0.09, green: 0.16, blue: 0.30)
    static let toast = Color(red: 0.16, green: 0.16, blue: 0.18)
    static let secondary = Color.white.opacity(0.5)
}

extension View {
    /// Form / List background used by every Password Manager sheet.
    func pmFormStyle() -> some View {
        scrollContentBackground(.hidden)
            .background { AppHeaderTheme.backgroundView() }
    }

    /// Covers the view with a lock screen whenever the app is not active, so the app
    /// switcher snapshot and screen-sharing previews never show passwords.
    func pmPrivacyShield() -> some View {
        modifier(PMPrivacyShield())
    }
}

private struct PMPrivacyShield: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var settings = PasswordSettings.shared

    func body(content: Content) -> some View {
        content.overlay {
            if settings.privacyShield && scenePhase != .active {
                ZStack {
                    Color.black
                    VStack(spacing: 14) {
                        PMIconTile(side: 64, symbol: "lock.shield.fill")
                        Text("Passwords hidden")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundColor(.white.opacity(0.6))
                    }
                }
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
    }
}

struct PMCircleLabel: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 34, height: 34)
            .background(Circle().fill(Color.white.opacity(0.12)))
    }
}

struct PMCircleButton: View {
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { PMCircleLabel(symbol: symbol) }
            .buttonStyle(.plain)
    }
}

struct PMCapsuleLabel: View {
    let title: String
    let fill: Color

    var body: some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .foregroundColor(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Capsule().fill(fill))
    }
}

struct PMIconTile: View {
    let side: CGFloat
    let symbol: String

    var body: some View {
        RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)
            .fill(PMStyle.tile)
            .frame(width: side, height: side)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: side * 0.42, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(colors: AppHeaderTheme.eyebrowGradient, startPoint: .top, endPoint: .bottom)
                    )
            )
    }
}

/// Letter tile tinted by the login's category.
struct PMEntryTile: View {
    let initial: String
    let category: PasswordCategory
    var side: CGFloat = 46

    var body: some View {
        RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)
            .fill(PMStyle.tile)
            .overlay(
                RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)
                    .fill(category.color.opacity(0.16))
            )
            .frame(width: side, height: side)
            .overlay(
                Text(initial)
                    .font(.system(size: side * 0.43, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
            )
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: category.symbol)
                    .font(.system(size: side * 0.19, weight: .bold))
                    .foregroundColor(category.color)
                    .padding(side * 0.09)
            }
    }
}

struct PMChip: View {
    let title: String
    let symbol: String?
    let count: Int
    let tint: Color
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(selected ? .black : tint)
                }
                Text(title)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                Text("\(count)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .opacity(0.55)
            }
            .foregroundColor(selected ? .black : .white)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }
}

struct PMScoreRing: View {
    let score: Int
    let color: Color
    var size: CGFloat = 50
    var lineWidth: CGFloat = 5

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.1), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(max(0, min(score, 100))) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(score)")
                .font(.system(size: size * 0.32, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.4), value: score)
    }
}

struct PMBanner: View {
    let text: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(tint)
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundColor(.white.opacity(0.85))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(tint.opacity(0.14)))
    }
}

struct PMStrengthMeter: View {
    let strength: PasswordStrength

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule().fill(strength.color)
                            .frame(width: geo.size.width * strength.fraction)
                    }
                }
                .frame(height: 6)
                Text(strength.label)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(strength.color)
            }
            Text("About \(Int(strength.bits)) bits · cracked \(strength.crackTime) offline")
                .font(.caption2)
                .foregroundColor(.white.opacity(0.45))
            ForEach(Array(strength.warnings.prefix(2)), id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.circle")
                    .font(.caption2)
                    .foregroundColor(.orange.opacity(0.9))
            }
        }
        .animation(.easeOut(duration: 0.2), value: strength.fraction)
    }
}

/// Wraps its children onto new lines, for tag chips.
struct PMFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Editor

struct PasswordEditorSheet: View {
    let isNew: Bool
    let onSave: (PasswordEntry) -> Void
    let onDelete: () -> Void
    let onCopy: (String, String) -> Void

    @ObservedObject private var store = PasswordStore.shared
    @ObservedObject private var capture = PMScreenCapture.shared
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PasswordEntry
    @State private var reveal: Bool
    @State private var revealTask: Task<Void, Never>?
    @State private var confirmDelete = false
    @State private var confirmDiscard = false
    private let original: PasswordEntry

    init(entry: PasswordEntry,
         isNew: Bool,
         onSave: @escaping (PasswordEntry) -> Void,
         onDelete: @escaping () -> Void,
         onCopy: @escaping (String, String) -> Void) {
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCopy = onCopy
        self.original = entry
        _draft = State(initialValue: entry)
        _reveal = State(initialValue: isNew)
    }

    private var hasChanges: Bool { draft != original }

    private var canSave: Bool {
        let hasName = !draft.title.trimmingCharacters(in: .whitespaces).isEmpty
            || !draft.website.trimmingCharacters(in: .whitespaces).isEmpty
        return store.isUnlocked && hasName && !draft.password.isEmpty
    }

    private var showPlain: Bool { reveal && !capture.isCaptured }

    private var strength: PasswordStrength? {
        draft.password.isEmpty ? nil
            : PasswordStrength.evaluate(draft.password, userInputs: [draft.username, draft.title, draft.website])
    }

    private var reuseCount: Int { store.reuseCount(of: draft.password, excluding: draft.id) }

    private var duplicateCount: Int {
        guard let host = PasswordAutofill.normalizedHost(draft.website) else { return 0 }
        let user = draft.username.trimmingCharacters(in: .whitespaces).lowercased()
        return store.entries.filter {
            $0.id != draft.id && PasswordAutofill.normalizedHost($0.website) == host && $0.username.lowercased() == user
        }.count
    }

    private var isInsecure: Bool {
        draft.website.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://")
    }

    var body: some View {
        NavigationStack {
            Form {
                loginSection
                passwordSection
                twoFactorSection
                organizeSection

                Section("Notes") {
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...8)
                }
                .listRowBackground(PMStyle.card)

                if !draft.passwordHistory.isEmpty {
                    Section {
                        NavigationLink {
                            PMPasswordHistoryView(history: $draft.passwordHistory, onCopy: onCopy)
                        } label: {
                            HStack {
                                Label("Password History", systemImage: "clock.arrow.circlepath")
                                Spacer()
                                Text("\(draft.passwordHistory.count)")
                                    .foregroundColor(.white.opacity(0.5))
                            }
                        }
                    }
                    .listRowBackground(PMStyle.card)
                }

                if !isNew {
                    infoSection
                    Section {
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label("Delete Password", systemImage: "trash")
                        }
                    }
                    .listRowBackground(PMStyle.card)
                }
            }
            .pmFormStyle()
            .navigationTitle(isNew ? "New Password" : "Edit Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges { confirmDiscard = true } else { dismiss() }
                    }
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
            } message: {
                Text("It stays in Recently Deleted for \(PasswordStore.trashRetentionDays) days.")
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
        }
        .tint(.white)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(hasChanges)
        .pmPrivacyShield()
        // Auto-lock or leaving the app closes the editor (its changes can't be saved then).
        .onChange(of: store.isUnlocked) { _, unlocked in
            if !unlocked { dismiss() }
        }
        .onDisappear { revealTask?.cancel() }
    }

    // MARK: Sections

    private var loginSection: some View {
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
                    .keyboardType(.emailAddress)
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
            VStack(alignment: .leading, spacing: 6) {
                if isInsecure {
                    Label("This address uses http://. The browser only fills logins on HTTPS pages.",
                          systemImage: "lock.open.fill")
                        .foregroundColor(.orange)
                }
                if duplicateCount > 0 {
                    Label("You already have \(duplicateCount == 1 ? "a login" : "\(duplicateCount) logins") for this site with this username.",
                          systemImage: "square.on.square")
                        .foregroundColor(Color(red: 0.62, green: 0.50, blue: 1.0))
                }
                Text("Turn on Two-step login for sites that ask for the username first and the password on the next screen. The browser then offers to fill each screen in turn.")
            }
        }
        .listRowBackground(PMStyle.card)
    }

    private var passwordSection: some View {
        Section {
            HStack(spacing: 12) {
                Group {
                    if showPlain {
                        TextField("Password", text: $draft.password)
                    } else {
                        SecureField("Password", text: $draft.password)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))

                Button { toggleReveal() } label: {
                    Image(systemName: showPlain ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .disabled(capture.isCaptured)

                if !draft.password.isEmpty {
                    Button { onCopy(draft.password, "Password") } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                }
            }

            if let s = strength {
                PMStrengthMeter(strength: s)
            }

            if reuseCount > 0 {
                Label("Also used for \(reuseCount) other login\(reuseCount == 1 ? "" : "s"). Use a different password for each site.",
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.footnote)
                    .foregroundColor(.yellow)
            }

            Button {
                draft.password = PMGeneratorPrefs.generate()
                revealTemporarily()
            } label: {
                Label("Generate Strong Password", systemImage: "wand.and.stars")
            }
            .buttonStyle(.borderless)

            NavigationLink {
                PMGeneratorPanel(onUse: { value in
                    draft.password = value
                    revealTemporarily()
                })
                .navigationTitle("Generator")
            } label: {
                Label("Generator Options", systemImage: "slider.horizontal.3")
            }
        } header: {
            Text("Password")
        } footer: {
            if capture.isCaptured {
                Text("The screen is being recorded or mirrored, so the password stays hidden.")
            }
        }
        .listRowBackground(PMStyle.card)
    }

    private var twoFactorSection: some View {
        Section {
            if let totp = draft.totp {
                PMTOTPCodeView(config: totp, masked: capture.isCaptured) { onCopy($0, "Code") }
                NavigationLink {
                    PMTOTPSetupView(totp: $draft.totp, issuer: draft.displayTitle, account: draft.username)
                } label: {
                    Label("Change Setup Key", systemImage: "key.viewfinder")
                }
                Button(role: .destructive) { draft.totp = nil } label: {
                    Label("Remove Authenticator", systemImage: "minus.circle")
                }
                .buttonStyle(.borderless)
            } else {
                NavigationLink {
                    PMTOTPSetupView(totp: $draft.totp, issuer: draft.displayTitle, account: draft.username)
                } label: {
                    Label("Set Up Authenticator Code", systemImage: "clock.badge.checkmark")
                }
            }
            NavigationLink {
                PMRecoveryCodesView(codes: $draft.recoveryCodes, onCopy: onCopy)
            } label: {
                HStack {
                    Label("Backup Codes", systemImage: "list.number")
                    Spacer()
                    if !draft.recoveryCodes.isEmpty {
                        Text("\(draft.unusedRecoveryCodes) of \(draft.recoveryCodes.count) left")
                            .foregroundColor(draft.unusedRecoveryCodes <= 2 ? .yellow : .white.opacity(0.5))
                    }
                }
            }
        } header: {
            Text("Two-Factor")
        } footer: {
            Text("Authenticator codes are made on this device, like an authenticator app. Backup codes are the one-time recovery codes a site gives you when you turn on 2FA.")
        }
        .listRowBackground(PMStyle.card)
    }

    private var organizeSection: some View {
        let detected = SmartCategorizer.detect(website: draft.website, title: draft.title)
        return Section {
            Picker(selection: $draft.category) {
                Text("Automatic (\(detected.title))").tag(PasswordCategory?.none)
                ForEach(PasswordCategory.allCases) { c in
                    Label(c.title, systemImage: c.symbol).tag(PasswordCategory?.some(c))
                }
            } label: {
                Label("Category", systemImage: (draft.category ?? detected).symbol)
            }
            Toggle(isOn: $draft.isFavorite) {
                Label("Favorite", systemImage: "star")
            }
            PMTagEditor(tags: $draft.tags, suggestions: store.allTags)
        } header: {
            Text("Organize")
        }
        .listRowBackground(PMStyle.card)
    }

    private var infoSection: some View {
        Section("Info") {
            LabeledContent("Created", value: draft.createdAt.formatted(date: .abbreviated, time: .shortened))
            LabeledContent("Edited", value: draft.updatedAt.formatted(date: .abbreviated, time: .shortened))
            if let changed = draft.passwordChangedAt {
                LabeledContent("Password changed", value: changed.formatted(date: .abbreviated, time: .omitted))
            }
            if let used = draft.lastUsedAt {
                LabeledContent("Last filled", value: used.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .foregroundColor(.white)
        .listRowBackground(PMStyle.card)
    }

    // MARK: Actions

    private func toggleReveal() {
        if reveal {
            reveal = false
            revealTask?.cancel()
        } else {
            revealTemporarily()
        }
    }

    /// Shows the password, then hides it again after 30 seconds (except while adding a new one).
    private func revealTemporarily() {
        reveal = true
        revealTask?.cancel()
        guard !isNew else { return }
        revealTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            reveal = false
        }
    }

    private func save() {
        var entry = draft
        entry.title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.website = entry.website.trimmingCharacters(in: .whitespacesAndNewlines)
        // A pasted username often carries a trailing space or newline, and then the login fails.
        entry.username = entry.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if entry.title.isEmpty { entry.title = PasswordAutofill.normalizedHost(entry.website) ?? entry.website }
        entry.tags = PMTags.normalized(entry.tags)
        entry.updatedAt = Date()
        onSave(entry)
        dismiss()
    }
}

// MARK: - Tags

struct PMTagEditor: View {
    @Binding var tags: [String]
    let suggestions: [String]
    @State private var newTag = ""

    private var unusedSuggestions: [String] {
        suggestions.filter { !PMTags.contains(tags, $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !tags.isEmpty {
                PMFlowLayout(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        Button { tags.removeAll { $0 == tag } } label: {
                            HStack(spacing: 4) {
                                Text("#" + tag)
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            }
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(Capsule().fill(Color.white.opacity(0.12)))
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            HStack {
                Image(systemName: "tag")
                    .foregroundColor(.white.opacity(0.5))
                TextField("Add a tag", text: $newTag)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(add)
                if !newTag.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Add", action: add)
                        .buttonStyle(.borderless)
                }
            }
            if !unusedSuggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(unusedSuggestions.prefix(12), id: \.self) { tag in
                            Button { tags = PMTags.normalized(tags + [tag]) } label: {
                                Text("+ " + tag)
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .foregroundColor(.white.opacity(0.7))
                                    .padding(.horizontal, 9)
                                    .frame(height: 24)
                                    .background(Capsule().stroke(Color.white.opacity(0.2)))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func add() {
        tags = PMTags.normalized(tags + [newTag])
        newTag = ""
    }
}

// MARK: - Generator

/// Saved generator choices, shared by the editor's quick button and the generator screen.
enum PMGeneratorPrefs {
    static let modeKey = "pm.gen.mode", lengthKey = "pm.gen.length", upperKey = "pm.gen.upper"
    static let lowerKey = "pm.gen.lower", digitsKey = "pm.gen.digits", symbolsKey = "pm.gen.symbols"
    static let ambiguousKey = "pm.gen.ambiguous", wordsKey = "pm.gen.words", separatorKey = "pm.gen.separator"
    static let capitalizeKey = "pm.gen.capitalize", numberKey = "pm.gen.number"

    static func generate() -> String {
        let d = UserDefaults.standard
        func bool(_ key: String) -> Bool { d.object(forKey: key) as? Bool ?? true }
        if d.string(forKey: modeKey) == "passphrase" {
            return PasswordGenerator.passphrase(words: d.object(forKey: wordsKey) as? Int ?? 6,
                                                separator: d.string(forKey: separatorKey) ?? "-",
                                                capitalize: bool(capitalizeKey),
                                                includeNumber: bool(numberKey))
        }
        return PasswordGenerator.make(PasswordGenerator.Options(
            length: d.object(forKey: lengthKey) as? Int ?? 20,
            uppercase: bool(upperKey), lowercase: bool(lowerKey), digits: bool(digitsKey),
            symbols: bool(symbolsKey), avoidAmbiguous: bool(ambiguousKey)))
    }
}

struct PMGeneratorPanel: View {
    var onUse: ((String) -> Void)? = nil

    @ObservedObject private var capture = PMScreenCapture.shared
    @Environment(\.dismiss) private var dismiss

    @AppStorage(PMGeneratorPrefs.modeKey) private var mode = "random"
    @AppStorage(PMGeneratorPrefs.lengthKey) private var length = 20
    @AppStorage(PMGeneratorPrefs.upperKey) private var upper = true
    @AppStorage(PMGeneratorPrefs.lowerKey) private var lower = true
    @AppStorage(PMGeneratorPrefs.digitsKey) private var digits = true
    @AppStorage(PMGeneratorPrefs.symbolsKey) private var symbols = true
    @AppStorage(PMGeneratorPrefs.ambiguousKey) private var avoidAmbiguous = true
    @AppStorage(PMGeneratorPrefs.wordsKey) private var words = 6
    @AppStorage(PMGeneratorPrefs.separatorKey) private var separator = "-"
    @AppStorage(PMGeneratorPrefs.capitalizeKey) private var capitalize = true
    @AppStorage(PMGeneratorPrefs.numberKey) private var includeNumber = true

    @State private var value = ""

    private var optionsKey: String {
        "\(mode)|\(length)|\(upper)|\(lower)|\(digits)|\(symbols)|\(avoidAmbiguous)|\(words)|\(separator)|\(capitalize)|\(includeNumber)"
    }

    private var bits: Double {
        if mode == "passphrase" { return PasswordGenerator.passphraseBits(words: words, includeNumber: includeNumber) }
        return PasswordStrength.evaluate(value).bits
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(capture.isCaptured ? String(repeating: "•", count: min(value.count, 24)) : value)
                        .font(.system(size: 20, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .contentTransition(.opacity)
                    Text("About \(Int(bits)) bits of entropy")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                }
                .padding(.vertical, 4)
                HStack(spacing: 18) {
                    Button { regenerate() } label: { Label("Regenerate", systemImage: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                    Spacer()
                    Button {
                        SecureClipboard.copy(value)
                    } label: { Label("Copy", systemImage: "doc.on.doc") }
                        .buttonStyle(.borderless)
                }
                if let onUse {
                    Button {
                        onUse(value)
                        dismiss()
                    } label: {
                        Label("Use This Password", systemImage: "checkmark.circle.fill")
                            .fontWeight(.semibold)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .listRowBackground(PMStyle.card)

            Section {
                Picker("Type", selection: $mode) {
                    Text("Random").tag("random")
                    Text("Passphrase").tag("passphrase")
                }
                .pickerStyle(.segmented)
            } footer: {
                Text(mode == "passphrase"
                     ? "Random words from the EFF wordlist. Easy to type and remember, and very hard to guess."
                     : "Random characters from the system's secure random generator.")
            }
            .listRowBackground(PMStyle.card)

            if mode == "passphrase" {
                Section("Options") {
                    Stepper("Words: \(words)", value: $words, in: 4...10)
                    Picker("Separator", selection: $separator) {
                        Text("Hyphen  -").tag("-")
                        Text("Period  .").tag(".")
                        Text("Underscore  _").tag("_")
                        Text("Space").tag(" ")
                    }
                    Toggle("Capitalize", isOn: $capitalize)
                    Toggle("Add a number", isOn: $includeNumber)
                }
                .listRowBackground(PMStyle.card)
            } else {
                Section("Options") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Length: \(length)")
                        Slider(value: Binding(get: { Double(length) }, set: { length = Int($0.rounded()) }),
                               in: 8...64, step: 1)
                    }
                    Toggle("Uppercase (A-Z)", isOn: $upper)
                    Toggle("Lowercase (a-z)", isOn: $lower)
                    Toggle("Digits (0-9)", isOn: $digits)
                    Toggle("Symbols (!@#$…)", isOn: $symbols)
                    Toggle("Avoid look-alikes (l 1 I O 0)", isOn: $avoidAmbiguous)
                }
                .listRowBackground(PMStyle.card)
            }
        }
        .pmFormStyle()
        .onAppear { if value.isEmpty { regenerate() } }
        .onChange(of: optionsKey) { _, _ in regenerate() }
    }

    private func regenerate() {
        withAnimation(.easeOut(duration: 0.15)) { value = PMGeneratorPrefs.generate() }
    }
}

/// The generator on its own, from the Password Manager's menu.
struct PMGeneratorSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PMGeneratorPanel()
                .navigationTitle("Password Generator")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }.fontWeight(.semibold)
                    }
                }
        }
        .tint(.white)
        .preferredColorScheme(.dark)
        .pmPrivacyShield()
    }
}

// MARK: - Authenticator codes

struct PMTOTPCodeView: View {
    let config: TOTPConfig
    var masked: Bool = false
    let onCopy: (String) -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let code = config.code(at: context.date) ?? String(repeating: "-", count: config.digits)
            let left = config.secondsRemaining(at: context.date)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(masked ? String(repeating: "•", count: config.digits) : grouped(code))
                        .font(.system(size: 26, weight: .bold, design: .monospaced))
                        .foregroundColor(left <= 5 ? .orange : .white)
                        .contentTransition(.numericText())
                    if !config.issuer.isEmpty || !config.account.isEmpty {
                        Text([config.issuer, config.account].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                }
                Spacer()
                ZStack {
                    Circle().stroke(Color.white.opacity(0.12), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: CGFloat(left) / CGFloat(max(config.period, 1)))
                        .stroke(left <= 5 ? Color.orange : Color.mint,
                                style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(left)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.8))
                }
                .frame(width: 30, height: 30)
                Button { onCopy(code) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
            }
        }
    }

    private func grouped(_ code: String) -> String {
        let mid = code.count / 2
        return String(code.prefix(mid)) + " " + String(code.suffix(code.count - mid))
    }
}

struct PMTOTPSetupView: View {
    @Binding var totp: TOTPConfig?
    let issuer: String
    let account: String

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error: String?
    @State private var photo: PhotosPickerItem?
    @State private var digits = 6
    @State private var period = 30
    @State private var algorithm: TOTPConfig.Algorithm = .sha1

    private var isLink: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("otpauth://")
    }

    private var candidate: TOTPConfig? {
        guard var config = TOTPConfig(text: text) else { return nil }
        if !isLink {
            config.digits = digits
            config.period = period
            config.algorithm = algorithm
        }
        if config.issuer.isEmpty { config.issuer = issuer }
        if config.account.isEmpty { config.account = account }
        return config.isValid ? config : nil
    }

    var body: some View {
        Form {
            Section {
                TextField("Setup key or otpauth:// link", text: $text, axis: .vertical)
                    .lineLimit(2...5)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                HStack {
                    Button {
                        if let s = UIPasteboard.general.string { text = s }
                    } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                        .buttonStyle(.borderless)
                    Spacer()
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label("Scan QR from Photo", systemImage: "qrcode.viewfinder")
                    }
                    .buttonStyle(.borderless)
                }
            } header: {
                Text("Setup Key")
            } footer: {
                Text("On the site's 2FA setup page, choose \"Can't scan?\" to see the key, or take a screenshot of the QR code and pick it here. The picture never leaves your phone.")
            }
            .listRowBackground(PMStyle.card)

            if !isLink {
                Section("Advanced") {
                    Picker("Digits", selection: $digits) {
                        Text("6").tag(6)
                        Text("8").tag(8)
                    }
                    Picker("Period", selection: $period) {
                        Text("30 seconds").tag(30)
                        Text("60 seconds").tag(60)
                    }
                    Picker("Algorithm", selection: $algorithm) {
                        ForEach(TOTPConfig.Algorithm.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                .listRowBackground(PMStyle.card)
            }

            if let config = candidate {
                Section("Preview") {
                    PMTOTPCodeView(config: config) { _ in }
                }
                .listRowBackground(PMStyle.card)
            } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section {
                    Label("That doesn't look like a valid setup key.", systemImage: "exclamationmark.triangle")
                        .foregroundColor(.orange)
                }
                .listRowBackground(PMStyle.card)
            }

            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundColor(.orange)
                }
                .listRowBackground(PMStyle.card)
            }
        }
        .pmFormStyle()
        .navigationTitle("Authenticator")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    totp = candidate
                    dismiss()
                }
                .fontWeight(.semibold)
                .disabled(candidate == nil)
            }
        }
        .onAppear {
            if let existing = totp {
                text = existing.secret
                digits = existing.digits
                period = existing.period
                algorithm = existing.algorithm
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task { await scan(item) }
        }
    }

    private func scan(_ item: PhotosPickerItem) async {
        defer { photo = nil }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data) else {
            error = "That picture couldn't be opened."
            return
        }
        let found = PMQRCodeReader.strings(in: image)
        if let link = found.first(where: { $0.lowercased().hasPrefix("otpauth://totp") }) {
            text = link
            error = nil
        } else if found.contains(where: { $0.lowercased().hasPrefix("otpauth-migration://") }) {
            error = "That's a Google Authenticator export code. Scan the site's own setup QR code instead."
        } else if found.isEmpty {
            error = "No QR code was found in that picture."
        } else {
            error = "That QR code isn't a 2FA setup code."
        }
    }
}

// MARK: - Backup codes

struct PMRecoveryCodesView: View {
    @Binding var codes: [RecoveryCode]
    let onCopy: (String, String) -> Void

    @ObservedObject private var capture = PMScreenCapture.shared
    @State private var input = ""
    @State private var reveal = false
    @State private var confirmRemoveAll = false

    private var unused: Int { codes.filter { !$0.isUsed }.count }
    private var parsed: [String] {
        let existing = Set(codes.map { $0.code.lowercased() })
        return RecoveryCode.parse(input).filter { !existing.contains($0.lowercased()) }
    }
    private var showCodes: Bool { reveal && !capture.isCaptured }

    var body: some View {
        Form {
            if !codes.isEmpty {
                Section {
                    HStack(spacing: 14) {
                        PMScoreRing(score: codes.isEmpty ? 0 : Int((Double(unused) / Double(codes.count) * 100).rounded()),
                                    color: unused <= 2 ? .yellow : .mint, size: 46, lineWidth: 5)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(unused) of \(codes.count) unused")
                                .font(.system(size: 17, weight: .bold, design: .rounded))
                            Text(unused <= 2 ? "Running low. Make new codes on the site soon." : "Each code works once.")
                                .font(.footnote)
                                .foregroundColor(unused <= 2 ? .yellow : .white.opacity(0.5))
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(PMStyle.card)

                Section {
                    ForEach($codes) { $code in
                        codeRow($code)
                    }
                    .onDelete { codes.remove(atOffsets: $0) }
                } header: {
                    HStack {
                        Text("Codes")
                        Spacer()
                        Button(showCodes ? "Hide" : "Show") { reveal.toggle() }
                            .font(.caption.weight(.semibold))
                            .disabled(capture.isCaptured)
                    }
                } footer: {
                    Text("Tap a code to mark it used (or unused). Swipe to delete.")
                }
                .listRowBackground(PMStyle.card)
            }

            Section {
                TextField("Paste codes, one per line", text: $input, axis: .vertical)
                    .lineLimit(3...10)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                HStack {
                    Button {
                        if let s = UIPasteboard.general.string { input = s }
                    } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                        .buttonStyle(.borderless)
                    Spacer()
                    Button {
                        codes += parsed.map { RecoveryCode(code: $0) }
                        input = ""
                    } label: {
                        Text(parsed.isEmpty ? "Add" : "Add \(parsed.count)")
                            .fontWeight(.semibold)
                    }
                    .buttonStyle(.borderless)
                    .disabled(parsed.isEmpty)
                }
            } header: {
                Text("Add Codes")
            } footer: {
                Text("Sites show these once when you turn on two-factor sign-in. They let you in if you lose your phone or authenticator.")
            }
            .listRowBackground(PMStyle.card)

            if !codes.isEmpty {
                Section {
                    if codes.contains(where: \.isUsed) {
                        Button { codes.removeAll(where: \.isUsed) } label: {
                            Label("Remove Used Codes", systemImage: "checkmark.circle.badge.xmark")
                        }
                    }
                    Button(role: .destructive) { confirmRemoveAll = true } label: {
                        Label("Remove All Codes", systemImage: "trash")
                    }
                }
                .listRowBackground(PMStyle.card)
            }
        }
        .pmFormStyle()
        .navigationTitle("Backup Codes")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove all backup codes?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
            Button("Remove All", role: .destructive) { codes.removeAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They're removed when you save the login.")
        }
    }

    private func codeRow(_ code: Binding<RecoveryCode>) -> some View {
        let c = code.wrappedValue
        return HStack(spacing: 12) {
            Image(systemName: c.isUsed ? "checkmark.circle.fill" : "circle")
                .foregroundColor(c.isUsed ? .green : .white.opacity(0.4))
            VStack(alignment: .leading, spacing: 2) {
                Text(showCodes ? c.code : mask(c.code))
                    .font(.system(.body, design: .monospaced))
                    .strikethrough(c.isUsed)
                    .foregroundColor(c.isUsed ? .white.opacity(0.35) : .white)
                if let used = c.usedAt {
                    Text("Used \(used.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.4))
                }
            }
            Spacer()
            if !c.isUsed {
                Button { onCopy(c.code, "Backup code") } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.15)) { code.wrappedValue.toggleUsed() }
        }
        .contextMenu {
            if !c.isUsed {
                Button {
                    onCopy(c.code, "Backup code")
                    code.wrappedValue.usedAt = Date()
                } label: { Label("Copy and Mark Used", systemImage: "checkmark.circle") }
            }
            Button { code.wrappedValue.toggleUsed() } label: {
                Label(c.isUsed ? "Mark Unused" : "Mark Used", systemImage: c.isUsed ? "arrow.uturn.backward" : "checkmark")
            }
        }
    }

    /// "abcd-efgh" -> "ab••-••gh"
    private func mask(_ code: String) -> String {
        let chars = Array(code)
        guard chars.count > 4 else { return String(repeating: "•", count: chars.count) }
        return String(chars.enumerated().map { i, ch in
            (i < 2 || i >= chars.count - 2 || ch == "-" || ch == " ") ? ch : "•"
        })
    }
}

// MARK: - Password history

struct PMPasswordHistoryView: View {
    @Binding var history: [PasswordHistoryItem]
    let onCopy: (String, String) -> Void

    @ObservedObject private var capture = PMScreenCapture.shared
    @State private var revealed: Set<UUID> = []

    var body: some View {
        Form {
            Section {
                ForEach(history) { item in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(revealed.contains(item.id) && !capture.isCaptured ? item.password : "••••••••••")
                                .font(.system(.body, design: .monospaced))
                                .lineLimit(1)
                            Text("Replaced \(item.replacedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.45))
                        }
                        Spacer()
                        Button {
                            if revealed.contains(item.id) { revealed.remove(item.id) } else { revealed.insert(item.id) }
                        } label: {
                            Image(systemName: revealed.contains(item.id) ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                        .disabled(capture.isCaptured)
                        Button { onCopy(item.password, "Old password") } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless)
                    }
                }
                .onDelete { history.remove(atOffsets: $0) }
            } footer: {
                Text("The last \(PasswordStore.historyLimit) passwords of this login, newest first. Useful when a password change didn't go through on the site.")
            }
            .listRowBackground(PMStyle.card)

            Section {
                Button(role: .destructive) { history.removeAll() } label: {
                    Label("Clear History", systemImage: "trash")
                }
            }
            .listRowBackground(PMStyle.card)
        }
        .pmFormStyle()
        .navigationTitle("Password History")
        .navigationBarTitleDisplayMode(.inline)
    }
}
