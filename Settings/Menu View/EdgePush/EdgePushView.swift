//
//  EdgePushView.swift
//  Grim
//
//  Edge Push (Menu → Edge Push): push text to a Cloudflare Worker's KV store and manage keys.
//  iOS port of the macOS two-column screen as one column of cards, using the GitHub screen's
//  card UI (EdgePushUI.swift). Top to bottom:
//    Header (host, connection pill) → Worker → 01 Key & Path → 02 Content → 03 Push →
//    KV Store → Admin.
//  Connects on open; pull to refresh re-lists keys (or reconnects). Tap a key to preview it,
//  long-press for Copy URL / Open / Delete. Admin opens EdgeAdminView.
//
//  Each card is its own view struct, so no single body grows large.
//

import SwiftUI
import UniformTypeIdentifiers

struct EdgePushView: View {
    @StateObject private var vm = EdgePushViewModel()
    @Environment(\.menuTokens) private var tokens
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var settingsStore = AppSettingsStore.shared

    @AppStorage("edgePush.collapsed.key") private var keyCollapsed = false
    @AppStorage("edgePush.collapsed.kv") private var kvCollapsed = false
    @State private var appeared = false
    @State private var isImporting = false
    @State private var preview: EdgePreview?

    private var shown: Bool { appeared || reduceMotion }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                EdgeHeader(vm: vm)
                EdgeWorkerCard(vm: vm).edgeAppear(0, shown: shown)
                if vm.isConnected {
                    EdgeKeyCard(vm: vm, collapsed: $keyCollapsed).edgeAppear(1, shown: shown)
                    EdgeContentCard(vm: vm, isImporting: $isImporting).edgeAppear(2, shown: shown)
                    EdgePushCard(vm: vm, preview: $preview).edgeAppear(3, shown: shown)
                    EdgeKVCard(vm: vm, collapsed: $kvCollapsed, preview: $preview).edgeAppear(4, shown: shown)
                }
                EdgeAdminCard(vm: vm).edgeAppear(5, shown: shown)
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .animation(.snappy(duration: 0.3), value: vm.isConnected)
            .animation(.snappy(duration: 0.3), value: vm.adminUnlocked)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            if vm.isConnected { await vm.loadList() } else { await vm.connect() }
        }
        .menuScreenBackground(image: settingsStore.backgroundImage)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .tint(tokens.colors.accent)
        .fileImporter(isPresented: $isImporting,
                      allowedContentTypes: [.plainText, .text, .json, .html, .xml, .commaSeparatedText, .sourceCode],
                      onCompletion: { vm.importFile($0) })
        .sheet(isPresented: $vm.showAdmin) { EdgeAdminView(vm: vm) }
        .sheet(item: $preview) { p in EdgePreviewSheet(preview: p, url: vm.url(for: p.key)) }
        .task {
            if !vm.isConnected && !vm.isConnecting && vm.baseURL != nil { await vm.connect() }
        }
        .onAppear { appeared = true }
        .sensoryFeedback(.success, trigger: vm.lastUploadedKey) { _, new in new != nil }
        .sensoryFeedback(.error, trigger: vm.uploadError) { _, new in new != nil }
        .sensoryFeedback(.success, trigger: vm.isConnected) { _, new in new }
    }
}

// MARK: - Header

private struct EdgeHeader: View {
    @ObservedObject var vm: EdgePushViewModel
    @Environment(\.menuTokens) private var tokens

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text((vm.host ?? "Cloudflare · Edge KV").uppercased())
                    .font(tokens.typography.eyebrow)
                    .tracking(tokens.typography.eyebrowTracking)
                    .foregroundColor(tokens.colors.textEyebrow)
                    .lineLimit(1).truncationMode(.middle)
                    .contentTransition(.opacity)
                Text("Edge Push")
                    .font(tokens.typography.largeTitle)
                    .foregroundColor(tokens.colors.textPrimary)
            }
            Spacer(minLength: 8)
            EdgeStatusPill(vm: vm)
        }
        .padding(.top, 4)
        .padding(.bottom, 2)
    }
}

private struct EdgeStatusPill: View {
    @ObservedObject var vm: EdgePushViewModel
    @Environment(\.menuTokens) private var tokens

