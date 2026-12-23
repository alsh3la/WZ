//
//  QrmziClient.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  QrmziClient.swift
//  Multi-addon front for AddonClient. PlaybackEngine expects this type
//  (it was missing from ADD_on.zip), so it is written here from the engine's
//  call sites: streams(for:) and invalidateStreams(for:).
//

import Foundation

public typealias QrmziError = AddonError

/// An add-on whose manifest version changed after a refresh.
public struct AddonUpdate: Sendable, Hashable {
    public let manifestURL: URL
    public let oldVersion: String?
    public let newVersion: String?

    /// "v1.2 → v1.3" (or just "v1.3" when the old version is unknown).
    public var text: String {
        switch (oldVersion, newVersion) {
        case let (o?, n?): return "v\(o) → v\(n)"
        case let (nil, n?): return "v\(n)"
        default: return "updated"
        }
    }
}

/// A plugin's manifest link and on/off state, as stored locally and carried in the Drive backup.
public struct PluginLink: Codable, Sendable, Hashable {
    public var url: URL
    public var enabled: Bool
}

/// Progressive Discover feed from `QrmziClient.discoverStream`.
public enum DiscoverEvent: Sendable {
    /// One add-on's catalogs (add-on position `order`), announced the moment its manifest answers.
    case rows(order: Int, refs: [CatalogRef])
    /// First page of one catalog (`refID` = `CatalogRef.id`); empty when it failed or has nothing.
    case items(refID: String, items: [CatalogItem])
    /// The previous run's first page of that catalog, from disk. Paint it now; `items` replaces it when the network answers.
    case stale(refID: String, items: [CatalogItem])
    /// That catalog failed (not "empty"); `message` is short and user-facing.
    case failed(refID: String, message: String)
    /// An enabled add-on's manifest couldn't be loaded at all.
    case offline(name: String)
}

