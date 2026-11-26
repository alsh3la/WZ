//
//  PasswordDashboard.swift
//  Grim
//
//  • PMHealthView     – Security Check: score, weak / reused / duplicate / old logins
//  • PMIssueListView  – the logins behind one issue, with fixes (keep one duplicate, edit)
//  • PMTrashView      – Recently Deleted (30 days)
//  • PMSettingsView   – auto-lock, clipboard, privacy screen, list options, encryption info
//

import SwiftUI
import UIKit

// MARK: - Security Check

struct PMHealthView: View {
    @ObservedObject private var store = PasswordStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var editing: PasswordEntry?

    private var report: PasswordHealthReport { store.health }

    private func count(_ issue: PasswordIssue) -> Int {
        issue == .duplicate ? report.duplicateGroups.count : report.count(issue)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    scoreCard
                    statsRow

                    let active = PasswordIssue.allCases.filter { count($0) > 0 }
                    if active.isEmpty {
                        PMBanner(text: "Nothing to fix. Every password is unique and hard to guess.",
                                 symbol: "checkmark.seal.fill", tint: .mint)
                    } else {
                        Text("TO REVIEW")
                            .font(.system(size: 12, weight: .heavy, design: .rounded))
                            .foregroundColor(.white.opacity(0.45))
                            .padding(.top, 6)
                            .padding(.leading, 4)
                        ForEach(active) { issue in
                            NavigationLink {
                                PMIssueListView(issue: issue, onEdit: { editing = $0 })
                            } label: {
                                issueCard(issue, count: count(issue))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text("The check runs entirely on this iPhone. Passwords are compared with a built-in list of the most-leaked passwords and common patterns; nothing is sent online.")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.4))
                        .padding(.top, 8)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .background { AppHeaderTheme.backgroundView() }
            .navigationTitle("Security Check")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
        .sheet(item: $editing) { entry in
            PasswordEditorSheet(entry: entry,
                                isNew: false,
                                onSave: { store.upsert($0) },
                                onDelete: { store.delete(entry.id) },
                                onCopy: { text, _ in SecureClipboard.copy(text) })
        }
        .tint(.white)
        .preferredColorScheme(.dark)
        .pmPrivacyShield()
        .onChange(of: store.isUnlocked) { _, unlocked in
            if !unlocked { dismiss() }
        }
    }

    private var scoreCard: some View {
        HStack(spacing: 18) {
            PMScoreRing(score: report.score, color: report.gradeColor, size: 86, lineWidth: 9)
            VStack(alignment: .leading, spacing: 5) {
                Text(report.grade)
                    .font(.system(size: 26, weight: .heavy, design: .rounded))
                    .foregroundColor(report.gradeColor)
                Text(report.summaryLine)
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.6))
                Text("\(report.total) login\(report.total == 1 ? "" : "s") checked")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.4))
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(PMStyle.card))
    }

    private var statsRow: some View {
        let withTOTP = store.entries.filter { $0.totp != nil }.count
        let withCodes = store.entries.filter { !$0.recoveryCodes.isEmpty }.count
        let strong = store.entries.filter { report.issues(for: $0.id).isEmpty }.count
        return HStack(spacing: 10) {
            stat(value: strong, label: "No issues", symbol: "checkmark.shield.fill", tint: .mint)
            stat(value: withTOTP, label: "With 2FA", symbol: "clock.badge.checkmark", tint: .blue)
            stat(value: withCodes, label: "Backup codes", symbol: "list.number", tint: .yellow)
        }
    }

    private func stat(value: Int, label: String, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(tint)
            Text("\(value)")
                .font(.system(size: 22, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundColor(.white.opacity(0.5))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(PMStyle.card))
    }

    private func issueCard(_ issue: PasswordIssue, count: Int) -> some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(issue.color.opacity(0.18))
                .frame(width: 42, height: 42)
                .overlay(
                    Image(systemName: issue.symbol)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(issue.color)
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(issue.title)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                Text(issue.detail)
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.5))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Text("\(count)")
                .font(.system(size: 17, weight: .heavy, design: .rounded))
                .foregroundColor(issue.color)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.white.opacity(0.3))
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(PMStyle.card))
        .contentShape(Rectangle())
    }
}

