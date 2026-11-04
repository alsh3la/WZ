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

public actor QrmziClient {
    public static let shared = QrmziClient()

    private struct Saved: Codable { var url: URL; var enabled: Bool }

    private struct Loaded: Sendable {
        let url: URL
        let enabled: Bool
        let client: AddonClient
        let manifest: AddonManifest?
    }

    private let defaults: UserDefaults
    private let storageKey: String
    private var saved: [Saved]
    private var clients: [URL: AddonClient] = [:]
    private var byManifestID: [String: AddonClient] = [:]
    /// Manifests start empty at launch and load fresh, so "now" is a correct starting point.
    private var lastRefresh = Date()
    private var refreshing = false
    /// Version changes found by refreshes since launch (shown in the Add-ons screen).
    private var updates: [URL: AddonUpdate] = [:]
    /// Plugins: stream-only providers kept apart from add-ons (not in Discover, search, auto-play or failover).
    private var pluginSaved: [Saved] = []
    static let pluginKey = "qrmzi.plugins.v1"

    public init(defaults: UserDefaults = .standard, key: String = "qrmzi.addons.v1") {
        self.defaults = defaults
        self.storageKey = key
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([Saved].self, from: data) {
            saved = decoded
        } else {
            saved = []
        }
        if let data = defaults.data(forKey: Self.pluginKey),
           let decoded = try? JSONDecoder().decode([Saved].self, from: data) {
            pluginSaved = decoded
        }
    }

    // MARK: Add-ons

    public func addons() async -> [AddonInfo] {
        await loadAll().map { l in
            let m = l.manifest
            return AddonInfo(
                id: m?.id ?? l.url.absoluteString, name: m?.name ?? l.url.host ?? "Add-on",
                version: m?.version, description: m?.description, logo: .lenientSecure(m?.logo),
                manifestURL: l.url, enabled: l.enabled, isLoaded: m != nil,
                resources: m?.resources.map(\.name) ?? [], types: m?.types ?? []
            )
        }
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
        persist()
    }

    public func setEnabled(_ enabled: Bool, manifestURL: URL) {
        guard let i = saved.firstIndex(where: { $0.url == manifestURL }) else { return }
        saved[i].enabled = enabled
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
        if let data = try? JSONEncoder().encode(pluginSaved) { defaults.set(data, forKey: Self.pluginKey) }
    }

    // MARK: Catalogs

    /// Catalogs that can be listed without a query.
    public func catalogs() async -> [CatalogRef] { await refs { $0.isBrowsable } }

    public func items(in ref: CatalogRef, skip: Int = 0, genre: String? = nil) async throws -> [CatalogItem] {
        guard let c = await client(forAddonID: ref.addonID) else { throw AddonError.notFound }
        return try await c.catalog(type: ref.type, id: ref.catalogID, skip: skip, genre: genre)
    }

    /// Searches up to 12 search-capable catalogs in parallel; results keep addon order, deduplicated.
    /// `mergeAcrossAddons: false` (Linked Source picker) keeps the same id when two add-ons list it, and searches up
    /// to 24 catalogs, so add-ons with many catalogs are all asked.
    public func search(_ query: String, mergeAcrossAddons: Bool = true) async -> [CatalogItem] {
        var jobs: [(AddonClient, String, String)] = []
        for l in await loadAll() where l.enabled {
            for cat in l.manifest?.catalogs ?? [] where cat.supportsSearch { jobs.append((l.client, cat.type, cat.id)) }
        }
        jobs = Array(jobs.prefix(mergeAcrossAddons ? 12 : 24))
        var results = [[CatalogItem]](repeating: [], count: jobs.count)
        await withTaskGroup(of: (Int, [CatalogItem]).self) { group in
            for (i, job) in jobs.enumerated() {
                group.addTask { (i, (try? await job.0.catalog(type: job.1, id: job.2, search: query)) ?? []) }
            }
            for await (i, items) in group { results[i] = items }
        }
        var seen = Set<String>()
        let unique = results.flatMap { $0 }.filter {
            seen.insert(mergeAcrossAddons ? "\($0.type)|\($0.itemID)" : "\($0.addonID)|\($0.type)|\($0.itemID)").inserted
        }
        return Self.ranked(unique, for: query)
    }

    // MARK: Detail and streams

    public func detail(for item: CatalogItem) async throws -> MediaDetail {
        var lastError: Error = AddonError.notFound
        var tried = Set<String>()
        if let c = await client(forAddonID: item.addonID) {
            tried.insert(item.addonID)
            do { return try await c.detail(type: item.type, id: item.itemID) }
            catch {
                lastError = error
                // The title's own add-on serves meta for it but failed: report that, don't open another add-on's title.
                let servesMeta = (try? await c.manifest())?.supports("meta", type: item.type, id: item.itemID) ?? false
                if servesMeta { throw error }
            }
        }
        for l in await loadAll() where l.enabled {
            guard let m = l.manifest, !tried.contains(l.url.absoluteString), m.supports("meta", type: item.type, id: item.itemID) else { continue }
            do { return try await l.client.detail(type: item.type, id: item.itemID) } catch { lastError = error }
        }
        throw lastError
    }

    /// How many streams ONE title's own add-on lists for its first regular episode (or the movie). nil: couldn't be loaded.
    /// Lets the Linked Source picker tell look-alike entries apart ("this one has 14 sources, that one 3").
    public func sourceCount(for item: CatalogItem) async -> Int? {
        guard let c = await client(forAddonID: item.addonID),
              let d = try? await c.detail(type: item.type, id: item.itemID) else { return nil }
        guard let ep = d.episodes.first(where: { $0.season != 0 }) ?? d.episodes.first,
              let r = try? await c.streams(type: ep.type, id: ep.id) else { return nil }
        return r.sources.count
    }

    /// Streams from every enabled addon that serves this id. Played by VLC, so every container is kept.
    public func streams(for episode: Episode) async throws -> [StreamSource] {
        let capable = await loadAll().filter {
            $0.enabled && ($0.manifest?.supports("stream", type: episode.type, id: episode.id) ?? false)
        }
        guard !capable.isEmpty else { throw AddonError.noStreams }
        var buckets = [[StreamSource]](repeating: [], count: capable.count)
        await withTaskGroup(of: (Int, [StreamSource]).self) { group in
            for (i, l) in capable.enumerated() {
                let c = l.client
                group.addTask { (i, (try? await c.streams(type: episode.type, id: episode.id))?.sources ?? []) }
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
        let capable = await loadAll().filter {
            $0.enabled && ($0.manifest?.supports("subtitles", type: episode.type, id: episode.id) ?? false)
        }
        guard !capable.isEmpty else { return [] }
        var buckets = [[Subtitle]](repeating: [], count: capable.count)
        await withTaskGroup(of: (Int, [Subtitle]).self) { group in
            for (i, l) in capable.enumerated() {
                let c = l.client
                group.addTask { (i, (try? await c.subtitles(type: episode.type, id: episode.id)) ?? []) }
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

    private func client(forAddonID id: String) async -> AddonClient? {
        if let c = byManifestID[id] { return c }
        _ = await loadAll()
        return byManifestID[id]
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
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: storageKey) }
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
