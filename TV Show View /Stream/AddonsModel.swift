//
//  AddonsModel.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  AddonsManagerView.swift
//  Install add-ons by manifest link, enable / disable them, remove them, refresh them.
//

import SwiftUI

@MainActor
@Observable
final class AddonsModel {
    private(set) var addons: [AddonInfo] = []
    private(set) var isLoading = true
    private(set) var isInstalling = false
    private(set) var isRefreshing = false
    private(set) var errorMessage: String?
    /// Result of the last manual refresh ("All add-ons are up to date." / "2 add-ons updated.").
    private(set) var statusMessage: String?
    private(set) var didChange = false
    /// A refresh may have changed catalogs, so Discover should reload when this screen closes.
    private(set) var needsCatalogReload = false
    /// Version changes found since launch, by manifest link.
    private(set) var updates: [URL: AddonUpdate] = [:]
    /// Set when an add-on needs configuring first: the add-on's own configure page.
    private(set) var configureURL: URL?

    private let client: QrmziClient

    init(client: QrmziClient = .shared) { self.client = client }

    func load() async {
        addons = await client.addons()
        updates = await client.recentUpdates()
        isLoading = false
    }

    /// Re-fetches every add-on's manifest, then reloads the list.
    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        statusMessage = nil
        defer { isRefreshing = false }
        let found = await client.refreshAddons()
        needsCatalogReload = true
        await load()
        let failed = addons.filter { !$0.isLoaded }.count
        var parts: [String] = []
        parts.append(found.isEmpty ? "All add-ons are up to date." : "\(found.count) add-on\(found.count == 1 ? "" : "s") updated.")
        if failed > 0 { parts.append("\(failed) couldn't be reached.") }
        statusMessage = parts.joined(separator: " ")
    }

    func install(_ text: String) async -> Bool {
        isInstalling = true
        errorMessage = nil
        configureURL = nil
        defer { isInstalling = false }
        do {
            try await client.addAddon(from: text)
            didChange = true
            await load()
            return true
        } catch {
            errorMessage = error.localizedDescription
            if case AddonError.needsConfiguration = error, let manifest = try? QrmziClient.normalize(text) {
                configureURL = manifest.deletingLastPathComponent().appendingPathComponent("configure")
            }
            return false
        }
    }

    func remove(_ addon: AddonInfo) async {
        await client.removeAddon(manifestURL: addon.manifestURL)
        didChange = true
        await load()
    }

    func setEnabled(_ addon: AddonInfo, _ on: Bool) async {
        await client.setEnabled(on, manifestURL: addon.manifestURL)
        didChange = true
        await load()
    }
}

struct AddonsManagerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(StreamingHub.self) private var hub
    @Environment(\.openURL) private var openURL
    @State private var model = AddonsModel()
    @State private var urlText = ""
    @State private var removeTarget: AddonInfo?

    var body: some View {
        BSScreen(
            eyebrow: "STREAMING · ADD-ONS",
            title: "Add-ons",
            backLabel: "Done",
            backSymbol: "chevron.down",
            onBack: { dismiss() }
        ) {
            installSection
            if let message = model.errorMessage {
                Text(message).font(.system(size: 13)).foregroundColor(BS.red).padding(.horizontal, 4)
                if let url = model.configureURL {
                    Button { openURL(url) } label: {
                        Text("Open Configuration Page")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(BS.link)
                            .padding(.horizontal, 4)
                    }
                }
            }
            refreshSection
            installedSection
        }
        .task { await model.load() }
        .refreshable { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .streamAddonsImported)) { _ in
            Task { await model.load() }
        }
        .onDisappear {
            if model.didChange || model.needsCatalogReload { hub.catalogVersion += 1 }
            if model.didChange {
                NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
            }
        }
        .confirmationDialog(
            "Remove \"\(removeTarget?.name ?? "add-on")\"?",
            isPresented: Binding(get: { removeTarget != nil }, set: { if !$0 { removeTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let target = removeTarget { Task { await model.remove(target) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .preferredColorScheme(.dark)
    }

    private var installSection: some View {
        BSSection(title: "Install", footer: "Paste an add-on manifest link (…/manifest.json). stremio:// links work too.") {
            TextField("", text: $urlText, prompt: Text("https://…/manifest.json").foregroundColor(BS.tertiary))
                .font(.system(size: 15, design: .monospaced))
                .foregroundColor(.white)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
            BSDivider()
            BSActionRow(title: "Paste from Clipboard") {
                if let clip = UIPasteboard.general.string { urlText = clip }
            }
            BSDivider()
            BSActionRow(
                title: model.isInstalling ? "Installing…" : "Install Add-on",
                isDisabled: urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isInstalling,
                trailing: model.isInstalling ? AnyView(ProgressView().tint(.white)) : nil
            ) {
                Task { if await model.install(urlText) { urlText = "" } }
            }
        }
    }

    @ViewBuilder private var refreshSection: some View {
        if !model.isLoading, !model.addons.isEmpty {
            BSSection(
                title: "Updates",
                footer: model.statusMessage ?? "Add-ons also refresh by themselves when you return to the app after 6 hours. Pull down to refresh."
            ) {
                BSActionRow(
                    title: model.isRefreshing ? "Refreshing…" : "Refresh Add-ons",
                    isDisabled: model.isRefreshing,
                    trailing: model.isRefreshing ? AnyView(ProgressView().tint(.white)) : nil
                ) {
                    Task { await model.refresh() }
                }
            }
        }
    }

    @ViewBuilder private var installedSection: some View {
        if model.isLoading {
            ProgressView().tint(.white).frame(maxWidth: .infinity)
        } else if model.addons.isEmpty {
            BSEmpty(symbol: "puzzlepiece.extension.fill", text: "No add-ons installed")
        } else {
            BSSection(title: "Installed", footer: "Press and hold to remove.") {
                ForEach(Array(model.addons.enumerated()), id: \.element.manifestURL) { index, addon in
                    if index > 0 { BSDivider() }
                    row(addon)
                }
            }
        }
    }

    private func row(_ addon: AddonInfo) -> some View {
        HStack(spacing: 12) {
            logo(addon)
            VStack(alignment: .leading, spacing: 2) {
                Text(addon.name)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(subtitle(addon))
                    .font(.system(size: 12))
                    .foregroundColor(addon.isLoaded ? BS.secondary : .orange)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { addon.enabled },
                set: { on in Task { await model.setEnabled(addon, on) } }
            ))
            .labelsHidden()
            .tint(BS.toggleTint)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contextMenu {
            Button(role: .destructive) { removeTarget = addon } label: { Label("Remove", systemImage: "trash") }
        }
    }

    private func subtitle(_ addon: AddonInfo) -> String {
        guard addon.isLoaded else { return "Couldn't load. Check the link or your connection." }
        var bits: [String] = []
        if let u = model.updates[addon.manifestURL] { bits.append("Updated \(u.text)") }
        else if let v = addon.version { bits.append("v\(v)") }
        if !addon.types.isEmpty { bits.append(addon.types.joined(separator: ", ")) }
        if let d = addon.description, !d.isEmpty { bits.append(d) }
        return bits.joined(separator: " · ")
    }

    private func logo(_ addon: AddonInfo) -> some View {
        PosterImage(url: addon.logo, title: addon.name)
            .frame(width: 42, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}
