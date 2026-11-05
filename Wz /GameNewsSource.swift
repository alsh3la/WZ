//
//  GameNewsSource.swift
//  Grim
//
//  Created by rs on 05/11/2026.
//


//
//  GameNews.swift
//  Independent gaming-news feed for the Game Hub.
//
//  Fully separate from the main RSS engine: its own models, its own UserDefaults keys
//  ("gamenews_*"), its own article cache, and it never touches RSSFeedEngine's feeds,
//  the Inbox, the seen-list, notifications or Drive Sync. The only things it borrows
//  from the RSS files are stateless helpers: the parser (RSSFeedEngine.fetch), URL
//  normalising (RSSFeedEngine.candidates), RSSError, favicons and the Safari wrapper.
//

import SwiftUI

// MARK: - Models

struct GameNewsSource: Identifiable, Codable, Equatable, Hashable {
    var url: URL
    var title: String
    /// Website used for the favicon (feed hosts like feeds.feedburner.com have no useful icon).
    var site: URL? = nil
    var isBuiltIn = false

    var id: String { url.absoluteString.lowercased() }
    var iconURL: URL { site ?? url }

    /// Hardcoded sources. Edit this list to change the defaults; users can switch any of
    /// them off in the Sources sheet, and add their own on top.
    static let builtIn: [GameNewsSource] = [
        ("IGN",                "https://feeds.feedburner.com/ign/games-all", "https://www.ign.com"),
        ("GameSpot",           "https://www.gamespot.com/feeds/news/",       "https://www.gamespot.com"),
        ("Polygon",            "https://www.polygon.com/rss/index.xml",      "https://www.polygon.com"),
        ("PC Gamer",           "https://www.pcgamer.com/rss/",               "https://www.pcgamer.com"),
        ("Eurogamer",          "https://www.eurogamer.net/feed",             "https://www.eurogamer.net"),
        ("GamesRadar+",        "https://www.gamesradar.com/rss/",            "https://www.gamesradar.com"),
        ("VG247",              "https://www.vg247.com/feed",                 "https://www.vg247.com"),
        ("Rock Paper Shotgun", "https://www.rockpapershotgun.com/feed",      "https://www.rockpapershotgun.com"),
        ("Kotaku",             "https://kotaku.com/rss",                     "https://kotaku.com"),
        ("Destructoid",        "https://www.destructoid.com/feed/",          "https://www.destructoid.com")
    ].compactMap { title, feed, site in
        guard let feedURL = URL(string: feed) else { return nil }
        return GameNewsSource(url: feedURL, title: title, site: URL(string: site), isBuiltIn: true)
    }
}

struct GameNewsArticle: Identifiable, Codable, Equatable, Hashable {
    let id: String
    let sourceID: String
    var sourceTitle: String
    let iconURL: URL
    let title: String
    let summary: String
    let link: URL?
    let date: Date?
    let imageURL: URL?
}

// MARK: - Store

@MainActor
final class GameNewsStore: ObservableObject {
    static let shared = GameNewsStore()

    @Published private(set) var customSources: [GameNewsSource] = []
    @Published private(set) var disabledIDs: Set<String> = []
    @Published private(set) var articles: [GameNewsArticle] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var failedTitles: [String] = []

