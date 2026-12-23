//
//  AddonsModel.swift
//  Grim
//
//  State for the Add-ons screen (view lives in AddonsManagerView.swift).
//

import SwiftUI

/// An add-on configuration page to show in-app (AddonConfigureSheet).
struct AddonConfigureTarget: Identifiable, Hashable {
    var id: URL { page }
    let page: URL
    let title: String
    /// Installed add-on the configured link replaces (nil: a new install).
    let replacing: URL?
}

@MainActor
@Observable
final class AddonsModel {
    private(set) var addons: [AddonInfo] = []
    private(set) var isLoading = true
    private(set) var isInstalling = false
    private(set) var isRefreshing = false
    private(set) var errorMessage: String?
    private(set) var statusMessage: String?
    private(set) var didChange = false
    private(set) var needsCatalogReload = false
    private(set) var updates: [URL: AddonUpdate] = [:]
    /// Set when an install failed because the add-on must be configured first.
    private(set) var configureURL: URL?
    private(set) var configureName: String?
    /// The configuration page being shown in-app.
    var configureTarget: AddonConfigureTarget?
    private(set) var plugins: [AddonInfo] = []
    private(set) var pluginScrapers: [URL: [PluginScraperInfo]] = [:]
    private(set) var isInstallingPlugin = false
    private(set) var pluginError: String?
    /// Items (add-on or plugin manifest links) being refreshed individually.
    private(set) var refreshing: Set<URL> = []
    /// Short per-item result ("Up to date", "Updated v1 → v2", "Couldn't reach"); clears itself.
    private(set) var notes: [URL: String] = [:]

    private let client: QrmziClient

    init(client: QrmziClient = .shared) { self.client = client }

    func load() async {
        addons = await client.addons()
        plugins = await client.plugins()
        var providers: [URL: [PluginScraperInfo]] = [:]
        for p in plugins where p.isLoaded { providers[p.manifestURL] = await client.pluginScrapers(manifestURL: p.manifestURL) }
        pluginScrapers = providers
        updates = await client.recentUpdates()
        isLoading = false
    }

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

    /// Refreshes a single add-on or plugin repo.
    func refreshOne(_ item: AddonInfo, isPlugin: Bool) async {
        let url = item.manifestURL
        guard !refreshing.contains(url) else { return }
        refreshing.insert(url)
        defer { refreshing.remove(url) }

        let note: String
        if isPlugin {
            let ok = await client.refreshPlugin(manifestURL: url)
            plugins = await client.plugins()
            if ok { pluginScrapers[url] = await client.pluginScrapers(manifestURL: url) }
            note = ok ? "Up to date" : "Couldn't reach"
        } else {
            let r = await client.refreshAddon(manifestURL: url)
            addons = await client.addons()
            updates = await client.recentUpdates()
            needsCatalogReload = true
            note = !r.ok ? "Couldn't reach" : (r.update.map { "Updated \($0.text)" } ?? "Up to date")
        }
        flash(note, for: url)
    }

    private func flash(_ note: String, for url: URL) {
        notes[url] = note
        Task {
            try? await Task.sleep(for: .seconds(4))
            if notes[url] == note { notes[url] = nil }
        }
    }

    func install(_ text: String) async -> Bool {
        isInstalling = true
        errorMessage = nil
        configureURL = nil
        configureName = nil
        defer { isInstalling = false }
        do {
            try await client.addAddon(from: text)
            didChange = true
            await load()
            return true
        } catch {
            if case AddonError.needsConfiguration(let name) = error, let manifest = try? QrmziClient.normalize(text) {
                configureURL = AddonManifest.configurePage(for: manifest)
                configureName = name
                errorMessage = "\(name) needs to be set up first. Configure it here, and Grim installs the configured link."
                // Open the page in-app right away.
                configureTarget = AddonConfigureTarget(page: configureURL!, title: name, replacing: nil)
            } else {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    // MARK: Configuration

    /// Re-opens the configuration page from the last failed install.
    func presentPendingConfigure() {
        guard let configureURL else { return }
        configureTarget = AddonConfigureTarget(page: configureURL, title: configureName ?? "Add-on", replacing: nil)
    }

    /// Configuration page of an installed add-on. The configured link replaces it (same place, same on/off).
    func configure(_ item: AddonInfo) {
        configureTarget = AddonConfigureTarget(page: AddonManifest.configurePage(for: item.manifestURL),
                                               title: item.name, replacing: item.manifestURL)
    }

    /// Installs the link caught on a configuration page. Returns true on success.
    @discardableResult
    func installConfigured(_ link: URL, replacing old: URL?) async -> Bool {
        guard let old else {
            let ok = await install(link.absoluteString)
            if ok { configureURL = nil; configureName = nil }
            return ok
        }
        refreshing.insert(old)
        defer { refreshing.remove(old) }
        do {
            try await client.replaceAddon(old, with: link.absoluteString)
            didChange = true
            needsCatalogReload = true
            await load()
            let new = (try? QrmziClient.normalize(link.absoluteString)) ?? link
            // Progress, favorites, posters… are stored under the link: take them along.
            StreamingHub.shared.moveAddon(from: old.absoluteString, to: new.absoluteString)
            flash("Configured", for: new)
            return true
        } catch {
            flash("Couldn't apply: \(error.localizedDescription)", for: old)
            return false
        }
    }

    // MARK: Plugins

    func installPlugin(_ text: String) async -> Bool {
        isInstallingPlugin = true
        pluginError = nil
        defer { isInstallingPlugin = false }
        do {
            try await client.addPlugin(from: text)
            NotificationCenter.default.post(name: .streamSyncDirty, object: nil)
            await load()
            return true
        } catch {
            pluginError = error.localizedDescription
            return false
        }
    }

    func setProvider(_ info: PluginScraperInfo, _ on: Bool) async {
        PluginHost.setScraperEnabled(info.repo, info.scraper.id, on)
        pluginScrapers[info.repo] = await client.pluginScrapers(manifestURL: info.repo)
    }

    func removePlugin(_ plugin: AddonInfo) async {
        await client.removePlugin(manifestURL: plugin.manifestURL)
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)
        await load()
    }

    func setPluginEnabled(_ plugin: AddonInfo, _ on: Bool) async {
        await client.setPluginEnabled(on, manifestURL: plugin.manifestURL)
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)
        await load()
    }

    // MARK: Add-ons

    func remove(_ addon: AddonInfo) async {
        await client.removeAddon(manifestURL: addon.manifestURL)
        didChange = true
        await load()
    }

    func move(_ addon: AddonInfo, by offset: Int) async {
        await client.moveAddon(manifestURL: addon.manifestURL, by: offset)
        didChange = true
        await load()
    }

    func setEnabled(_ addon: AddonInfo, _ on: Bool) async {
        await client.setEnabled(on, manifestURL: addon.manifestURL)
        didChange = true
        await load()
    }
}