    var body: some View {
        HStack(spacing: 6) {
            if vm.isConnecting { ProgressView().controlSize(.mini) } else { EdgeDot(color: color) }
            Text(label)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(tokens.colors.textPrimary)
                .contentTransition(.opacity)
            if vm.isConnected, let ms = vm.latencyMS {
                Text("\(ms) ms")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(tokens.colors.textSecondary)
                    .contentTransition(.numericText())
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Capsule().fill(tokens.colors.groupBackground))
        .overlay(Capsule().strokeBorder(tokens.colors.divider, lineWidth: 0.5))
        .animation(.snappy(duration: 0.25), value: label)
        .accessibilityElement(children: .combine)
    }

    private var label: String {
        if vm.isConnecting { return "Pinging" }
        if vm.isConnected { return vm.pingPOP }
        if vm.connectionError != nil { return "Offline" }
        return "Idle"
    }

    private var color: Color {
        if vm.isConnected { return tokens.colors.accents.teal.foreground }
        if vm.connectionError != nil { return tokens.colors.destructive }
        return tokens.colors.textSecondary
    }
}

// MARK: - Worker

private struct EdgeWorkerCard: View {
    @ObservedObject var vm: EdgePushViewModel
    @Environment(\.menuTokens) private var tokens

    private var subtitle: String {
        if vm.isConnecting { return "Pinging…" }
        if vm.isConnected {
            return [vm.pingPOP, vm.region, vm.latencyMS.map { "\($0) ms" }]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return vm.connectionError == nil ? "Not connected" : "Unreachable"
    }

    var body: some View {
        EdgeCard("Worker", icon: "server.rack", tint: tokens.colors.accents.blue, subtitle: subtitle) {
            EdgeField(label: "Worker URL", icon: "link", text: $vm.workerURL,
                      placeholder: "https://name.workers.dev", keyboard: .URL,
                      onSubmit: { Task { await vm.connect() } })

            Button { Task { await vm.connect() } } label: {
                EdgeActionLabel(vm.isConnecting ? "Pinging…" : (vm.isConnected ? "Reconnect" : "Connect"),
                                icon: "bolt.horizontal", kind: vm.isConnected ? .secondary : .primary,
                                busy: vm.isConnecting, disabled: vm.baseURL == nil)
            }
            .buttonStyle(GitHubPressStyle())
            .disabled(vm.isConnecting || vm.baseURL == nil)

            if let err = vm.connectionError {
                EdgeStatusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: err)
            }

            if vm.isConnected {
                HStack(spacing: 8) {
                    stat("POP", vm.pingPOP)
                    stat("Latency", vm.latencyMS.map { "\($0) ms" } ?? "–")
                    stat("Region", vm.region ?? "–")
                }
                .transition(.opacity)
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .semibold)).tracking(0.6)
                .foregroundColor(tokens.colors.textEyebrow)
            Text(value)
                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                .foregroundColor(tokens.colors.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.numericText())
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .edgeWell()
    }
}

// MARK: - 01 Key & Path

private struct EdgeKeyCard: View {
    @ObservedObject var vm: EdgePushViewModel
    @Binding var collapsed: Bool
    @Environment(\.menuTokens) private var tokens
    @State private var copied = false

    private struct Preset { let title: String; let value: String }
    private let presets = [Preset(title: "Forever", value: "0"), Preset(title: "1 h", value: "3600"),
                           Preset(title: "1 day", value: "86400"), Preset(title: "1 week", value: "604800")]

