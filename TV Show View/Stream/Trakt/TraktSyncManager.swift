import Foundation
import Observation
import UIKit

// MARK: - Cache

enum TraktMediaKind: String, Sendable {
    case movie, show
}

/// What Grim knows about the Trakt account. Persisted in GrimStore (`StoreKey.traktCache`).
struct TraktCache: Codable, Sendable {
    struct Playback: Codable, Equatable, Sendable {
        let imdb: String
        let isMovie: Bool
        let season: Int?
        let number: Int?
        let progress: Double      // 0...100
        let pausedAt: Date
        let title: String
    }

    /// A "mark unwatched" that hasn't reached Trakt yet (offline, server error). Retried on every sync.
    struct PendingRemoval: Codable, Hashable, Sendable {
        let imdb: String
        let season: Int?     // nil for a movie
        let number: Int?
    }

    var activities: TraktLastActivities?
    /// IMDb ids of movies Trakt has as watched (pulled + pushed).
    var watchedMovies: Set<String> = []
    /// IMDb show id -> "season:number" keys Trakt has as watched.
    var watchedEpisodes: [String: Set<String>] = [:]
    var playback: [Playback] = []
    /// Legacy (permanent) "could not match" list. Migrated into `unmatchedAt` on load; kept so old caches decode.
    var unmatched: Set<String> = []
    /// Keys Trakt could not match -> when. Movie / show: the IMDb id. Episode: "imdb|season:number".
    /// Skipped by the bulk push for `TraktSyncManager.unmatchedTTL`, then tried again.
    var unmatchedAt: [String: Date]?
    /// Pushed in a batch whose `added` count came back short: the next pull decides which ones Trakt really took.
    var unconfirmed: Set<String>?
    var pendingRemovals: Set<PendingRemoval>?
    /// "kind|imdb" keys Trakt is known to have on its watchlist (pulled or pushed). Optional so old caches decode.
    var watchlistKeys: Set<String>?
    /// Continue Watching cards Grim inserted from Trakt: card id -> the pausedAt it was built from.
    var continueShown: [String: Date]?
    /// Cards the user removed: card id -> pausedAt at removal. Hidden until Trakt has newer playback.
    var continueDismissed: [String: Date]?
    var watchlistSyncedAt: Date?
    var historySyncedAt: Date?
    var playbackSyncedAt: Date?
}

enum TraktCacheFile {
    /// The old Application Support/Trakt/cache.json is read once (first launch) by GrimStore's migration.
    static func load() -> TraktCache {
        GrimStore.shared.load(TraktCache.self, .traktCache) ?? TraktCache()
    }

    static func save(_ cache: TraktCache) {
        GrimStore.shared.save(cache, .traktCache)
    }
}

private extension Array {
    func traktChunks(_ size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}

// MARK: - Sync manager

@MainActor
@Observable
final class TraktSyncManager {
    static let shared = TraktSyncManager()

    private(set) var isSyncing = false
    private(set) var statusText: String?
    private(set) var lastError: String?

    private let auth: TraktAuthManager
    private let prefs: TraktPreferences
    private let resolver = TraktMediaResolver()
    private let hubProvider: @MainActor () -> StreamingHub

    @ObservationIgnored private var cache = TraktCache()
    @ObservationIgnored private var cacheLoaded = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var persistTask: Task<Void, Never>?
    @ObservationIgnored private var lastAutoSync = Date.distantPast
    /// A sync was asked for while one was running: run again once it finishes (the request isn't dropped).
    @ObservationIgnored private var pendingResync = false

    /// How long a "Trakt couldn't match this" answer keeps a title / episode out of the bulk push.
    static let unmatchedTTL: TimeInterval = 7 * 24 * 60 * 60

    private var api: TraktAPIClient { auth.api }
    private var hub: StreamingHub { hubProvider() }

    init(auth: TraktAuthManager = .shared,
         prefs: TraktPreferences = .shared,
         hub: @escaping @MainActor () -> StreamingHub = { StreamingHub.shared }) {
        self.auth = auth
        self.prefs = prefs
        self.hubProvider = hub
    }

    // MARK: Lifecycle