    private let customKey = "gamenews_custom_v1"
    private let disabledKey = "gamenews_disabled_v1"
    private let cacheKey = "gamenews_cache_v1"
    private let lastKey = "gamenews_last_refresh"
    private let perSourceCap = 30
    private let totalCap = 400

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: customKey),
           let decoded = try? JSONDecoder().decode([GameNewsSource].self, from: data) {
            customSources = decoded
        }
        disabledIDs = Set(d.stringArray(forKey: disabledKey) ?? [])
        if let data = d.data(forKey: cacheKey),
           let decoded = try? JSONDecoder().decode([GameNewsArticle].self, from: data) {
            articles = decoded
        }
        lastRefresh = d.object(forKey: lastKey) as? Date
    }

    // MARK: Sources

    var sources: [GameNewsSource] { GameNewsSource.builtIn + customSources }
    var enabledSources: [GameNewsSource] { sources.filter { !disabledIDs.contains($0.id) } }

    func isEnabled(_ source: GameNewsSource) -> Bool { !disabledIDs.contains(source.id) }

    /// Articles from sources that are currently switched on, newest first.
    var visibleArticles: [GameNewsArticle] {
        let ids = Set(enabledSources.map(\.id))
        return articles.filter { ids.contains($0.sourceID) }
    }

    func setEnabled(_ source: GameNewsSource, _ on: Bool) {
        if on { disabledIDs.remove(source.id) } else { disabledIDs.insert(source.id) }
        UserDefaults.standard.set(Array(disabledIDs), forKey: disabledKey)
        // Switched on with nothing cached for it yet: fetch just that one.
        if on, !articles.contains(where: { $0.sourceID == source.id }) {
            Task { await refresh(only: [source.id]) }
        }
    }

    func enableAllBuiltIn() {
        disabledIDs.subtract(GameNewsSource.builtIn.map(\.id))
        UserDefaults.standard.set(Array(disabledIDs), forKey: disabledKey)
        Task { await refresh() }
    }

    /// Adds a user feed. Throws RSSError (invalid URL, duplicate, not a feed, HTTP error).
    func addSource(_ input: String) async throws {
        let candidates = try RSSFeedEngine.candidates(for: input)
        if sources.contains(where: { s in
            candidates.contains { s.url.absoluteString.caseInsensitiveCompare($0.absoluteString) == .orderedSame }
        }) {
            throw RSSError.duplicate
        }
        var lastError: Error = RSSError.notAFeed
        var resolved: (url: URL, parsed: RSSParsedFeed)?
        for candidate in candidates {
            do {
                resolved = (candidate, try await RSSFeedEngine.fetch(candidate))
                break
            } catch {
                lastError = error
            }
        }
        guard let (url, parsed) = resolved else { throw lastError }
        let source = GameNewsSource(url: url,
                                    title: parsed.title.isEmpty ? (url.host ?? url.absoluteString) : parsed.title)
        customSources.append(source)
        saveCustom()
        merge([source: parsed])
    }

    func renameSource(_ source: GameNewsSource, to newTitle: String) {
        let cleaned = newTitle.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !source.isBuiltIn, !cleaned.isEmpty,
              let i = customSources.firstIndex(where: { $0.id == source.id }) else { return }
        let title = String(cleaned.prefix(60))
        customSources[i].title = title
        saveCustom()
        articles = articles.map { a in
            guard a.sourceID == source.id else { return a }
            var copy = a
            copy.sourceTitle = title
            return copy
        }
        saveCache()
    }

    func removeSource(_ source: GameNewsSource) {
        guard !source.isBuiltIn else { return }
        customSources.removeAll { $0.id == source.id }
        disabledIDs.remove(source.id)
        articles.removeAll { $0.sourceID == source.id }
        saveCustom()
        saveCache()
        UserDefaults.standard.set(Array(disabledIDs), forKey: disabledKey)
    }

    // MARK: Refresh

    func refreshIfDue(minInterval: TimeInterval = 15 * 60) async {
        if let last = lastRefresh, Date().timeIntervalSince(last) < minInterval, !articles.isEmpty { return }
        await refresh()
    }

    /// Fetches the enabled sources in parallel (or only `ids`). Returns the number of articles now cached.
    @discardableResult
    func refresh(only ids: Set<String>? = nil) async -> Int {
        guard !isRefreshing else { return articles.count }
        let targets = enabledSources.filter { ids?.contains($0.id) ?? true }
        guard !targets.isEmpty else { return articles.count }
        isRefreshing = true
        defer { isRefreshing = false }

        let results: [(GameNewsSource, RSSParsedFeed?)] = await withTaskGroup(of: (GameNewsSource, RSSParsedFeed?).self) { group in
            for source in targets {
                group.addTask { (source, try? await RSSFeedEngine.fetch(source.url)) }
            }
            var out: [(GameNewsSource, RSSParsedFeed?)] = []
            for await r in group { out.append(r) }
            return out
        }

        var ok: [GameNewsSource: RSSParsedFeed] = [:]
        var failed: [String] = []
        for (source, parsed) in results {
            if let parsed { ok[source] = parsed } else { failed.append(source.title) }
        }
        merge(ok)

        if ids == nil {
            let now = Date()
            lastRefresh = now
            UserDefaults.standard.set(now, forKey: lastKey)
            failedTitles = failed.sorted()
        }
        return articles.count
    }

    // MARK: Internals

    /// Replaces each fetched source's cached articles with its fresh list, then re-sorts and caps.
    private func merge(_ fetched: [GameNewsSource: RSSParsedFeed]) {
        guard !fetched.isEmpty else { return }
        let replaced = Set(fetched.keys.map(\.id))
        var all = articles.filter { !replaced.contains($0.sourceID) }
        var seen = Set(all.map(\.id))
        for (source, parsed) in fetched {
            for a in parsed.articles.prefix(perSourceCap) {
                let article = makeArticle(a, source: source)
                if seen.insert(article.id).inserted { all.append(article) }
            }
        }
        all.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        articles = Array(all.prefix(totalCap))
        saveCache()
    }

    private func makeArticle(_ a: RSSArticle, source: GameNewsSource) -> GameNewsArticle {
        GameNewsArticle(
            id: "\(source.id)|\(a.id)",
            sourceID: source.id,
            sourceTitle: source.title,
            iconURL: source.iconURL,
            title: a.title,
            summary: a.summary,
            link: a.link.isEmpty ? nil : URL(string: a.link),
            date: a.date.map { min($0, Date()) },
            imageURL: a.imageURL.flatMap { URL(string: $0) }
        )
    }

    private func saveCustom() {
        if let data = try? JSONEncoder().encode(customSources) {
            UserDefaults.standard.set(data, forKey: customKey)
        }
    }

    private func saveCache() {
        if let data = try? JSONEncoder().encode(articles) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
    }
}