    var body: some View {
        EdgeCard("Key & Path", icon: "key", tint: tokens.colors.accents.purple,
                 subtitle: vm.trimmedKey.isEmpty ? "Auto-generated key" : vm.trimmedKey,
                 collapsed: $collapsed) {
            EdgeField(label: "Custom URL slug (blank = auto)", icon: "textformat", text: $vm.fileKey,
                      placeholder: "my-article or news/2026/intro")

            VStack(alignment: .leading, spacing: 8) {
                EdgeField(label: "TTL in seconds (0 = forever)", icon: "timer", text: $vm.ttl,
                          placeholder: "0", keyboard: .numberPad)
                HStack(spacing: 6) {
                    ForEach(presets, id: \.value) { preset in
                        EdgeChip(preset.title, icon: "clock", active: vm.ttl == preset.value, activeText: preset.title) {
                            withAnimation(.snappy(duration: 0.2)) { vm.ttl = preset.value }
                        }
                    }
                    Spacer(minLength: 0)
                }
                if let t = Int(vm.ttl), t > 0, t < 60 {
                    EdgeCaption("Cloudflare KV needs at least 60 seconds; this value is stored forever.")
                }
            }

            // Live URL
            HStack(spacing: 10) {
                EdgeBadge("URL", tokens.colors.accents.purple)
                Text(vm.livePreviewURL)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(vm.trimmedKey.isEmpty ? tokens.colors.textSecondary : tokens.colors.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                if !vm.trimmedKey.isEmpty {
                    EdgeChip("Copy", icon: "doc.on.doc", active: copied) { copy(vm.livePreviewURL) }
                        .transition(.opacity)
                }
            }
            .padding(10)
            .edgeWell()

            HStack(spacing: 12) {
                EdgeIconBadge(icon: vm.noOverwrite ? "lock" : "lock.open", tint: tokens.colors.accents.amber)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Overwrite Protection")
                        .font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                    Text(vm.noOverwrite ? "Stop if the key already exists" : "Replace existing keys")
                        .font(tokens.typography.subtitle).foregroundColor(tokens.colors.textSecondary)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 0)
                Toggle("Overwrite Protection", isOn: $vm.noOverwrite.animation(.snappy))
                    .labelsHidden()
                    .tint(tokens.colors.accents.teal.foreground)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func copy(_ s: String) {
        UIPasteboard.general.string = s
        withAnimation { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { withAnimation { copied = false } }
    }
}

// MARK: - 02 Content

private struct EdgeContentCard: View {
    @ObservedObject var vm: EdgePushViewModel
    @Binding var isImporting: Bool
    @Environment(\.menuTokens) private var tokens
    @FocusState private var focused: Bool

    private var tooLarge: Bool { vm.contentByteCount > EdgePushViewModel.maxBytes }

    var body: some View {
        EdgeCard("Content", icon: "doc.plaintext", tint: tokens.colors.accents.blue,
                 subtitle: vm.textContent.isEmpty ? "Empty" : "\(vm.formattedByteCount) · \(vm.lineCount) line\(vm.lineCount == 1 ? "" : "s")",
                 trailing: {
                     if focused {
                         EdgeChip("Done", icon: "keyboard.chevron.compact.down") { focused = false }
                     }
                 }) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $vm.textContent)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(tokens.colors.textPrimary)
                    .scrollContentBackground(.hidden)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .frame(minHeight: 200, maxHeight: 280)
                if vm.textContent.isEmpty {
                    Text("Paste or type the text to push…")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundColor(tokens.colors.textEyebrow)
                        .padding(.top, 8).padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(8)
            .edgeWell()
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(focused ? tokens.colors.textSecondary.opacity(0.4) : .clear, lineWidth: 1))
            .animation(.snappy(duration: 0.2), value: focused)

            HStack(spacing: 6) {
                EdgeChip("Paste", icon: "doc.on.clipboard") {
                    if let s = UIPasteboard.general.string { vm.textContent = s }
                }
                EdgeChip("Import", icon: "square.and.arrow.down") { isImporting = true }
                Spacer(minLength: 0)
                if !vm.textContent.isEmpty {
                    EdgeChip("Clear", icon: "xmark") {
                        withAnimation(.snappy) { vm.textContent = "" }
                    }
                    .transition(.opacity)
                }
            }

            if tooLarge {
                EdgeStatusRow(icon: "exclamationmark.triangle.fill", color: tokens.colors.destructive,
                              text: "\(vm.formattedByteCount) is over KV's 25 MB value limit.")
            }
            if let err = vm.importError {
                EdgeStatusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: err)
            }
        }
    }
}

// MARK: - 03 Push

private struct EdgePushCard: View {
    @ObservedObject var vm: EdgePushViewModel
    @Binding var preview: EdgePreview?
    @Environment(\.menuTokens) private var tokens

