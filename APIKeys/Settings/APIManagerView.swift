//
//  APIManagerView.swift
//  Grim · API Keys
//
//  Settings › Connections › API Manager. Same rows, tokens and header as SettingsView.
//    1. Sync        status, last sync, Refresh now
//    2. Providers   status per key → detail
//    3. R2 Sync     connection, publish, sync log
//    4. Data        export / import, remove old key copies, forget synced keys
//

import SwiftUI

struct APIManagerView: View {
    var initial: APIProviderID? = nil

    @Environment(\.menuTokens) private var tokens
    @Environment(\.streamBottomInset) private var bottomInset
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var accent = AccentThemeManager.shared

    @State private var selected: APIProviderID?
    @State private var appliedInitial = false
    @State private var confirmPublish = false
    @State private var confirmForget = false
    @State private var confirmLegacy = false
    @State private var busy: String?
    @State private var alertText: String?

    private var center: APIKeyStatusCenter { APIKeyStatusCenter.shared }
    private var theme: AccentTheme { accent.current }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                header
                syncSection
                providersSection
                setupSection
                dataSection
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24 + bottomInset)
        }
        .scrollIndicators(.hidden)
        .refreshable { await center.syncNow(.manual) }
        .menuScreenBackground(image: nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selected) { id in APIProviderDetailView(id: id) }
        .task {
            await center.start()
            await center.refresh()
            if !appliedInitial { appliedInitial = true; selected = initial }
        }
        .overlay(alignment: .bottom) { busyPill }
        .confirmationDialog("Publish keys to R2?", isPresented: $confirmPublish, titleVisibility: .visible) {
            Button("Publish") { publish() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This encrypts the keys on this device and replaces \(center.syncLocation ?? "keys.json"). Other devices pick it up on their next sync.")
        }
        .confirmationDialog("Forget synced keys?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { Task { await APIKeySync.shared.forgetSyncedKeys() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the synced keys from this device. Local overrides stay. The next sync downloads them again.")
        }
        .confirmationDialog("Remove old key copies?", isPresented: $confirmLegacy, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { await APIKeyResolver.shared.purgeLegacyCopies() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes the plaintext copies the old Search Settings screen kept in app settings. Your keys stay in the Keychain and in R2.")
        }
        .alert("API Manager", isPresented: Binding(get: { alertText != nil }, set: { if !$0 { alertText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(alertText ?? "") }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("KEYS · SYNC")
                .font(tokens.typography.eyebrow)
                .tracking(tokens.typography.eyebrowTracking)
                .foregroundStyle(LinearGradient(colors: tokens.colors.eyebrowGradient,
                                                startPoint: .leading, endPoint: .trailing))
            Text("API Manager")
                .font(tokens.typography.largeTitle)
                .foregroundColor(tokens.colors.textPrimary)
        }
        .padding(.top, 4)
    }

    private func sectionHeader(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(theme.soft)
            Text(title).menuSectionHeaderStyle()
        }
    }

    private func footer(_ text: String) -> some View {
        Text(text)
            .font(tokens.typography.subtitle)
            .foregroundColor(tokens.colors.textSecondary)
            .padding(.horizontal, 6)
            .padding(.top, 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 1. Sync

    private var syncTitle: String {
        if center.isSyncing { return "Syncing…" }
        if !center.isSyncConfigured { return "Sync not set up" }
        if !center.hasPassphrase { return "Passphrase needed" }
        if let o = center.lastOutcome, !o.isSuccess { return "Sync didn't finish" }
        return "Synced from R2"
    }

    private var syncSubtitle: String {
        if !center.isSyncConfigured { return "Keys stay on this device until R2 sync is set up." }
        var parts: [String] = []
        if let last = center.lastCheckedAt { parts.append("Last checked \(APIKeyStatusCenter.relative(last))") }
        if let o = center.lastOutcome { parts.append(o.message) }
        return parts.isEmpty ? "Not synced yet" : parts.joined(separator: " · ")
    }

    private var syncFailed: Bool {
        if let o = center.lastOutcome, case .failed = o { return true }
        return false
    }

    private var syncSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Sync", symbol: "arrow.triangle.2.circlepath")
            MenuGroupedSection {
                APIInfoRow(icon: center.isSyncConfigured ? "checkmark.icloud" : "icloud.slash",
                           title: syncTitle, subtitle: syncSubtitle,
                           subtitleColor: syncFailed ? tokens.colors.destructive : nil,
                           showsSpinner: center.isSyncing)
                if center.isSyncConfigured {
                    MenuRowDivider()
                    Button {
                        Task { await center.syncNow(.manual) }
                    } label: {
                        SettingsRow(icon: "arrow.clockwise", title: "Refresh Now",
                                    subtitle: "Check R2 for a newer keys.json")
                    }
                    .buttonStyle(PressableRowStyle())
                    .disabled(center.isSyncing)
                } else {
                    MenuRowDivider()
                    NavigationLink { R2ConnectionForm() } label: {
                        SettingsRow(icon: "link.badge.plus", title: "Set Up R2 Sync",
                                    subtitle: "Bucket, path and passphrase")
                    }
                    .buttonStyle(PressableRowStyle())
                }
            }
        }
    }

    // MARK: 2. Providers

    private var providersSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Providers", symbol: "key.fill")
            MenuGroupedSection {
                ForEach(Array(APIProviderRegistry.all.enumerated()), id: \.element.id) { index, provider in
                    Button { selected = provider.id } label: {
                        APIProviderRow(provider: provider, status: center.status(provider.id),
                                       stacked: typeSize.isAccessibilitySize)
                    }
                    .buttonStyle(PressableRowStyle())
                    if index < APIProviderRegistry.all.count - 1 { MenuRowDivider() }
                }
            }
            footer("Keys resolve in this order: a local override on this device, then keys.json from R2. Views fill them in automatically.")
        }
    }

    // MARK: 3. R2 sync

    private var setupSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("R2 Sync", symbol: "externaldrive.connected.to.line.below")
            MenuGroupedSection {
                NavigationLink { R2ConnectionForm() } label: {
                    SettingsRow(icon: "externaldrive.connected.to.line.below", title: "R2 Connection",
                                subtitle: center.syncLocation ?? "Not set up")
                }
                .buttonStyle(PressableRowStyle())

                MenuRowDivider()

                Button { confirmPublish = true } label: {
                    SettingsRow(icon: "icloud.and.arrow.up", title: "Publish Keys to R2",
                                subtitle: "Encrypt this device's keys and upload keys.json")
                }
                .buttonStyle(PressableRowStyle())
                .disabled(!center.isSyncConfigured || !center.hasPassphrase || busy != nil)
                .opacity(center.isSyncConfigured && center.hasPassphrase ? 1 : 0.5)

                MenuRowDivider()

                NavigationLink { APIKeySyncLogView() } label: {
                    SettingsRow(icon: "list.bullet.rectangle", title: "Sync Log",
                                subtitle: center.log.isEmpty ? "No entries" : "\(center.log.count) entries · counts only, no values")
                }
                .buttonStyle(PressableRowStyle())
            }
            footer("keys.json is encrypted with your passphrase (AES-GCM). After a reinstall or re-sign, sign in to R2 and enter the passphrase once to get every key back.")
        }
    }

    // MARK: 4. Data

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Data", symbol: "externaldrive.fill")
            MenuGroupedSection {
                NavigationLink { APIKeyExportImportView() } label: {
                    SettingsRow(icon: "arrow.up.arrow.down", title: "Export & Import",
                                subtitle: "Encrypted file, separate passphrase")
                }
                .buttonStyle(PressableRowStyle())

                if center.hasLegacyCopies {
                    MenuRowDivider()
                    Button { confirmLegacy = true } label: {
                        SettingsRow(icon: "trash", title: "Remove Old Key Copies",
                                    subtitle: "Plaintext copies from the old Search Settings")
                    }
                    .buttonStyle(PressableRowStyle())
                }

                MenuRowDivider()

                Button { confirmForget = true } label: {
                    SettingsRow(icon: "icloud.slash", title: "Forget Synced Keys",
                                subtitle: "Remove the synced set from this device")
                }
                .buttonStyle(PressableRowStyle())
            }
        }
    }

    @ViewBuilder private var busyPill: some View {
        if let busy {
            HStack(spacing: 10) {
                ProgressView()
                Text(busy).font(tokens.typography.subtitle).foregroundColor(tokens.colors.textPrimary)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(Capsule().fill(tokens.colors.groupBackground))
            .overlay(Capsule().strokeBorder(tokens.colors.divider, lineWidth: 0.5))
            .padding(.bottom, 24 + bottomInset)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: Actions

    private func publish() {
        busy = "Publishing…"
        Task {
            defer { busy = nil }
            // Pick up a newer remote first so this device doesn't overwrite it with stale keys.
            let pre = await APIKeySync.shared.sync(.manual)
            if case .failed(let why) = pre, !why.contains("No keys.json") {
                alertText = why
                return
            }
            do {
                let doc = await APIKeyResolver.shared.effectiveDocument()
                let summary = try await APIKeySync.shared.publish(doc)
                await APIKeyResolver.shared.clearOverridesMatchingSynced()
                await center.refresh()
                alertText = "Published · \(summary.text)"
            } catch {
                alertText = APIKeySync.describe(error)
            }
        }
    }
}

// MARK: - Rows

/// SettingsRow look, no chevron, optional spinner.
struct APIInfoRow: View {
    @Environment(\.menuTokens) private var tokens
    let icon: String
    let title: String
    let subtitle: String
    var subtitleColor: Color? = nil
    var showsSpinner = false

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconBadge(icon: icon)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                Text(subtitle)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(subtitleColor ?? tokens.colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if showsSpinner { ProgressView() }
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .accessibilityElement(children: .combine)
    }
}

/// Provider row: badge, name, "Used by …", coloured status. Status moves under the name at AX sizes.
struct APIProviderRow: View {
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accent = AccentThemeManager.shared
    let provider: APIProvider
    let status: APIKeyStatus
    var stacked = false

    private var statusColor: Color {
        if status.needsAttention { return tokens.colors.destructive }
        if case .localOverride = status { return accent.current.accent }
        if case .disabled = status { return tokens.colors.textSecondary }
        return accent.current.soft
    }

    private var usedBy: String {
        let names = Array(Set(provider.consumers.map(\.name))).sorted()
        return names.isEmpty ? "Not used yet" : "Used by " + APIKeyUIText.list(names)
    }

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconBadge(icon: provider.symbol)
            VStack(alignment: .leading, spacing: 1) {
                Text(provider.displayName)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                Text(usedBy)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .lineLimit(stacked ? nil : 2)
                if stacked { statusText }
            }
            Spacer(minLength: 6)
            if !stacked { statusText }
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tokens.colors.chevron)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(provider.displayName) key, \(status.label)")
    }

    private var statusText: some View {
        Text(status.label)
            .font(tokens.typography.subtitle.weight(.semibold))
            .foregroundColor(statusColor)
            .lineLimit(stacked ? nil : 1)
    }
}