public actor QrmziClient {
    public static let shared = QrmziClient()

    private struct Saved: Codable { var url: URL; var enabled: Bool }

    private struct Loaded: Sendable {
        let url: URL
        let enabled: Bool
        let client: AddonClient
        let manifest: AddonManifest?
    }

    /// Add-ons and plugins live in GrimStore (`StoreKey.addons` / `.plugins`).
    private let store: GrimStore
    private var saved: [Saved]
    private var clients: [URL: AddonClient] = [:]
    private var byManifestID: [String: AddonClient] = [:]
    /// Manifests are revalidated in the background at first use after launch (they start from the disk copy), so "now" is a correct starting point.
    private var lastRefresh = Date()
    private var refreshing = false
    /// Version changes found by refreshes since launch (shown in the Add-ons screen).
    private var updates: [URL: AddonUpdate] = [:]
    /// Plugins: stream-only providers kept apart from add-ons (not in Discover, search, auto-play or failover).
    private var pluginSaved: [Saved] = []
    /// The pre-GrimStore UserDefaults key of the plugin list (still read once by the migration).
    static let pluginKey = "qrmzi.plugins.v1"

    public init(store: GrimStore = .shared) {
        self.store = store
        saved = store.load([Saved].self, .addons) ?? []
        pluginSaved = store.load([Saved].self, .plugins) ?? []
    }

    // MARK: Add-ons

    public func addons() async -> [AddonInfo] {
        var out: [AddonInfo] = []
        for l in await loadAll() {
            let m = l.manifest
            var info = AddonInfo(
                id: m?.id ?? l.url.absoluteString, name: m?.name ?? l.url.host ?? "Add-on",
                version: m?.version, description: m?.description, logo: .lenientSecure(m?.logo),
                manifestURL: l.url, enabled: l.enabled, isLoaded: m != nil,
                resources: m?.resources.map(\.name) ?? [], types: m?.types ?? []
            )
            info.status = m == nil ? .unreachable : await client(for: l.url).status()
            info.configurable = m?.behaviorHints?.configurable == true || m?.behaviorHints?.configurationRequired == true
            out.append(info)
        }
        return out
    }

    /// Short user-facing reason for a failed request.
    static func describe(_ error: Error) -> String {
        if let e = error as? URLError {
            switch e.code {
            case .timedOut: return "Timed out"
            case .notConnectedToInternet, .networkConnectionLost: return "No connection"
            default: return "Can't reach add-on"
            }
        }
        if case AddonError.http(let code) = error { return "Server error \(code)" }
        return "Couldn't load"
    }

    // MARK: Refresh

    /// Re-fetches every manifest (all in parallel) and returns the add-ons whose version changed.
    /// A manifest that fails to download keeps its last good copy, so a refresh can't break a working add-on.
    @discardableResult
    public func refreshAddons() async -> [AddonUpdate] {
        guard !refreshing else { return [] }   // one refresh at a time
        refreshing = true
        lastRefresh = Date()
        defer { refreshing = false }

        let pairs = saved.map { ($0.url, client(for: $0.url)) }
        var found: [AddonUpdate] = []
        await withTaskGroup(of: AddonUpdate?.self) { group in
            for (url, c) in pairs {
                group.addTask {
                    let old = (try? await c.manifest())?.version
                    guard let fresh = try? await c.manifest(refresh: true) else { return nil }
                    guard let new = fresh.version, let old, new != old else { return nil }
                    return AddonUpdate(manifestURL: url, oldVersion: old, newVersion: new)
                }
            }
            for await u in group { if let u { found.append(u) } }
        }
        for u in found { updates[u.manifestURL] = u }
        return found
    }

    /// Re-fetches ONE add-on's manifest. `ok` is false when it couldn't be downloaded (last good copy is kept).
    public func refreshAddon(manifestURL: URL) async -> (ok: Bool, update: AddonUpdate?) {
        guard saved.contains(where: { $0.url == manifestURL }) else { return (false, nil) }
        let c = client(for: manifestURL)
        let old = (try? await c.manifest())?.version
        guard let fresh = try? await c.manifest(refresh: true) else { return (false, nil) }
        guard let new = fresh.version, let old, new != old else { return (true, nil) }
        let u = AddonUpdate(manifestURL: manifestURL, oldVersion: old, newVersion: new)
        updates[manifestURL] = u
        return (true, u)
    }

    /// Re-fetches ONE plugin repo's manifest.
    public func refreshPlugin(manifestURL: URL) async -> Bool {
        (try? await PluginHost.shared.manifest(manifestURL, refresh: true)) != nil
    }

    /// Refreshes only when the last refresh is older than `maxAge` (default 6 hours).
    @discardableResult
    public func refreshAddonsIfStale(maxAge: TimeInterval = 6 * 3600) async -> [AddonUpdate] {
        guard Date().timeIntervalSince(lastRefresh) >= maxAge else { return [] }
        return await refreshAddons()
    }

    public func recentUpdates() -> [URL: AddonUpdate] { updates }

    /// Accepts https://, stremio:// or a bare host path; appends /manifest.json when missing.
    public func addAddon(from text: String) async throws {
        let url = try Self.normalize(text)
        if saved.contains(where: { $0.url == url }) { throw AddonError.alreadyInstalled }
        let candidate = AddonClient(manifestURL: url)
        let manifest = try await candidate.manifest(refresh: true)
        guard !manifest.resources.isEmpty else { throw AddonError.invalidManifest("It provides no resources.") }
        if manifest.behaviorHints?.configurationRequired == true { throw AddonError.needsConfiguration(manifest.name) }
        guard !saved.contains(where: { $0.url == url }) else { return }
        clients[url] = candidate
        saved.append(Saved(url: url, enabled: true))
        persist()
    }

    /// Swaps an installed add-on for its re-configured link, in the same position and on/off state.
    /// The new link is checked like a fresh install first; on any error nothing changes.
    public func replaceAddon(_ old: URL, with text: String) async throws {
        let url = try Self.normalize(text)
        guard saved.contains(where: { $0.url == old }) else { return try await addAddon(from: text) }
        if url == old {   // same link: just reload it
            _ = try await client(for: old).manifest(refresh: true)
            return
        }
        if saved.contains(where: { $0.url == url }) { throw AddonError.alreadyInstalled }
        let candidate = AddonClient(manifestURL: url)
        let manifest = try await candidate.manifest(refresh: true)
        guard !manifest.resources.isEmpty else { throw AddonError.invalidManifest("It provides no resources.") }
        if manifest.behaviorHints?.configurationRequired == true { throw AddonError.needsConfiguration(manifest.name) }
        // Re-find it: the list may have changed while the manifest was loading (actor reentrancy).
        guard let j = saved.firstIndex(where: { $0.url == old }) else { return }
        saved[j] = Saved(url: url, enabled: saved[j].enabled)
        clients[old] = nil
        byManifestID[old.absoluteString] = nil
        updates[old] = nil
        AddonDiskCache.remove(old)
        clients[url] = candidate
        persist()
    }

    /// Installed add-ons (manifest link + on/off), for Drive sync.
    public func exportAddons() throws -> Data {
        guard !saved.isEmpty else { throw DriveSyncError.nothingToUpload("Stream Add-ons") }
        return try JSONEncoder().encode(saved)
    }

    /// Adds add-ons that exist on Drive but not here; local ones and their on/off state are kept.
    /// Reads this app's own export, a Stremio-style list (`transportUrl` / `url` objects, or an
    /// `addons` array), a plain JSON array of links, or a text file with one link per line.
    /// Returns how many add-ons were added.
    public func mergeAddons(from data: Data) throws -> Int {
        var incoming: [Saved] = []

        if let list = try? JSONDecoder().decode([Saved].self, from: data) {
            incoming = list
        } else if let object = try? JSONSerialization.jsonObject(with: data) {
            func collect(_ any: Any) {
                if let array = any as? [Any] {
                    array.forEach(collect)
                } else if let text = any as? String {
                    if let u = try? Self.normalize(text) { incoming.append(Saved(url: u, enabled: true)) }
                } else if let dict = any as? [String: Any] {
                    if let t = (dict["transportUrl"] ?? dict["url"] ?? dict["manifestUrl"]) as? String,
                       let u = try? Self.normalize(t) {
                        incoming.append(Saved(url: u, enabled: (dict["enabled"] as? Bool) ?? true))
                    } else if let nested = dict["addons"] {
                        collect(nested)
                    }
                }
            }
            collect(object)
        } else if let text = String(data: data, encoding: .utf8) {
            for line in text.split(whereSeparator: \.isNewline) {
                if let u = try? Self.normalize(String(line)) { incoming.append(Saved(url: u, enabled: true)) }
            }
        }
        guard !incoming.isEmpty else { throw AddonError.invalidManifest("the Drive file has no add-ons in it.") }

        func key(_ u: URL) -> String { ((try? Self.normalize(u.absoluteString)) ?? u).absoluteString.lowercased() }
        var known = Set(saved.map { key($0.url) })
        var added = 0
        for r in incoming where known.insert(key(r.url)).inserted {
            saved.append(r)
            added += 1
        }
        if added > 0 { persist() }
        return added
    }

    public func removeAddon(manifestURL: URL) {
        saved.removeAll { $0.url == manifestURL }
        clients[manifestURL] = nil
        byManifestID[manifestURL.absoluteString] = nil
        updates[manifestURL] = nil
        AddonDiskCache.remove(manifestURL)
        persist()
    }

    /// `link` = the add-on id used in stored keys (its manifest link).
    public func isInstalled(_ link: String) -> Bool { saved.contains { $0.url.absoluteString == link } }

    public func setEnabled(_ enabled: Bool, manifestURL: URL) {
        guard let i = saved.firstIndex(where: { $0.url == manifestURL }) else { return }
        saved[i].enabled = enabled
        persist()
    }

    /// Moves an add-on up (-1) or down (+1) in the saved list. The order decides rail order and result tie-breaks.
    public func moveAddon(manifestURL: URL, by offset: Int) {
        guard let i = saved.firstIndex(where: { $0.url == manifestURL }) else { return }
        let j = i + offset
        guard saved.indices.contains(j) else { return }
        saved.swapAt(i, j)
        persist()
    }

    // MARK: Plugins (Nuvio-style provider repositories, see PluginRuntime.swift)

    public func hasEnabledPlugins() -> Bool { pluginSaved.contains { $0.enabled } }

    /// One entry per installed repo (name, version and "N providers" come from its manifest).
    func plugins() async -> [AddonInfo] {
        let links = pluginSaved
        var manifests = [PluginManifest?](repeating: nil, count: links.count)
        await withTaskGroup(of: (Int, PluginManifest?).self) { group in
            for (i, link) in links.enumerated() {
                let url = link.url
                group.addTask { (i, try? await PluginHost.shared.manifest(url)) }
            }
            for await (i, m) in group { manifests[i] = m }
        }
        return links.enumerated().map { i, link in
            let m = manifests[i]
            let count = m?.providers.count
            return AddonInfo(
                id: link.url.absoluteString, name: m?.name ?? link.url.host ?? "Plugin",
                version: m?.version,
                description: count.map { "\($0) provider\($0 == 1 ? "" : "s")" },
                logo: nil, manifestURL: link.url, enabled: link.enabled, isLoaded: m != nil,
                resources: ["stream"], types: []
            )
        }
    }

    /// The providers of one repo, with the user's on/off choices applied.
    func pluginScrapers(manifestURL: URL) async -> [PluginScraperInfo] {
        guard let m = try? await PluginHost.shared.manifest(manifestURL) else { return [] }
        let state = PluginHost.scraperState()
        return m.providers.map {
            PluginScraperInfo(repo: manifestURL, scraper: $0,
                              enabled: state[PluginHost.stateKey(manifestURL, $0.id)] ?? ($0.enabled ?? true))
        }
    }

    /// Install by repo manifest link (also GitHub blob / repo links). Needs plugin-polyfills.js in the app.
    public func addPlugin(from text: String) async throws {
        guard PluginHost.polyfillsAvailable() else { throw PluginError.missingPolyfills }
        let url = try PluginHost.normalizeRepo(text)
        if pluginSaved.contains(where: { $0.url == url }) { throw AddonError.alreadyInstalled }
        let manifest: PluginManifest
        do { manifest = try await PluginHost.shared.manifest(url, refresh: true) }
        catch is DecodingError { throw AddonError.invalidManifest("That isn't a plugin repository manifest.") }
        guard !manifest.providers.isEmpty else { throw AddonError.invalidManifest("It lists no providers.") }
        guard !pluginSaved.contains(where: { $0.url == url }) else { return }
        pluginSaved.append(Saved(url: url, enabled: true))
        persistPlugins()
    }

    /// Adds plugins that exist on Drive but not here; local ones and their on/off state are kept.
    @discardableResult
    public func mergePlugins(_ incoming: [PluginLink]) -> Int {
        func key(_ u: URL) -> String { ((try? Self.normalize(u.absoluteString)) ?? u).absoluteString.lowercased() }
        var known = Set(pluginSaved.map { key($0.url) })
        var added = 0
        for r in incoming where known.insert(key(r.url)).inserted {
            pluginSaved.append(Saved(url: r.url, enabled: r.enabled))
            added += 1
        }
        if added > 0 { persistPlugins() }
        return added
    }

    public func removePlugin(manifestURL: URL) {
        pluginSaved.removeAll { $0.url == manifestURL }
        persistPlugins()
    }

    public func setPluginEnabled(_ enabled: Bool, manifestURL: URL) {
        guard let i = pluginSaved.firstIndex(where: { $0.url == manifestURL }) else { return }
        pluginSaved[i].enabled = enabled
        persistPlugins()
    }

    /// Runs every enabled provider of every enabled repo for this episode (6 at a time) and yields each
    /// provider's streams as soon as it answers. Tagged `isPlugin`. Finishes when all have answered.
    public func pluginStreamBatches(for episode: Episode) -> AsyncStream<[StreamSource]> {
        let repos = pluginSaved.filter(\.enabled).map(\.url)
        return AsyncStream { continuation in
            guard !repos.isEmpty else { continuation.finish(); return }
            let task = Task {
                if let target = await PluginHost.shared.tmdbTarget(for: episode) {
                    let state = PluginHost.scraperState()
                    var jobs: [(URL, PluginManifest.Scraper)] = []
                    for repo in repos {
                        guard let m = try? await PluginHost.shared.manifest(repo) else { continue }
                        for s in m.providers where PluginHost.eligible(s, repo: repo, mediaType: target.type, state: state) {
                            jobs.append((repo, s))
                        }
                    }
                    let isTV = target.type == "tv"
                    let season: Int? = isTV ? episode.season : nil
                    let number: Int? = isTV ? episode.number : nil
                    await withTaskGroup(of: [StreamSource].self) { group in
                        var next = 0
                        func addNext() {
                            guard next < jobs.count, !Task.isCancelled else { return }
                            let (repo, scraper) = jobs[next]
                            next += 1
                            group.addTask {
                                await PluginHost.shared.streams(repo: repo, scraper: scraper, tmdbID: target.id,
                                                                mediaType: target.type, season: season, episode: number)
                            }
                        }
                        for _ in 0..<6 { addNext() }
                        for await batch in group {
                            if !batch.isEmpty { continuation.yield(batch) }
                            addNext()
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func persistPlugins() {
        store.save(pluginSaved, .plugins)
    }

    // MARK: Catalogs

    /// Catalogs that can be listed without a query.
    public func catalogs() async -> [CatalogRef] { await refs { $0.isBrowsable } }

    public func items(in ref: CatalogRef, skip: Int = 0, genre: String? = nil, bypassCache: Bool = false) async throws -> [CatalogItem] {
        guard let c = client(forAddonID: ref.addonID) else { throw AddonError.notFound }
        return try await c.catalog(type: ref.type, id: ref.catalogID, skip: skip, genre: genre, bypassCache: bypassCache)
    }

    /// Searches up to 12 search-capable catalogs in parallel; results keep addon order, deduplicated.
    /// `mergeAcrossAddons: false` (Linked Source picker) keeps the same id when two add-ons list it, and searches up
    /// to 24 catalogs, so add-ons with many catalogs are all asked.
    public func search(_ query: String, mergeAcrossAddons: Bool = true) async -> [CatalogItem] {
        var buckets: [(order: Int, items: [CatalogItem])] = []
        for await b in searchBatches(query, mergeAcrossAddons: mergeAcrossAddons) { buckets.append(b) }
        return Self.mergeResults(buckets, query: query, mergeAcrossAddons: mergeAcrossAddons)
    }

    /// Progressive search: every enabled add-on loads its own manifest, then its search-capable catalogs are asked
    /// right away, and each catalog's items are yielded the moment IT answers. A slow or dead add-on can't hold up
    /// the others. `order` (add-on position, then catalog position) lets `mergeResults` restore add-on order.
    /// Catalogs asked in total: 12 (24 when `mergeAcrossAddons` is false), first come first served.
    public func searchBatches(_ query: String, mergeAcrossAddons: Bool = true) -> AsyncStream<(order: Int, items: [CatalogItem])> {
        let cap = mergeAcrossAddons ? 12 : 24
        let jobs: [(Int, AddonClient)] = saved.enumerated().compactMap { pair in
            pair.element.enabled ? (pair.offset, client(for: pair.element.url)) : nil
        }
        return AsyncStream { continuation in
            guard !jobs.isEmpty else { continuation.finish(); return }
            let task = Task {
                await withTaskGroup(of: SearchPart.self) { group in
                    for (i, c) in jobs {
                        group.addTask {
                            let m = try? await c.manifest()
                            return SearchPart.manifest(i, c, m)
                        }
                    }
                    var budget = cap
                    for await part in group {
                        switch part {
                        case let .manifest(i, c, m):
                            guard let m else { break }
                            for (j, cat) in (m.catalogs ?? []).enumerated() where cat.supportsSearch && budget > 0 {
                                budget -= 1
                                let type = cat.type, cid = cat.id
                                group.addTask {
                                    let items = (try? await c.catalog(type: type, id: cid, search: query)) ?? []
                                    return SearchPart.items(i * 1000 + j, items)
                                }
                            }
                        case let .items(order, items):
                            if !items.isEmpty { continuation.yield((order: order, items: items)) }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private enum SearchPart: Sendable {
        case manifest(Int, AddonClient, AddonManifest?)
        case items(Int, [CatalogItem])
    }

    /// Orders the buckets from `searchBatches` by add-on position, dedupes, and ranks.
    static func mergeResults(_ buckets: [(order: Int, items: [CatalogItem])], query: String, mergeAcrossAddons: Bool) -> [CatalogItem] {
        var seen = Set<String>()
        let unique = buckets.sorted { $0.order < $1.order }.flatMap { $0.items }.filter {
            seen.insert(mergeAcrossAddons ? "\($0.type)|\($0.itemID)" : "\($0.addonID)|\($0.type)|\($0.itemID)").inserted
        }
        return ranked(unique, for: query)
    }

    // MARK: Progressive Discover

    /// Home-screen feed: each add-on's catalogs are announced as soon as ITS manifest answers (`rows`), then their
    /// first pages stream in (`items`, 6 catalogs in flight). At most `perAddon` catalogs per add-on, `total` overall.
    /// `bypassCache` (pull-to-refresh) skips the catalog memory cache so first pages are fetched fresh.
    public func discoverStream(perAddon: Int = 4, total: Int = 40, parallel: Int = 6, bypassCache: Bool = false) -> AsyncStream<DiscoverEvent> {
        let jobs: [(Int, URL, AddonClient)] = saved.enumerated().compactMap { pair in
            pair.element.enabled ? (pair.offset, pair.element.url, client(for: pair.element.url)) : nil
        }
        return AsyncStream { continuation in
            guard !jobs.isEmpty else { continuation.finish(); return }
            let task = Task {
                await withTaskGroup(of: DiscoverPart.self) { group in
                    for (i, url, c) in jobs {
                        group.addTask {
                            let m = try? await c.manifest()
                            return DiscoverPart.manifest(i, url, c, m)
                        }
                    }
                    var pending: [(CatalogRef, AddonClient)] = []
                    var inFlight = 0
                    var accepted = 0
                    for await part in group {
                        switch part {
                        case let .manifest(i, url, c, m):
                            if m == nil { continuation.yield(.offline(name: url.host ?? url.absoluteString)) }
                            if let m {
                                var refs: [CatalogRef] = []
                                for cat in m.catalogs ?? [] where cat.isBrowsable {
                                    guard refs.count < perAddon, accepted + refs.count < total else { break }
                                    refs.append(CatalogRef(addonID: url.absoluteString, addonName: m.name, type: cat.type,
                                                           catalogID: cat.id, title: cat.name ?? cat.id,
                                                           supportsSearch: cat.supportsSearch, supportsSkip: cat.supportsSkip,
                                                           genres: cat.genres))
                                }
                                accepted += refs.count
                                if !refs.isEmpty {
                                    continuation.yield(.rows(order: i, refs: refs))
                                    for ref in refs {
                                        if let cached = await c.cachedFirstPage(type: ref.type, id: ref.catalogID) {
                                            continuation.yield(.stale(refID: ref.id, items: cached))
                                        }
                                    }
                                    pending.append(contentsOf: refs.map { ($0, c) })
                                }
                            }
                        case let .items(refID, items, failure):
                            inFlight -= 1
                            if let failure { continuation.yield(.failed(refID: refID, message: failure)) }
                            else { continuation.yield(.items(refID: refID, items: items)) }
                        }
                        while inFlight < parallel, !pending.isEmpty {
                            let (ref, c) = pending.removeFirst()
                            inFlight += 1
                            group.addTask {
                                do {
                                    let items = try await c.catalog(type: ref.type, id: ref.catalogID, bypassCache: bypassCache)
                                    return DiscoverPart.items(ref.id, items, nil)
                                } catch {
                                    return DiscoverPart.items(ref.id, [], QrmziClient.describe(error))
                                }
                            }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private enum DiscoverPart: Sendable {
        case manifest(Int, URL, AddonClient, AddonManifest?)
        case items(String, [CatalogItem], String?)   // last = failure message
    }

    // MARK: Detail and streams

    public func detail(for item: CatalogItem) async throws -> MediaDetail {
        var lastError: Error = AddonError.notFound
        var tried = Set<String>()
        if let c = client(forAddonID: item.addonID) {
            tried.insert(item.addonID)
            do { return try await c.detail(type: item.type, id: item.itemID) }
            catch {
                lastError = error
                // The title's own add-on serves meta for it but failed: report that, don't open another add-on's title.
                let servesMeta = (try? await c.manifest())?.supports("meta", type: item.type, id: item.itemID) ?? false
                if servesMeta { throw error }
            }
        }
        // Fallback: the other enabled add-ons are asked in parallel, each loading its own manifest; the first
        // one that serves meta for this id AND succeeds wins, so a dead add-on can't hold the others up.
        let others = saved.filter { $0.enabled && !tried.contains($0.url.absoluteString) }.map { client(for: $0.url) }
        guard !others.isEmpty else { throw lastError }
        let type = item.type, id = item.itemID
        let found: MediaDetail? = await withTaskGroup(of: MediaDetail?.self) { group in
            for c in others {
                group.addTask {
                    guard let m = try? await c.manifest(), m.supports("meta", type: type, id: id) else { return nil }
                    return try? await c.detail(type: type, id: id)
                }
            }
            for await d in group {
                if let d { group.cancelAll(); return d }
            }
            return nil
        }
        if let found { return found }
        throw lastError
    }

    /// How many streams ONE title's own add-on lists for its first regular episode (or the movie). nil: couldn't be loaded.
    /// Lets the Linked Source picker tell look-alike entries apart ("this one has 14 sources, that one 3").
    public func sourceCount(for item: CatalogItem) async -> Int? {
        guard let c = client(forAddonID: item.addonID),
              let d = try? await c.detail(type: item.type, id: item.itemID) else { return nil }
        guard let ep = d.episodes.first(where: { $0.season != 0 }) ?? d.episodes.first,
              let r = try? await c.streams(type: ep.type, id: ep.id) else { return nil }
        return r.sources.count
    }

    /// Streams from every enabled addon that serves this id. Played by VLC, so every container is kept.
    public func streams(for episode: Episode) async throws -> [StreamSource] {
        let type = episode.type, id = episode.id
        let jobs = saved.filter(\.enabled).map { client(for: $0.url) }
        var buckets = [[StreamSource]](repeating: [], count: jobs.count)
        await withTaskGroup(of: (Int, [StreamSource]).self) { group in
            for (i, c) in jobs.enumerated() {
                group.addTask {   // each add-on loads its own manifest: no waiting for all manifests first
                    guard let m = try? await c.manifest(), m.supports("stream", type: type, id: id) else { return (i, []) }
                    return (i, (try? await c.streams(type: type, id: id))?.sources ?? [])
                }
            }
            for await (i, list) in group { buckets[i] = list }
        }
        var seen = Set<String>()
        let all = buckets.flatMap { $0 }.filter { seen.insert($0.id).inserted }
        let result = all   // VLC plays mkv / avi / webm too, so nothing is dropped
        guard !result.isEmpty else { throw AddonError.noStreams }
        return result
    }

    /// Progressive version of `streams(for:)`: every enabled add-on is asked in parallel and each one's
    /// streams are yielded the moment IT answers, so one slow or dead add-on can't hold up the rest.
    /// Each add-on loads its own manifest inside its own task (no waiting for all manifests first),
    /// and anything still pending after `maxWait` seconds is dropped. The stream finishes when all
    /// add-ons have answered or the cap hits. Results land in the same per-add-on cache `streams(for:)` uses.
    public func streamBatches(for episode: Episode, onlyAddonID: String? = nil, maxWait: TimeInterval = 45) -> AsyncStream<[StreamSource]> {
        let jobs = saved.filter { $0.enabled && (onlyAddonID == nil || $0.url.absoluteString == onlyAddonID) }
            .map { client(for: $0.url) }
        let type = episode.type, id = episode.id
        return AsyncStream { continuation in
            guard !jobs.isEmpty else { continuation.finish(); return }
            let task = Task {
                await withTaskGroup(of: [StreamSource]?.self) { group in
                    for c in jobs {
                        group.addTask {
                            // A cached failure blocks manifest() for 30s: retry once, bypassing the back-off.
                            let manifest: AddonManifest?
                            if let m = try? await c.manifest() { manifest = m }
                            else { manifest = try? await c.manifest(refresh: true) }
                            guard let m = manifest, m.supports("stream", type: type, id: id) else { return [] }
                            return (try? await c.streams(type: type, id: id))?.sources ?? []
                        }
                    }
                    group.addTask {   // deadline marker
                        try? await Task.sleep(for: .seconds(maxWait))
                        return nil
                    }
                    var remaining = jobs.count
                    for await result in group {
                        guard let batch = result else { break }   // deadline hit
                        remaining -= 1
                        if !batch.isEmpty { continuation.yield(batch) }
                        if remaining == 0 { break }
                    }
                    group.cancelAll()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Subtitles from every enabled add-on that offers the `subtitles` resource for this id.
    public func subtitles(for episode: Episode) async -> [Subtitle] {
        let type = episode.type, id = episode.id
        let jobs = saved.filter(\.enabled).map { client(for: $0.url) }
        guard !jobs.isEmpty else { return [] }
        var buckets = [[Subtitle]](repeating: [], count: jobs.count)
        await withTaskGroup(of: (Int, [Subtitle]).self) { group in
            for (i, c) in jobs.enumerated() {
                group.addTask {
                    guard let m = try? await c.manifest(), m.supports("subtitles", type: type, id: id) else { return (i, []) }
                    return (i, (try? await c.subtitles(type: type, id: id)) ?? [])
                }
            }
            for await (i, list) in group { buckets[i] = list }
        }
        var seen = Set<String>()
        return buckets.flatMap { $0 }.filter { seen.insert($0.id).inserted }
    }

    public func invalidateStreams(for episode: Episode) async {
        for c in clients.values { await c.invalidateStreams(type: episode.type, id: episode.id) }
    }

    // MARK: Internals

    private func client(for url: URL) -> AddonClient {
        if let c = clients[url] { return c }
        let c = AddonClient(manifestURL: url)
        clients[url] = c
        return c
    }

    /// Resolved from the saved list directly, so no manifest has to load first (a dead add-on can't block this).
    private func client(forAddonID id: String) -> AddonClient? {
        if let c = byManifestID[id] { return c }
        guard let s = saved.first(where: { $0.url.absoluteString == id }) else { return nil }
        let c = client(for: s.url)
        byManifestID[id] = c
        return c
    }

    private func loadAll() async -> [Loaded] {
        let pairs = saved.map { ($0, client(for: $0.url)) }
        var slots = [Loaded?](repeating: nil, count: pairs.count)
        await withTaskGroup(of: (Int, AddonManifest?).self) { group in
            for (i, pair) in pairs.enumerated() {
                let c = pair.1
                group.addTask { (i, try? await c.manifest()) }
            }
            for await (i, m) in group {
                slots[i] = Loaded(url: pairs[i].0.url, enabled: pairs[i].0.enabled, client: pairs[i].1, manifest: m)
            }
        }
        let loaded = slots.compactMap { $0 }
        for l in loaded where l.manifest != nil { byManifestID[l.url.absoluteString] = l.client }
        return loaded
    }

    private func refs(where include: (AddonManifest.Catalog) -> Bool) async -> [CatalogRef] {
        var out: [CatalogRef] = []
        for l in await loadAll() where l.enabled {
            guard let m = l.manifest else { continue }
            for cat in m.catalogs ?? [] where include(cat) {
                out.append(CatalogRef(addonID: l.url.absoluteString, addonName: m.name, type: cat.type, catalogID: cat.id,
                                      title: cat.name ?? cat.id, supportsSearch: cat.supportsSearch,
                                      supportsSkip: cat.supportsSkip, genres: cat.genres))
            }
        }
        return out
    }

    private func persist() {
        store.save(saved, .addons)
    }

    // MARK: Search ranking

    /// Lowercase, accent / width folded, punctuation turned into spaces ("Spider-Man: Homecoming" -> "spider man homecoming").
    private static func fold(_ s: String) -> String {
        let f = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(f.map { $0.isLetter || $0.isNumber ? $0 : " " }).split(separator: " ").joined(separator: " ")
    }

    /// Exact title, then title starts with the query, then whole-word match, then every query word present,
    /// then plain substring, then the rest. Ties go to the closer length, then to the original add-on order.
    static func ranked(_ items: [CatalogItem], for query: String) -> [CatalogItem] {
        let q = fold(query)
        guard !q.isEmpty, items.count > 1 else { return items }
        let qTokens = Set(q.split(separator: " ").map(String.init))
        let scored = items.enumerated().map { i, item -> (score: Int, gap: Int, index: Int, item: CatalogItem) in
            let n = fold(item.name)
            let score: Int
            if n == q { score = 0 }
            else if n.hasPrefix(q) { score = 1 }
            else if " \(n) ".contains(" \(q) ") { score = 2 }
            else if qTokens.isSubset(of: Set(n.split(separator: " ").map(String.init))) { score = 3 }
            else if n.contains(q) { score = 4 }
            else { score = 5 }
            return (score, abs(n.count - q.count), i, item)
        }
        return scored.sorted { a, b in
            if a.score != b.score { return a.score < b.score }
            if a.gap != b.gap { return a.gap < b.gap }
            return a.index < b.index
        }.map(\.item)
    }

    static func normalize(_ text: String) throws -> URL {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("stremio://") { s = "https://" + String(s.dropFirst("stremio://".count)) }
        if !s.contains("://") { s = "https://" + s }
        guard var comps = URLComponents(string: s), let host = comps.host, !host.isEmpty,
              ["http", "https"].contains(comps.scheme?.lowercased() ?? "") else { throw AddonError.badURL }
        if !comps.path.lowercased().hasSuffix("manifest.json") {
            comps.path = (comps.path.hasSuffix("/") ? comps.path : comps.path + "/") + "manifest.json"
        }
        guard let url = comps.url else { throw AddonError.badURL }
        return url
    }
}