    private var subtitle: String {
        if vm.isUploading { return "Pushing… \(Int(vm.uploadProgress * 100))%" }
        if let stats = vm.lastUploadStats, vm.lastUploadedURL != nil { return "Live · \(stats)" }
        return vm.trimmedKey.isEmpty ? "To an auto-generated key" : "To \(vm.trimmedKey)"
    }

    var body: some View {
        EdgeCard("Push to Edge", icon: "icloud.and.arrow.up", tint: tokens.colors.accents.teal, subtitle: subtitle) {
            if vm.isUploading {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Pushing \(vm.formattedByteCount)")
                            .font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                        Spacer()
                        Text("\(Int(vm.uploadProgress * 100))%")
                            .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            .foregroundColor(tokens.colors.textPrimary)
                            .contentTransition(.numericText())
                    }
                    EdgeProgressBar(value: vm.uploadProgress)
                }
                .padding(12)
                .edgeWell()
                .transition(.opacity)

                Button(role: .destructive) { vm.cancelPush() } label: {
                    EdgeActionLabel("Cancel", icon: "xmark", kind: .destructive)
                }
                .buttonStyle(GitHubPressStyle())
            } else {
                Button { vm.startPush() } label: {
                    EdgeActionLabel("Push to Cloudflare Edge", icon: "arrow.up", kind: .primary,
                                    disabled: !vm.canPush)
                }
                .buttonStyle(GitHubPressStyle())
                .disabled(!vm.canPush)

                if vm.textContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    EdgeCaption("Add some content above to push.")
                }
            }

            if let err = vm.uploadError {
                EdgeStatusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: err)
            }

            if let url = vm.lastUploadedURL, let key = vm.lastUploadedKey {
                EdgeResultPanel(vm: vm, url: url, key: key, preview: $preview)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(.snappy(duration: 0.3), value: vm.isUploading)
        .animation(.snappy(duration: 0.3), value: vm.lastUploadedURL)
        .animation(.snappy(duration: 0.3), value: vm.uploadError)
    }
}

private struct EdgeResultPanel: View {
    @ObservedObject var vm: EdgePushViewModel
    let url: String
    let key: String
    @Binding var preview: EdgePreview?
    @Environment(\.menuTokens) private var tokens
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                EdgeDot(color: tokens.colors.accents.teal.foreground)
                Text("LIVE ON EDGE")
                    .font(.system(size: 10, weight: .bold)).tracking(1)
                    .foregroundColor(tokens.colors.textPrimary)
                Spacer()
                if let stats = vm.lastUploadStats {
                    Text(stats).font(.system(size: 11, design: .monospaced))
                        .foregroundColor(tokens.colors.textSecondary)
                }
            }

            HStack(spacing: 8) {
                Text(url)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                EdgeChip("Copy", icon: "doc.on.doc", active: copied) {
                    UIPasteboard.general.string = url
                    withAnimation { copied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { withAnimation { copied = false } }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tokens.colors.groupBackground))

            HStack(spacing: 8) {
                Button {
                    Task { preview = await vm.fetchPreview(key) }
                } label: {
                    EdgeActionLabel("Test", icon: "play", kind: .secondary, busy: vm.fetchingKey == key)
                }
                .buttonStyle(GitHubPressStyle())
                .disabled(vm.fetchingKey != nil)

                if let link = URL(string: url) {
                    ShareLink(item: link) {
                        EdgeActionLabel("Share", icon: "square.and.arrow.up", kind: .secondary)
                    }
                    .buttonStyle(GitHubPressStyle())
                }

                Button { withAnimation(.snappy) { vm.reset() } } label: {
                    EdgeActionLabel("New", icon: "plus", kind: .secondary)
                }
                .buttonStyle(GitHubPressStyle())
            }
        }
        .padding(12)
        .edgeWell()
    }
}

// MARK: - KV Store

private struct EdgeKVCard: View {
    @ObservedObject var vm: EdgePushViewModel
    @Binding var collapsed: Bool
    @Binding var preview: EdgePreview?
    @Environment(\.menuTokens) private var tokens
    @State private var showAll = false