    /// Call once at launch, after `TraktAuthManager.restoreSession()`.
    func start() async {
        guard !started else { return }
        started = true
        await ensureCacheLoaded()

        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleSync(after: 2) }
        }
        // Favorites, progress and Continue Watching all post this when they change.
        _ = center.addObserver(forName: .streamSyncDirty, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleSync(after: 10) }
        }
        observeAuth()
        if auth.isConnected { scheduleSync(after: 3) }
    }

    private func observeAuth() {
        withObservationTracking {
            _ = auth.state
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.auth.state == .signedIn { self.scheduleSync(after: 0.5, force: true) }
                self.observeAuth()
            }
        }
    }

    private func ensureCacheLoaded() async {
        guard !cacheLoaded else { return }
        cache = await Task.detached(priority: .utility) { TraktCacheFile.load() }.value
        cacheLoaded = true
        migrateUnmatched()
    }

    /// Old caches kept "unmatched" forever; move them to the timed list and drop expired entries.
    private func migrateUnmatched() {
        let now = Date()
        var timed = cache.unmatchedAt ?? [:]
        for id in cache.unmatched where timed[id] == nil { timed[id] = now }
        cache.unmatched = []
        timed = timed.filter { now.timeIntervalSince($0.value) < Self.unmatchedTTL }
        cache.unmatchedAt = timed
    }

    func scheduleSync(after delay: TimeInterval, force: Bool = false) {
        guard auth.isConnected else { return }
        if isSyncing { pendingResync = true; return }   // picked up when the running sync ends
        let sinceLast = Date().timeIntervalSince(lastAutoSync)
        let wait = force ? delay : max(delay, 60 - sinceLast)   // at most one automatic sync per minute
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            await self.syncNow(force: force)
        }
    }

    /// Clears everything Trakt-derived. Call before disconnecting.
    func resetForDisconnect() {
        debounceTask?.cancel()
        pendingResync = false
        cache = TraktCache()
        persistNow()
        let history = hub.history
        for entry in history.entries where entry.addonID == Self.syntheticAddonID {
            history.remove(entry.id)
        }
        prefs.lastSyncDate = nil
        lastError = nil
    }

    // MARK: Sync

    func syncNow(force: Bool = true) async {
        guard auth.isConnected else { return }
        if isSyncing { pendingResync = true; return }
        await ensureCacheLoaded()
        isSyncing = true
        pendingResync = false
        lastError = nil
        lastAutoSync = Date()

        await runSync(force: force)

        isSyncing = false
        statusText = nil
        if pendingResync {
            pendingResync = false
            scheduleSync(after: 5)   // still rate-limited to one automatic sync per minute
        }
    }

    private func runSync(force: Bool) async {
        let activities: TraktLastActivities
        do {
            statusText = "Checking Trakt…"
            activities = try await api.fetchLastActivities()
        } catch {
            lastError = error.localizedDescription
            return
        }
        let previous = cache.activities
        var errors: [Error] = []

        if prefs.syncWatchlist {
            statusText = "Syncing watchlist…"
            do { try await syncWatchlist(activities: activities, previous: previous, force: force) }
            catch { errors.append(error) }
        }
        if prefs.syncHistory {
            statusText = "Syncing watch history…"
            do { try await syncHistory(activities: activities, previous: previous, force: force) }
            catch { errors.append(error) }
        }
        if prefs.syncProgress {
            statusText = "Syncing playback progress…"
            do { try await syncPlayback(activities: activities, previous: previous, force: force) }
            catch { errors.append(error) }
        }

        if let first = errors.first {
            lastError = first.localizedDescription
        } else {
            cache.activities = activities
            prefs.lastSyncDate = Date()
        }
        persist()
    }

    // MARK: Watchlist <-> Favorites

    private struct RemoteItem {
        let kind: TraktMediaKind
        let imdb: String
        let title: String
        let listedAt: Date
    }

    private struct LocalItem {
        let entry: FavoriteEntry
        let imdb: String
        let kind: TraktMediaKind
    }

    private func syncWatchlist(activities: TraktLastActivities, previous: TraktLastActivities?, force: Bool) async throws {
        let lastSync = cache.watchlistSyncedAt
        let favorites = hub.favorites
        let remoteChanged = force || lastSync == nil
            || activities.movies?.watchlistedAt != previous?.movies?.watchlistedAt
            || activities.shows?.watchlistedAt != previous?.shows?.watchlistedAt
        let localChanged = lastSync.map { last in favorites.records.contains { $0.updated > last } } ?? true
        guard remoteChanged || localChanged else { return }

        async let movieList = api.fetchWatchlistMovies()
        async let showList = api.fetchWatchlistShows()
        let (movies, shows) = try await (movieList, showList)

        var remote: [String: RemoteItem] = [:]
        for item in movies {
            guard let imdb = item.movie.ids.imdb else { continue }
            remote["movie|\(imdb)"] = RemoteItem(kind: .movie, imdb: imdb, title: item.movie.title ?? imdb, listedAt: item.listedAt)
        }
        for item in shows {
            guard let imdb = item.show.ids.imdb else { continue }
            remote["show|\(imdb)"] = RemoteItem(kind: .show, imdb: imdb, title: item.show.title ?? imdb, listedAt: item.listedAt)
        }

        var live: [String: LocalItem] = [:]
        var removed: [String: FavoriteEntry] = [:]
        for entry in favorites.records {
            let kind: TraktMediaKind
            if entry.isMovie { kind = .movie } else if entry.isShow { kind = .show } else { continue }
            guard let imdb = resolver.imdbID(itemID: entry.itemID, title: entry.name, isSeries: kind == .show) else { continue }
            let key = "\(kind.rawValue)|\(imdb)"
            if entry.removed {
                if let known = removed[key], known.updated >= entry.updated { continue }
                removed[key] = entry
            } else {
                live[key] = LocalItem(entry: entry, imdb: imdb, kind: kind)
            }
        }

        var addLocal: [RemoteItem] = []
        var removeRemote: [(imdb: String, kind: TraktMediaKind)] = []
        for (key, item) in remote where live[key] == nil {
            // Removed here after it was listed on Trakt: the removal wins. Otherwise it's new from Trakt.
            if let gone = removed[key], gone.updated > item.listedAt {
                removeRemote.append((item.imdb, item.kind))
            } else {
                addLocal.append(item)
            }
        }

        var addRemote: [(imdb: String, kind: TraktMediaKind)] = []
        var removeLocal: [FavoriteEntry] = []
        for (key, item) in live where remote[key] == nil {
            // Gone from Trakt, untouched since the last sync, AND Trakt is known to have had it: removed there.
            // Anything else (newer than the last sync, or merged in from another device via Drive and never
            // seen on Trakt) is a local addition to push, never a deletion.
            if let last = lastSync, item.entry.updated <= last,
               cache.watchlistKeys?.contains(key) == true {
                removeLocal.append(item.entry)
            } else {
                addRemote.append((item.imdb, item.kind))
            }
        }

        for item in addLocal {
            hub.favorites.add(CatalogItem(
                itemID: item.imdb,
                type: item.kind == .movie ? "movie" : "series",
                name: item.title,
                poster: nil,
                addonID: Self.syntheticAddonID,
                addonName: "Trakt"
            ))
        }
        for entry in removeLocal { hub.favorites.remove(entry.id) }

        try await pushWatchlist(addRemote, remove: false)
        try await pushWatchlist(removeRemote, remove: true)

        var known = Set(remote.keys)
        for a in addRemote { known.insert("\(a.kind.rawValue)|\(a.imdb)") }
        for r in removeRemote { known.remove("\(r.kind.rawValue)|\(r.imdb)") }
        cache.watchlistKeys = known
        cache.watchlistSyncedAt = Date()
    }

    private func pushWatchlist(_ items: [(imdb: String, kind: TraktMediaKind)], remove: Bool) async throws {
        for chunk in items.traktChunks(100) {
            var payload = TraktSyncPayload()
            let movies = chunk.filter { $0.kind == .movie }.map { TraktSyncPayload.Movie(ids: TraktIDs(imdb: $0.imdb)) }
            let shows = chunk.filter { $0.kind == .show }.map { TraktSyncPayload.Show(ids: TraktIDs(imdb: $0.imdb)) }
            if !movies.isEmpty { payload.movies = movies }
            if !shows.isEmpty { payload.shows = shows }
            guard !payload.isEmpty else { continue }
            if remove { _ = try await api.removeFromWatchlist(payload) } else { _ = try await api.addToWatchlist(payload) }
            try await Task.sleep(for: .milliseconds(1100))   // Trakt allows one write per second
        }
    }

    // MARK: History <-> watched flags

    private struct EpisodePush {
        let imdb: String
        let season: Int
        let number: Int
        let date: Date?
    }

    static func episodeKey(_ season: Int, _ number: Int) -> String { "\(season):\(number)" }

    /// Key used by `unmatchedAt` / `unconfirmed` for one episode.
    private static func episodeRef(_ imdb: String, _ season: Int, _ number: Int) -> String {
        "\(imdb)|\(episodeKey(season, number))"
    }

    private func isUnmatched(_ key: String) -> Bool {
        guard let at = cache.unmatchedAt?[key] else { return false }
        return Date().timeIntervalSince(at) < Self.unmatchedTTL
    }

    /// True when the cache (just pulled) says Trakt has this movie id / episode ref as watched.
    private func cacheHasWatched(_ key: String) -> Bool {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        if parts.count == 2 { return cache.watchedEpisodes[parts[0]]?.contains(parts[1]) ?? false }
        return cache.watchedMovies.contains(key)
    }

    private func syncHistory(activities: TraktLastActivities, previous: TraktLastActivities?, force: Bool) async throws {
        let needsVerify = !(cache.unconfirmed ?? []).isEmpty
        let needsPull = force || needsVerify || cache.historySyncedAt == nil
            || activities.movies?.watchedAt != previous?.movies?.watchedAt
            || activities.episodes?.watchedAt != previous?.episodes?.watchedAt

        if needsPull {
            async let movieList = api.fetchWatchedMovies()
            async let showList = api.fetchWatchedShows()
            let (movies, shows) = try await (movieList, showList)

            var movieSet: Set<String> = []
            for item in movies { if let imdb = item.movie.ids.imdb { movieSet.insert(imdb) } }
            var episodeMap: [String: Set<String>] = [:]
            for item in shows {
                guard let imdb = item.show.ids.imdb else { continue }
                var keys: Set<String> = []
                for season in item.seasons ?? [] {
                    for episode in season.episodes { keys.insert(Self.episodeKey(season.number, episode.number)) }
                }
                episodeMap[imdb] = keys
            }
            cache.watchedMovies = movieSet
            cache.watchedEpisodes = episodeMap

            // A short `added` count earlier: whatever Trakt still doesn't list was not accepted.
            if let pending = cache.unconfirmed, !pending.isEmpty {
                var timed = cache.unmatchedAt ?? [:]
                let now = Date()
                for key in pending where !cacheHasWatched(key) { timed[key] = now }
                cache.unmatchedAt = timed
                cache.unconfirmed = nil
            }
        }

        try await pushPendingRemovals()
        try await pushLocalHistory()
        cache.historySyncedAt = Date()
    }

    /// Pushes watched flags Grim has but Trakt lacks. Only ids that are unambiguous IMDb ids are used
    /// ("tt…" for movies, "tt…:S:E" for episodes). Watched is never removed by a pull (union semantics,
    /// like ProgressStore.merge); removals propagate only when made in Grim.
    private func pushLocalHistory() async throws {
        var movies: [(imdb: String, date: Date?)] = []
        var episodes: [EpisodePush] = []

        var pushed = Set<String>()   // the same episode can be watched in several add-ons: send it once
        for (key, entry) in hub.engine.progress.snapshot() where entry.watched {
            let id = Self.rawID(key)
            guard pushed.insert(id).inserted else { continue }
            if let parsed = TraktMediaResolver.parseEpisodeID(id) {
                guard !isUnmatched(parsed.imdb),
                      !isUnmatched(Self.episodeRef(parsed.imdb, parsed.season, parsed.number)),
                      !(cache.watchedEpisodes[parsed.imdb]?.contains(Self.episodeKey(parsed.season, parsed.number)) ?? false)
                else { continue }
                episodes.append(EpisodePush(imdb: parsed.imdb, season: parsed.season, number: parsed.number, date: entry.updated))
            } else if TraktMediaResolver.isIMDbID(id) {
                guard !isUnmatched(id), !cache.watchedMovies.contains(id) else { continue }
                movies.append((id, entry.updated))
            }
        }

        for chunk in movies.traktChunks(200) {
            let payload = makePayload(movies: chunk, episodes: [])
            let response = try await api.addToHistory(payload)
            applyHistoryResult(movies: chunk.map(\.imdb), episodes: [], response: response)
            try await Task.sleep(for: .milliseconds(1100))
        }
        for chunk in episodes.traktChunks(200) {
            let payload = makePayload(movies: [], episodes: chunk)
            let response = try await api.addToHistory(payload)
            applyHistoryResult(movies: [], episodes: chunk, response: response)
            try await Task.sleep(for: .milliseconds(1100))
        }
    }

    /// Sends the queued "mark unwatched" removals. Stops at the first failure (the rest stay queued).
    private func pushPendingRemovals() async throws {
        let pending = Array(cache.pendingRemovals ?? [])
        guard !pending.isEmpty else { return }
        for chunk in pending.traktChunks(200) {
            let movies = chunk.filter { $0.season == nil }.map { (imdb: $0.imdb, date: Date?.none) }
            let episodes = chunk.compactMap { p -> EpisodePush? in
                guard let s = p.season, let n = p.number else { return nil }
                return EpisodePush(imdb: p.imdb, season: s, number: n, date: nil)
            }
            _ = try await api.removeFromHistory(makePayload(movies: movies, episodes: episodes))
            for m in movies { cache.watchedMovies.remove(m.imdb) }
            for e in episodes { cache.watchedEpisodes[e.imdb]?.remove(Self.episodeKey(e.season, e.number)) }
            cache.pendingRemovals?.subtract(chunk)
            persist()
            try await Task.sleep(for: .milliseconds(1100))
        }
    }

    private func makePayload(movies: [(imdb: String, date: Date?)], episodes: [EpisodePush]) -> TraktSyncPayload {
        var payload = TraktSyncPayload()
        if !movies.isEmpty {
            payload.movies = movies.map { TraktSyncPayload.Movie(ids: TraktIDs(imdb: $0.imdb), watchedAt: $0.date) }
        }
        if !episodes.isEmpty {
            let byShow = Dictionary(grouping: episodes, by: \.imdb)
            payload.shows = byShow.map { imdb, items in
                let bySeason = Dictionary(grouping: items, by: \.season)
                let seasons = bySeason.keys.sorted().map { season in
                    TraktSyncPayload.Show.Season(
                        number: season,
                        episodes: (bySeason[season] ?? []).map {
                            TraktSyncPayload.Show.Episode(number: $0.number, watchedAt: $0.date)
                        }
                    )
                }
                return TraktSyncPayload.Show(ids: TraktIDs(imdb: imdb), seasons: seasons)
            }
        }
        return payload
    }

    /// Records what Trakt accepted. Ids in `not_found` are parked for `unmatchedTTL`. When the `added`
    /// count is lower than what was sent (an unknown episode inside a known show isn't always listed in
    /// `not_found`), the batch is marked unconfirmed and the next sync pulls to see which ones really landed.
    private func applyHistoryResult(movies: [String], episodes: [EpisodePush], response: TraktSyncResponse) {
        let missing = response.notFoundIMDbIDs
        let now = Date()
        var timed = cache.unmatchedAt ?? [:]
        for id in missing { timed[id] = now }

        let acceptedMovies = movies.filter { !missing.contains($0) }
        let acceptedEpisodes = episodes.filter { !missing.contains($0.imdb) }
        for imdb in acceptedMovies {
            cache.watchedMovies.insert(imdb)
            timed[imdb] = nil
        }
        for item in acceptedEpisodes {
            cache.watchedEpisodes[item.imdb, default: []].insert(Self.episodeKey(item.season, item.number))
            timed[item.imdb] = nil
            timed[Self.episodeRef(item.imdb, item.season, item.number)] = nil
        }
        cache.unmatchedAt = timed

        var unconfirmed = cache.unconfirmed ?? []
        if let added = response.added?.movies, added < acceptedMovies.count {
            unconfirmed.formUnion(acceptedMovies)
        }
        if let added = response.added?.episodes, added < acceptedEpisodes.count {
            unconfirmed.formUnion(acceptedEpisodes.map { Self.episodeRef($0.imdb, $0.season, $0.number) })
        }
        cache.unconfirmed = unconfirmed.isEmpty ? nil : unconfirmed
    }

    /// "addonURL|tt…:1:2" -> "tt…:1:2". Unscoped (older) keys are returned as they are.
    private static func rawID(_ key: String) -> String {
        key.split(separator: "|", omittingEmptySubsequences: false).last.map(String.init) ?? key
    }

    // MARK: Hooks used by the UI

    /// Marks locally what Trakt already has as watched for this title. Call after a title loads,
    /// passing the season-layout-adjusted detail. Returns true when something changed.
    @discardableResult
    func applyRemoteWatched(to detail: MediaDetail) -> Bool {
        guard prefs.syncHistory, auth.isConnected, cacheLoaded else { return false }
        let isMovie = detail.type.lowercased() == "movie"
        guard let imdb = resolver.imdbID(itemID: detail.itemID, title: detail.name, isSeries: !isMovie) else { return false }

        let candidates: [String]
        if isMovie {
            guard cache.watchedMovies.contains(imdb) else { return false }
            candidates = detail.episodes.map(\.id)
        } else {
            guard let keys = cache.watchedEpisodes[imdb], !keys.isEmpty else { return false }
            candidates = detail.episodes.filter { keys.contains(Self.episodeKey($0.season, $0.number)) }.map(\.id)
        }
        let store = hub.engine.progress
        // Progress is stored per add-on: `candidates` are raw episode ids, the store wants scoped keys.
        let keyOf: (String) -> String = { ProgressStore.key(detail.addonID, $0) }
        // Episodes the user explicitly marked unwatched stay unwatched. Trakt still listing them means the
        // earlier removal never reached it (or another add-on with the same IMDb ids re-added them), so
        // send the removal again instead of bringing them back.
        let tombstonedKeys = Set(store.unwatchedTombstones(among: candidates.map(keyOf)))
        let tombstoned = candidates.filter { tombstonedKeys.contains(keyOf($0)) }
        if !tombstoned.isEmpty { setWatched(false, episodeIDs: tombstoned, in: detail) }
        let fresh = candidates.filter { !store.isWatched(keyOf($0)) && !tombstonedKeys.contains(keyOf($0)) }.map(keyOf)
        guard !fresh.isEmpty else { return false }
        store.markWatched(fresh)
        hub.didSync(addons: false)
        return true
    }

    /// Pushes a manual "mark watched / unwatched" to Trakt. Fire and forget; duplicates are filtered
    /// against what Trakt already has. A removal that fails is queued and retried on the next sync.
    func setWatched(_ watched: Bool, episodeIDs: [String], in detail: MediaDetail) {
        guard prefs.syncHistory, auth.isConnected else { return }
        Task { [weak self] in
            await self?.pushManualWatched(watched, episodeIDs: episodeIDs, detail: detail)
        }
    }

    private func pushManualWatched(_ watched: Bool, episodeIDs: [String], detail: MediaDetail) async {
        await ensureCacheLoaded()
        let isMovie = detail.type.lowercased() == "movie"
        // A manual action is always tried, even for a title parked as unmatched: one request, and a success clears it.
        guard let imdb = resolver.imdbID(itemID: detail.itemID, title: detail.name, isSeries: !isMovie) else { return }

        let now = watched ? Date() : nil
        var movies: [(imdb: String, date: Date?)] = []
        var episodes: [EpisodePush] = []

        if isMovie {
            // Unwatching always sends the removal: the cache may be stale (watched on another device).
            guard !watched || !cache.watchedMovies.contains(imdb) else { return }
            movies = [(imdb, now)]
        } else {
            let wanted = Set(episodeIDs)
            let known = cache.watchedEpisodes[imdb] ?? []
            episodes = detail.episodes
                .filter { wanted.contains($0.id) && (!watched || !known.contains(Self.episodeKey($0.season, $0.number))) }
                .map { EpisodePush(imdb: imdb, season: $0.season, number: $0.number, date: now) }
            guard !episodes.isEmpty else { return }
        }

        let refs: Set<TraktCache.PendingRemoval> = isMovie
            ? [TraktCache.PendingRemoval(imdb: imdb, season: nil, number: nil)]
            : Set(episodes.map { TraktCache.PendingRemoval(imdb: $0.imdb, season: $0.season, number: $0.number) })
        // The newest manual action wins: a fresh watch cancels a queued removal of the same item.
        cache.pendingRemovals?.subtract(refs)

        do {
            let payload = makePayload(movies: movies, episodes: episodes)
            if watched {
                let response = try await api.addToHistory(payload)
                applyHistoryResult(movies: movies.map(\.imdb), episodes: episodes, response: response)
            } else {
                _ = try await api.removeFromHistory(payload)
                for movie in movies { cache.watchedMovies.remove(movie.imdb) }
                for item in episodes { cache.watchedEpisodes[item.imdb]?.remove(Self.episodeKey(item.season, item.number)) }
            }
            persist()
        } catch {
            lastError = error.localizedDescription
            if !watched {
                cache.pendingRemovals = (cache.pendingRemovals ?? []).union(refs)
                persist()
            }
        }
    }

    /// Called by the scrobbler when Trakt counted a play, so the watched index stays current.
    func noteWatched(imdb: String, season: Int?, number: Int?) {
        if let season, let number {
            cache.watchedEpisodes[imdb, default: []].insert(Self.episodeKey(season, number))
        } else {
            cache.watchedMovies.insert(imdb)
        }
        cache.pendingRemovals?.remove(TraktCache.PendingRemoval(imdb: imdb, season: season, number: number))
        cache.playback.removeAll { $0.imdb == imdb && $0.season == season && $0.number == number }
        persist()
    }

    // MARK: Playback progress <-> Continue Watching

    static let syntheticAddonID = "trakt"

    private func syncPlayback(activities: TraktLastActivities, previous: TraktLastActivities?, force: Bool) async throws {
        let needsPull = force || cache.playbackSyncedAt == nil
            || activities.movies?.pausedAt != previous?.movies?.pausedAt
            || activities.episodes?.pausedAt != previous?.episodes?.pausedAt
        guard needsPull else { return }

        let items = try await api.fetchPlayback()
        var entries: [TraktCache.Playback] = []
        for item in items where item.progress >= 1 {
            switch item.type {
            case "movie":
                guard let movie = item.movie, let imdb = movie.ids.imdb else { continue }
                entries.append(.init(imdb: imdb, isMovie: true, season: nil, number: nil, progress: item.progress,
                                     pausedAt: item.pausedAt, title: movie.title ?? imdb))
            case "episode":
                guard let episode = item.episode, let show = item.show, let imdb = show.ids.imdb else { continue }
                entries.append(.init(imdb: imdb, isMovie: false, season: episode.season, number: episode.number,
                                     progress: item.progress, pausedAt: item.pausedAt, title: show.title ?? imdb))
            default:
                continue
            }
        }
        cache.playback = entries.sorted { $0.pausedAt > $1.pausedAt }
        reconcileLocalProgress()
        mergeContinueWatching()
        cache.playbackSyncedAt = Date()
    }

    /// Local progress wins unless Trakt's is clearly newer (> 1 min) and differs by > 30 s.
    private func reconcileLocalProgress() {
        let store = hub.engine.progress
        for item in cache.playback {
            let id: String
            if item.isMovie { id = item.imdb }
            else if let season = item.season, let number = item.number { id = "\(item.imdb):\(season):\(number)" }
            else { continue }
            // Local progress is per add-on: update every add-on's record of this episode.
            for (key, local) in store.snapshot() where Self.rawID(key) == id {
                guard !local.watched, local.duration > 0,
                      item.pausedAt > local.updated.addingTimeInterval(60) else { continue }
                let remotePosition = item.progress / 100 * local.duration
                guard abs(remotePosition - local.position) > 30 else { continue }
                store.save(id: key, position: remotePosition, duration: local.duration)
            }
        }
        hub.didSync(addons: false)
    }

    /// Adds Trakt in-progress titles that Continue Watching doesn't already have. Cards open the normal
    /// title page (the add-on lookup falls back to any add-on that serves the IMDb id).
    private func mergeContinueWatching() {
        let history = hub.history
        let existing = history.entries
        var synthesized: [ContinueEntry] = []

        // A card we inserted last time that is gone now was removed by the user: don't bring it back
        // until Trakt reports newer playback for that title.
        var dismissed = cache.continueDismissed ?? [:]
        let presentIDs = Set(existing.map(\.id))
        for (id, pausedAt) in cache.continueShown ?? [:] where !presentIDs.contains(id) {
            dismissed[id] = pausedAt
        }

        for item in cache.playback.prefix(10) {
            if existing.contains(where: { $0.titleKey == "imdb|" + item.imdb && $0.addonID != Self.syntheticAddonID }) { continue }
            let catalog = CatalogItem(itemID: item.imdb, type: item.isMovie ? "movie" : "series", name: item.title,
                                      poster: nil, addonID: Self.syntheticAddonID, addonName: "Trakt")
            if let at = dismissed[catalog.id], at >= item.pausedAt { continue }
            let season = item.season ?? 1
            let number = item.number ?? 1
            synthesized.append(ContinueEntry(
                id: catalog.id, itemID: item.imdb, type: catalog.type, name: item.title,
                poster: nil, thumbnail: nil,
                addonID: Self.syntheticAddonID, addonName: "Trakt",
                episodeID: item.isMovie ? item.imdb : "\(item.imdb):\(season):\(number)",
                season: season, number: number,
                single: item.isMovie, upNext: false, updated: item.pausedAt
            ))
        }

        let keep = Set(synthesized.map(\.id))
        for entry in existing where entry.addonID == Self.syntheticAddonID && !keep.contains(entry.id) {
            history.remove(entry.id)
        }
        if !synthesized.isEmpty { history.merge(synthesized) }

        let nowIDs = Set(history.entries.map(\.id))
        var shown: [String: Date] = [:]
        for entry in synthesized where nowIDs.contains(entry.id) { shown[entry.id] = entry.updated }
        cache.continueShown = shown
        cache.continueDismissed = dismissed
    }

    /// Fraction (0...1) Trakt has for this episode, used by the player when there's no local resume point.
    func resumeFraction(for episode: Episode) -> Double? {
        guard prefs.syncProgress, auth.isConnected, cacheLoaded else { return nil }
        let isMovie = episode.type.lowercased() == "movie"
        let isEpisode = !isMovie && episode.id != episode.mediaID
        guard isMovie || isEpisode,
              let imdb = resolver.imdbID(itemID: episode.mediaID, title: hub.playingTitle, isSeries: !isMovie) else { return nil }
        let match = cache.playback.first {
            $0.imdb == imdb && $0.isMovie == isMovie && (isMovie || ($0.season == episode.season && $0.number == episode.number))
        }
        guard let match, match.progress >= 2, match.progress < 80 else { return nil }
        return match.progress / 100
    }

    // MARK: Persistence

    private func persist() {
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            let snapshot = self.cache
            await Task.detached(priority: .utility) { TraktCacheFile.save(snapshot) }.value
        }
    }

    private func persistNow() {
        persistTask?.cancel()
        let snapshot = cache
        Task.detached(priority: .utility) { TraktCacheFile.save(snapshot) }
    }
}

// MARK: - Bootstrap

@MainActor
enum TraktBootstrap {
    private static var didStart = false

    /// Call once from the streaming root's `.task`. Safe to call repeatedly.
    @MainActor
    static func start() async {
        guard !didStart else { return }
        didStart = true
        await TraktAuthManager.shared.restoreSession()
        // Cards built from Trakt only make sense while connected (older Drive syncs may have copied them here).
        if !TraktAuthManager.shared.isConnected {
            let history = StreamingHub.shared.history
            for entry in history.entries where entry.addonID == TraktSyncManager.syntheticAddonID {
                history.remove(entry.id)
            }
        }
        await TraktSyncManager.shared.start()
        TraktScrobbleManager.shared.start()
        StreamingHub.shared.engine.remoteResumeFraction = { episode in
            TraktSyncManager.shared.resumeFraction(for: episode)
        }
    }
}