struct PMIssueListView: View {
    let issue: PasswordIssue
    let onEdit: (PasswordEntry) -> Void

    @ObservedObject private var store = PasswordStore.shared

    private var report: PasswordHealthReport { store.health }

    var body: some View {
        Form {
            Section {
                Text(issue.detail)
                    .font(.footnote)
                    .foregroundColor(.white.opacity(0.6))
            }
            .listRowBackground(PMStyle.card)

            switch issue {
            case .reused:
                ForEach(report.reusedGroups) { group in
                    Section("Same password on \(group.ids.count) logins") {
                        ForEach(group.ids, id: \.self) { id in
                            if let entry = store.entry(id) { row(entry) }
                        }
                    }
                    .listRowBackground(PMStyle.card)
                }
            case .duplicate:
                ForEach(report.duplicateGroups) { group in
                    Section {
                        ForEach(group.ids, id: \.self) { id in
                            if let entry = store.entry(id) {
                                HStack {
                                    row(entry)
                                    Button("Keep") {
                                        withAnimation { store.keepOnly(id, of: group.ids) }
                                    }
                                    .font(.footnote.weight(.bold))
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                    } header: {
                        Text("\(group.ids.count) logins for the same account")
                    } footer: {
                        Text("Keep moves the others to Recently Deleted and carries over their tags, notes, 2FA and backup codes.")
                    }
                    .listRowBackground(PMStyle.card)
                }
            default:
                Section {
                    ForEach(report.ids(for: issue), id: \.self) { id in
                        if let entry = store.entry(id) { row(entry) }
                    }
                }
                .listRowBackground(PMStyle.card)
            }
        }
        .pmFormStyle()
        .navigationTitle(issue.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ entry: PasswordEntry) -> some View {
        Button { onEdit(entry) } label: {
            HStack(spacing: 12) {
                PMEntryTile(initial: entry.initial, category: SmartCategorizer.category(for: entry), side: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.displayTitle)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(detail(for: entry))
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white.opacity(0.3))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
    }

    private func detail(for entry: PasswordEntry) -> String {
        let user = entry.username.isEmpty ? "No username" : entry.username
        switch issue {
        case .compromised, .weak:
            let s = PasswordStrength.evaluate(entry.password, userInputs: [entry.username, entry.title, entry.website])
            return "\(user) · \(s.label), cracked \(s.crackTime)"
        case .old:
            let changed = entry.passwordChangedAt ?? entry.createdAt
            return "\(user) · changed \(changed.formatted(.relative(presentation: .named)))"
        case .lowBackupCodes:
            return "\(user) · \(entry.unusedRecoveryCodes) of \(entry.recoveryCodes.count) left"
        case .duplicate:
            return "\(user) · edited \(entry.updatedAt.formatted(date: .abbreviated, time: .omitted))"
        default:
            return user
        }
    }
}

// MARK: - Recently Deleted

struct PMTrashView: View {
    @ObservedObject private var store = PasswordStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmEmpty = false

    var body: some View {
        NavigationStack {
            Group {
                if store.trash.isEmpty {
                    VStack(spacing: 14) {
                        PMIconTile(side: 64, symbol: "trash")
                        Text("Nothing in Recently Deleted.")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.5))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Form {
                        Section {
                            ForEach(store.trash) { entry in
                                row(entry)
                                    .swipeActions(edge: .leading) {
                                        Button { store.restore(entry.id) } label: {
                                            Label("Restore", systemImage: "arrow.uturn.backward")
                                        }
                                        .tint(.blue)
                                    }
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) { store.deletePermanently(entry.id) } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                    .contextMenu {
                                        Button { store.restore(entry.id) } label: {
                                            Label("Restore", systemImage: "arrow.uturn.backward")
                                        }
                                        Button(role: .destructive) { store.deletePermanently(entry.id) } label: {
                                            Label("Delete Now", systemImage: "trash")
                                        }
                                    }
                            }
                        } footer: {
                            Text("Logins stay here for \(PasswordStore.trashRetentionDays) days, then they're deleted for good. Swipe right to restore.")
                        }
                        .listRowBackground(PMStyle.card)
                    }
                }
            }
            .pmFormStyle()
            .navigationTitle("Recently Deleted")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !store.trash.isEmpty {
                        Button("Empty", role: .destructive) { confirmEmpty = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
            .confirmationDialog("Delete \(store.trash.count) login\(store.trash.count == 1 ? "" : "s") for good?",
                                isPresented: $confirmEmpty, titleVisibility: .visible) {
                Button("Delete All", role: .destructive) { store.emptyTrash() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This can't be undone.")
            }
        }
        .tint(.white)
        .preferredColorScheme(.dark)
        .pmPrivacyShield()
        .onChange(of: store.isUnlocked) { _, unlocked in
            if !unlocked { dismiss() }
        }
    }

    private func row(_ entry: PasswordEntry) -> some View {
        HStack(spacing: 12) {
            PMEntryTile(initial: entry.initial, category: SmartCategorizer.category(for: entry), side: 38)
                .opacity(0.7)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayTitle)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(entry.username.isEmpty ? "No username" : entry.username)
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(daysLeft(entry))
                .font(.caption.weight(.semibold))
                .foregroundColor(.white.opacity(0.45))
        }
    }

    private func daysLeft(_ entry: PasswordEntry) -> String {
        guard let deleted = entry.deletedAt else { return "" }
        let elapsed = Int(Date().timeIntervalSince(deleted) / 86_400)
        let left = max(0, PasswordStore.trashRetentionDays - elapsed)
        return left == 0 ? "Today" : "\(left) day\(left == 1 ? "" : "s")"
    }
}

// MARK: - Settings

struct PMSettingsView: View {
    @ObservedObject private var settings = PasswordSettings.shared
    @Environment(\.dismiss) private var dismiss
    @State private var keyProtection = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Auto-Lock", selection: $settings.autoLockMinutes) {
                        ForEach(PasswordSettings.autoLockChoices, id: \.self) {
                            Text(PasswordSettings.autoLockTitle($0)).tag($0)
                        }
                    }
                    Toggle("Privacy Screen", isOn: $settings.privacyShield)
                } header: {
                    Text("Locking")
                } footer: {
                    Text("The vault always locks when you leave the app or close the Password Manager. Auto-Lock also locks it after a while without activity. Privacy Screen hides it in the app switcher.")
                }
                .listRowBackground(PMStyle.card)

                Section {
                    Picker("Clear Clipboard", selection: $settings.clipboardSeconds) {
                        ForEach(PasswordSettings.clipboardChoices, id: \.self) {
                            Text("After \($0) seconds").tag($0)
                        }
                    }
                    Toggle("Copy 2FA Code After Autofill", isOn: $settings.copyTOTPAfterFill)
                } header: {
                    Text("Clipboard")
                } footer: {
                    Text("Copies stay on this device (no Universal Clipboard) and are marked so clipboard managers skip them.")
                }
                .listRowBackground(PMStyle.card)

                Section("List") {
                    Picker("Sort By", selection: $settings.sortOrder) {
                        ForEach(PasswordSortOrder.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Group by Category", isOn: $settings.groupByCategory)
                }
                .listRowBackground(PMStyle.card)

                Section {
                    LabeledContent("Vault", value: "AES-256-GCM")
                    LabeledContent("Vault key", value: keyProtection)
                    LabeledContent("Stored", value: "This device only")
                    LabeledContent("Backups", value: "PBKDF2-SHA512 + AES-GCM")
                } header: {
                    Text("Encryption")
                } footer: {
                    Text("Logins are encrypted with a random key before they go into the Keychain. On devices with a Secure Enclave that key is itself locked by a key that never leaves the chip, so a copy of the Keychain is useless anywhere else. Nothing is synced to iCloud or included in device backups: use Export & Import to keep a backup.")
                }
                .listRowBackground(PMStyle.card)
            }
            .pmFormStyle()
            .navigationTitle("Password Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
        .tint(.white)
        .preferredColorScheme(.dark)
        .onAppear { keyProtection = PasswordVault.protectionDescription }
    }
}