    private var subtitle: String {
        if vm.isListing && vm.kvKeys.isEmpty { return "Loading…" }
        if vm.listError != nil && vm.kvKeys.isEmpty { return "Couldn't list keys" }
        return "\(vm.kvKeys.count) key\(vm.kvKeys.count == 1 ? "" : "s")"
    }

    var body: some View {
        let keys = showAll ? vm.kvKeys : Array(vm.kvKeys.prefix(8))
        EdgeCard("KV Store", icon: "tray.full", tint: tokens.colors.accents.amber, subtitle: subtitle,
                 collapsed: $collapsed,
                 trailing: {
                     EdgeIconButton(icon: "arrow.clockwise", label: "Refresh keys", loading: vm.isListing) {
                         collapsed = false
                         Task { await vm.loadList() }
                     }
                 }) {
            if let err = vm.listError {
                EdgeStatusRow(icon: "exclamationmark.triangle.fill", color: tokens.colors.destructive, text: err)
            }

            if vm.isListing && vm.kvKeys.isEmpty {
                VStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(tokens.colors.divider.opacity(0.5))
                            .frame(height: 50)
                    }
                }
            } else if vm.kvKeys.isEmpty {
                EdgeCaption(vm.listError == nil ? "No keys stored yet." : "")
            } else {
                VStack(spacing: 6) {
                    ForEach(keys) { key in
                        EdgeKeyRow(vm: vm, key: key, preview: $preview)
                            .transition(.opacity)
                    }
                }
                if vm.kvKeys.count > 8 {
                    Button { withAnimation(.snappy) { showAll.toggle() } } label: {
                        HStack(spacing: 6) {
                            Text(showAll ? "Show Less" : "Show All \(vm.kvKeys.count)")
                            Image(systemName: "chevron.down").rotationEffect(.degrees(showAll ? 180 : 0))
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(tokens.colors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(GitHubPressStyle())
                }
                EdgeCaption("Tap a key to preview it. Long-press for more.")
            }
        }
    }
}

/// One key: tap = preview; long-press = Copy URL / Open / Delete (Admin).
struct EdgeKeyRow: View {
    @ObservedObject var vm: EdgePushViewModel
    let key: EdgeListKey
    @Binding var preview: EdgePreview?
    @Environment(\.menuTokens) private var tokens
    @State private var confirmDelete = false
    @State private var deleteError: String?

    var body: some View {
        let busy = vm.fetchingKey == key.name || vm.deletingKeys.contains(key.name)
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Task { preview = await vm.fetchPreview(key.name) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(tokens.colors.textSecondary)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(key.name)
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundColor(tokens.colors.textPrimary)
                            .lineLimit(1).truncationMode(.middle)
                        let meta = vm.meta(key)
                        if !meta.isEmpty {
                            Text(meta).font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if busy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "eye")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(tokens.colors.chevron)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(GitHubPressStyle())
            .disabled(busy)

            if let deleteError {
                Text(deleteError)
                    .font(.system(size: 11)).foregroundColor(tokens.colors.destructive)
                    .padding(.horizontal, 10).padding(.bottom, 8)
            }
        }
        .edgeWell()
        .contextMenu {
            Button { Task { preview = await vm.fetchPreview(key.name) } } label: {
                Label("Preview", systemImage: "eye")
            }
            if let s = vm.url(for: key.name) {
                Button { UIPasteboard.general.string = s } label: { Label("Copy URL", systemImage: "doc.on.doc") }
                if let u = URL(string: s) {
                    Link(destination: u) { Label("Open in Safari", systemImage: "safari") }
                }
            }
            Button { UIPasteboard.general.string = key.name } label: { Label("Copy Key", systemImage: "key") }
            if vm.adminUnlocked {
                Divider()
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
            }
        }
        .confirmationDialog("Delete “\(key.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Key", role: .destructive) {
                Task {
                    let problem = await vm.adminDelete(key.name)
                    withAnimation { deleteError = problem }
                }
            }
        } message: {
            Text("The value is removed from KV. Links to it stop working.")
        }
    }
}

// MARK: - Admin

private struct EdgeAdminCard: View {
    @ObservedObject var vm: EdgePushViewModel
    @Environment(\.menuTokens) private var tokens

    var body: some View {
        EdgeCard("Admin", icon: vm.adminUnlocked ? "lock.open" : "lock.shield", tint: tokens.colors.accents.coral,
                 subtitle: vm.adminUnlocked ? "Unlocked on this device" : "Locked",
                 trailing: {
                     if vm.adminUnlocked { EdgeBadge("Unlocked", tokens.colors.accents.teal) }
                 }) {
            if !vm.adminUnlocked {
                HStack(spacing: 10) {
                    Image(systemName: "key")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(tokens.colors.textSecondary)
                        .frame(width: 20)
                    SecureField("", text: $vm.adminTokenInput,
                                prompt: Text("UPLOAD_TOKEN").foregroundColor(tokens.colors.textEyebrow))
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundColor(tokens.colors.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit { Task { await vm.adminUnlock() } }
                }
                .padding(12)
                .edgeWell()

                Button { Task { await vm.adminUnlock() } } label: {
                    EdgeActionLabel(vm.adminIsUnlocking ? "Checking…"
                                        : (vm.adminTokenInput.isEmpty && vm.hasStoredToken ? "Unlock with Saved Token" : "Unlock"),
                                    icon: "lock.open", kind: .primary, busy: vm.adminIsUnlocking,
                                    disabled: !canUnlock)
                }
                .buttonStyle(GitHubPressStyle())
                .disabled(vm.adminIsUnlocking || !canUnlock)

                if let err = vm.adminAuthError {
                    EdgeStatusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: err)
                }
                EdgeCaption(vm.hasStoredToken
                            ? "A token is saved in API Manager. Unlock checks it with the worker, or paste a new one."
                            : "The token is checked with the worker and saved in API Manager (Keychain, synced via keys.json when you Publish). It's sent with pushes, lists and deletes.")
            } else {
                HStack(spacing: 8) {
                    Button {
                        vm.showAdmin = true   // EdgeAdminView refreshes the list when it opens
                    } label: {
                        EdgeActionLabel("Open Admin Panel", icon: "list.bullet.rectangle", kind: .primary)
                    }
                    .buttonStyle(GitHubPressStyle())

                    Button { vm.adminLock() } label: {
                        EdgeActionLabel("Lock", icon: "lock", kind: .secondary)
                    }
                    .buttonStyle(GitHubPressStyle())
                    .frame(width: 110)
                }
                EdgeCaption("All keys with paging, filter, delete and JSON export. Lock forgets the token on this device.")
                APIKeyManagerRow(.edgePush)
            }
        }
        .animation(.snappy(duration: 0.3), value: vm.adminAuthError)
    }

    private var canUnlock: Bool {
        vm.baseURL != nil && (!vm.adminTokenInput.isEmpty || vm.hasStoredToken)
    }
}

// MARK: - Preview sheet

struct EdgePreviewSheet: View {
    let preview: EdgePreview
    let url: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuTokens) private var tokens
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        if preview.failed {
                            EdgeBadge("Failed", tokens.colors.accents.coral)
                        } else {
                            EdgeBadge("\(preview.milliseconds) ms", tokens.colors.accents.teal)
                            EdgeBadge(ByteCountFormatter.string(fromByteCount: Int64(preview.bytes), countStyle: .file),
                                      tokens.colors.accents.blue)
                        }
                        if preview.truncated { EdgeBadge("Truncated", tokens.colors.accents.amber) }
                        Spacer(minLength: 0)
                    }

                    Text(preview.content)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(preview.failed ? tokens.colors.destructive : tokens.colors.textPrimary)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .edgeWell()

                    if preview.truncated {
                        EdgeCaption("Showing the first 20,000 characters.")
                    }
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.vertical, 12)
            }
            .background(tokens.colors.background.ignoresSafeArea())
            .navigationTitle(preview.key)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        UIPasteboard.general.string = preview.content
                        withAnimation { copied = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { withAnimation { copied = false } }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .accessibilityLabel("Copy content")
                    if let url, let link = URL(string: url) {
                        ShareLink(item: link)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .tint(tokens.colors.accent)
        .preferredColorScheme(.dark)
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
    }
}
