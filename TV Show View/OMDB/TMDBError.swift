//
//  TMDBError.swift
//  Grim
//
//  Created by rs on 14/10/2026.
//
//  TMDB client for episode thumbnails (stills).
//  Get a free key at https://www.themoviedb.org/settings/api
//  (accepts either the v3 "API Key" or the v4 "API Read Access Token").
//
//  • TMDBStore         – API key, show-ID resolution, per-season episode stills (memory + disk cache)
//  • EpisodeThumbnail  – 16:9 thumbnail with the old "Exx" badge as fallback
//  • related(...)      – recommended / similar titles for the title page's "More Like This" rail
//
//  Show lookup: by IMDb ID when OMDB knows it (so "Edit Source" fixes thumbnails too),
//  otherwise by title search.
//
//  The key comes from API Manager (APIKeySnapshot / .tmdb): local override > keys.json on R2 >
//  the old "tmdb.apiKey" UserDefaults copy (migration only). A v4 token goes in the
//  Authorization header; a v3 key has to go in the URL, so requests use APIKeyNetwork.session
//  (no disk URLCache). A 401 starts the resync / auto-heal path.
//

import SwiftUI
import UIKit

// MARK: - Decoding

private struct TMDBError: Error {
    let message: String
    var notFound = false
}

private struct TMDBFindResponse: Decodable {
    struct R: Decodable { let id: Int }
    let tv_results: [R]
}

private struct TMDBSearchResponse: Decodable {
    struct R: Decodable { let id: Int }
    let results: [R]
}

private struct TMDBSeasonResponse: Decodable {
    struct E: Decodable {
        let episode_number: Int
        let still_path: String?
        let name: String?
    }
    let episodes: [E]
}

private struct TMDBPosterSearch: Decodable {
    struct R: Decodable {
        let id: Int
        let title: String?
        let name: String?
        let poster_path: String?
        let release_date: String?
        let first_air_date: String?
    }
    let results: [R]
}

private struct TMDBBackdropFind: Decodable {
    struct R: Decodable { let backdrop_path: String? }
    let movie_results: [R]
    let tv_results: [R]
}

private struct TMDBBackdropSearch: Decodable {
    struct R: Decodable { let backdrop_path: String? }
    let results: [R]
}

private struct TMDBIDFind: Decodable {
    struct R: Decodable { let id: Int }
    let movie_results: [R]
    let tv_results: [R]
}

private struct TMDBImagesResponse: Decodable {
    struct I: Decodable { let file_path: String }
    let backdrops: [I]
}

private struct TMDBRelatedList: Decodable {
    struct R: Decodable {
        let id: Int
        let title: String?
        let name: String?
        let poster_path: String?
        let release_date: String?
        let first_air_date: String?
    }
    let results: [R]
}

private struct TMDBExternalIDs: Decodable {
    let imdb_id: String?
}

private struct TMDBShowSeasons: Decodable {
    struct S: Decodable { let season_number: Int; let episode_count: Int? }
    let seasons: [S]?
}

private struct TMDBCreditsResponse: Decodable {
    struct C: Decodable {
        let id: Int
        let name: String?
        let character: String?
        let profile_path: String?
        let order: Int?
    }
    struct K: Decodable {
        let id: Int
        let name: String?
        let job: String?
        let department: String?
        let profile_path: String?
    }
    let cast: [C]?
    let crew: [K]?
}

private struct TMDBPersonResponse: Decodable {
    let name: String?
    let birthday: String?
    let deathday: String?
    let place_of_birth: String?
    let gender: Int?
    let profile_path: String?
    let biography: String?
}

private struct TMDBCombinedCredits: Decodable {
    struct W: Decodable {
        let id: Int
        let media_type: String?
        let title: String?
        let name: String?
        let poster_path: String?
        let release_date: String?
        let first_air_date: String?
        let vote_average: Double?
        let character: String?
        let job: String?
    }
    let cast: [W]?
    let crew: [W]?
}

private struct TMDBVideosResponse: Decodable {
    struct V: Decodable {
        let key: String?
        let name: String?
        let site: String?
        let type: String?
        let official: Bool?
        let published_at: String?
    }
    let results: [V]?
}

// MARK: - Synced IMDb pin

/// A thumbnail IMDb ID pinned for a show (Thumbnails → From IMDb ID…). Keyed by the show's item id.
/// "Auto" stays as a "removed" record so it syncs; the newest record wins when merging devices.
struct TMDBOverrideEntry: Codable, Identifiable, Hashable {
    var id: String
    var imdbID: String?
    var updated: Date
    var removed: Bool
}

// MARK: - Store

@MainActor
final class TMDBStore: ObservableObject {
    static let shared = TMDBStore()

    struct EpisodeInfo: Codable, Hashable {
        let number: Int
        let still: String?
        let name: String?
    }

    @Published private(set) var hasKey: Bool
    /// Bumps when the key changes so views re-run their lookups.
    @Published private(set) var generation = 0
    @Published private(set) var lastError: String?
    /// "tmdbShowID|season" -> episode number -> info
    @Published private(set) var seasons: [String: [Int: EpisodeInfo]] = [:]

    /// The key in use (never published, never logged).
    private var secret: APISecret?
    private var keyTask: Task<Void, Never>?
    private let idsDefaults = "tmdb.showIDs"
    private let overridesDefaults = "tmdb.imdbOverrides"          // v1: plain dictionary (migrated)
    private let overridesV2Defaults = "tmdb.imdbOverrides.v2"
    /// showKey -> IMDb pin typed by the user (used instead of the add-on / OMDB id). Includes "removed" records for sync.
    private var overrideRecords: [String: TMDBOverrideEntry]
    private var showIDs: [String: Int]
    private var missingShows: Set<String> = []
    private var inflight: Set<String> = []
    /// "movie|…" / "tv|…" -> TMDB backdrop path ("/abc.jpg"). Persisted; paths rarely change.
    private var backdropPaths: [String: String] = [:]
    private var missingBackdrops: Set<String> = []
    private var backdropTasks: [String: Task<BackdropOutcome, Never>] = [:]

    /// The key itself. Kept so old call sites compile; keys are edited in API Manager now.
    @available(*, deprecated, message: "Replace the key field with APIKeyManagerRow(.tmdb). Use hasKey for checks.")
    var apiKey: String { secret?.reveal() ?? "" }

    private var currentKey: String { secret?.reveal() ?? "" }

    private init() {
        secret = APIKeySnapshot.secret(.tmdb)
        hasKey = secret != nil
        showIDs = (UserDefaults.standard.dictionary(forKey: idsDefaults) as? [String: Int]) ?? [:]
        backdropPaths = (UserDefaults.standard.dictionary(forKey: "tmdb.backdropPaths") as? [String: String]) ?? [:]
        let d = UserDefaults.standard
        var migrated = false
        if let data = d.data(forKey: "tmdb.imdbOverrides.v2"),
           let decoded = try? JSONDecoder().decode([TMDBOverrideEntry].self, from: data) {
            overrideRecords = Self.overridesByID(Self.prunedOverrides(decoded))
        } else if let old = d.dictionary(forKey: "tmdb.imdbOverrides") as? [String: String] {
            let now = Date()
            overrideRecords = old.reduce(into: [:]) { out, pair in
                out[pair.key] = TMDBOverrideEntry(id: pair.key, imdbID: pair.value, updated: now, removed: false)
            }
            migrated = true
        } else {
            overrideRecords = [:]
        }
        if migrated { persistOverrides() }
        keyTask = Task { [weak self] in
            for await event in APIKeyEvents.shared.subscribe() {
                guard case .keysChanged = event else { continue }
                self?.keyMayHaveChanged()
            }
        }
    }

    /// Saves a local override in API Manager (empty clears it; keys.json then applies again).
    @available(*, deprecated, message: "Replace the key field with APIKeyManagerRow(.tmdb).")
    func setKey(_ key: String) {
        try? APIKeyResolver.setOverrideNow(.tmdb, value: key)
        keyMayHaveChanged()
    }

    private func keyMayHaveChanged() {
        let now = APIKeySnapshot.secret(.tmdb)
        guard now != secret else { return }
        secret = now
        hasKey = now != nil
        missingShows = []
        missingBackdrops = []
        lastError = nil
        generation += 1
    }

    private func resolveKey(_ showKey: String, _ imdbID: String?) -> String {
        "\(showKey)|\(imdbOverride(for: showKey) ?? imdbID ?? "")"
    }

    /// The IMDb ID the user pinned for this show, if any.
    func imdbOverride(for showKey: String) -> String? {
        guard let r = overrideRecords[showKey], !r.removed else { return nil }
        return r.imdbID
    }

    /// Pins a manual IMDb ID for the show (nil goes back to automatic lookup).
    func setIMDbOverride(_ imdbID: String?, for showKey: String) {
        guard imdbOverride(for: showKey) != imdbID else { return }
        overrideRecords[showKey] = TMDBOverrideEntry(id: showKey, imdbID: imdbID, updated: Date(), removed: imdbID == nil)
        persistOverrides()
        missingShows = []
        lastError = nil
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    // MARK: Sync (thumbnail IMDb pins)

    /// Copy of every pin (resets included), for Drive sync.
    func snapshotOverrides() -> [TMDBOverrideEntry] { Array(overrideRecords.values) }

    /// Merges pins from another device: per show the most recently changed one wins.
    /// Does not post `streamSyncDirty` (no sync loop). Bumps `generation` so open episode rows reload their stills.
    func mergeOverrides(_ remote: [TMDBOverrideEntry]) {
        var changed = false
        for r in remote {
            if let l = overrideRecords[r.id], l.updated >= r.updated { continue }
            overrideRecords[r.id] = r
            changed = true
        }
        guard changed else { return }
        overrideRecords = Self.overridesByID(Self.prunedOverrides(Array(overrideRecords.values)))
        persistOverrides()
        missingShows = []
        lastError = nil
        generation += 1
    }

    private func persistOverrides() {
        if let data = try? JSONEncoder().encode(Array(overrideRecords.values)) {
            UserDefaults.standard.set(data, forKey: overridesV2Defaults)
        }
    }

    private static func overridesByID(_ list: [TMDBOverrideEntry]) -> [String: TMDBOverrideEntry] {
        Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updated >= b.updated ? a : b })
    }

    /// Reset records older than 180 days are dropped.
    private static func prunedOverrides(_ list: [TMDBOverrideEntry]) -> [TMDBOverrideEntry] {
        let cutoff = Date().addingTimeInterval(-180 * 24 * 60 * 60)
        return list.filter { !($0.removed && $0.updated < cutoff) }
    }

    /// Full image URL for an episode thumbnail, if already loaded.
    func stillURL(showKey: String, imdbID: String?, season: Int, episode: Int) -> String? {
        guard let id = showIDs[resolveKey(showKey, imdbID)],
              let path = seasons["\(id)|\(season)"]?[episode]?.still else { return nil }
        return "https://image.tmdb.org/t/p/w300" + path
    }

    /// Episode title from TMDB, if that season is already loaded.
    func episodeName(showKey: String, imdbID: String?, season: Int, episode: Int) -> String? {
        guard let id = showIDs[resolveKey(showKey, imdbID)],
              let name = seasons["\(id)|\(season)"]?[episode]?.name,
              !name.isEmpty else { return nil }
        return name
    }

    /// Makes sure the show is resolved and `season`'s episode list is loaded (memory → disk → network).
    func loadSeason(showKey: String, title: String, imdbID: String?, season: Int) async {
        guard hasKey else { return }
        let apiKey = currentKey
        let rk = resolveKey(showKey, imdbID)
        let lookupIMDb = imdbOverride(for: showKey) ?? imdbID

        // 1. Resolve the TMDB show ID.
        var tvID = showIDs[rk]
        if tvID == nil {
            if missingShows.contains(rk) { return }
            let token = "show|" + rk
            guard inflight.insert(token).inserted else { return }
            defer { inflight.remove(token) }
            do {
                let id = try await Task.detached(priority: .userInitiated) {
                    try await Self.resolveShow(apiKey: apiKey, imdbID: lookupIMDb, title: title)
                }.value
                showIDs[rk] = id
                UserDefaults.standard.set(showIDs, forKey: idsDefaults)
                lastError = nil
                tvID = id
            } catch let e as TMDBError {
                if e.notFound { missingShows.insert(rk) } else { lastError = e.message }
                return
            } catch {
                lastError = error.localizedDescription
                return
            }
        }
        guard let tvID else { return }

        // 2. Load the season.
        let sk = "\(tvID)|\(season)"
        if seasons[sk] != nil { return }
        if let cached = await Task.detached(priority: .utility, operation: { Self.readDisk(sk) }).value {
            seasons[sk] = Dictionary(cached.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
            return
        }
        let token = "season|" + sk
        guard inflight.insert(token).inserted else { return }
        defer { inflight.remove(token) }
        do {
            let list = try await Task.detached(priority: .userInitiated) {
                try await Self.fetchSeason(apiKey: apiKey, tvID: tvID, season: season)
            }.value
            seasons[sk] = Dictionary(list.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
            lastError = nil
            Task.detached(priority: .utility) { Self.writeDisk(sk, list) }
        } catch let e as TMDBError {
            if e.notFound { seasons[sk] = [:] } else { lastError = e.message }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Forces a fresh download of a season's stills (drops memory + disk cache first).
    func reloadSeason(showKey: String, title: String, imdbID: String?, season: Int) async {
        guard hasKey else { return }
        let rk = resolveKey(showKey, imdbID)
        missingShows.remove(rk)
        if let id = showIDs[rk] {
            let sk = "\(id)|\(season)"
            seasons[sk] = nil
            await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: Self.file(sk))
            }.value
        }
        await loadSeason(showKey: showKey, title: title, imdbID: imdbID, season: season)
    }

    // MARK: Backdrops (fanart)

    private enum BackdropOutcome: Sendable { case found(String), absent, failed }

    private func backdropKey(_ showKey: String, _ imdbID: String?, _ isSeries: Bool) -> String {
        (isSeries ? "tv|" : "movie|") + resolveKey(showKey, imdbID)
    }

    private nonisolated static func backdropURL(_ path: String) -> URL? {
        URL(string: "https://image.tmdb.org/t/p/w1280" + path)
    }

    /// Backdrop URL if it is already known (memory / saved), without any network. Lets the player show it instantly.
    func cachedBackdrop(showKey: String, imdbID: String?, isSeries: Bool) -> URL? {
        backdropPaths[backdropKey(showKey, imdbID, isSeries)].flatMap { Self.backdropURL($0) }
    }

    /// Landscape backdrop for a movie or series. Looks it up by IMDb ID (the user's pin wins),
    /// then by title. Concurrent callers for the same title share one request. nil when there is
    /// no key, no match, or the request failed (failures are not remembered, so they are retried).
    func backdrop(showKey: String, title: String, imdbID: String?, isSeries: Bool) async -> URL? {
        guard hasKey else { return nil }
        let ck = backdropKey(showKey, imdbID, isSeries)
        if let hit = backdropPaths[ck] { return Self.backdropURL(hit) }
        if missingBackdrops.contains(ck) { return nil }

        let apiKey = currentKey
        let lookupIMDb = imdbOverride(for: showKey) ?? imdbID
        let task: Task<BackdropOutcome, Never>
        if let running = backdropTasks[ck] {
            task = running
        } else {
            task = Task.detached(priority: .userInitiated) { () async -> BackdropOutcome in
                do {
                    if let p = try await Self.fetchBackdrop(apiKey: apiKey, imdbID: lookupIMDb,
                                                            title: title, isSeries: isSeries) { return .found(p) }
                    return .absent
                } catch let e as TMDBError {
                    return e.notFound ? .absent : .failed
                } catch {
                    return .failed
                }
            }
            backdropTasks[ck] = task
        }
        let outcome = await task.value
        backdropTasks[ck] = nil
        switch outcome {
        case .found(let path):
            backdropPaths[ck] = path
            UserDefaults.standard.set(backdropPaths, forKey: "tmdb.backdropPaths")
            return Self.backdropURL(path)
        case .absent:
            missingBackdrops.insert(ck)
            return nil
        case .failed:
            return nil
        }
    }

    private nonisolated static func fetchBackdrop(apiKey: String, imdbID: String?, title: String,
                                                  isSeries: Bool) async throws -> String? {
        if let imdbID {
            let r = try await get(TMDBBackdropFind.self, path: "find/\(imdbID)",
                                  query: [.init(name: "external_source", value: "imdb_id")], apiKey: apiKey)
            let ordered = isSeries ? r.tv_results + r.movie_results : r.movie_results + r.tv_results
            if let p = ordered.compactMap(\.backdrop_path).first(where: { !$0.isEmpty }) { return p }
        }
        let q = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        let r = try await get(TMDBBackdropSearch.self, path: isSeries ? "search/tv" : "search/movie",
                              query: [.init(name: "query", value: q)], apiKey: apiKey)
        return r.results.compactMap(\.backdrop_path).first(where: { !$0.isEmpty })
    }

    // MARK: Backdrop picker

    struct BackdropHit: Identifiable, Hashable {
        /// TMDB image path ("/abc.jpg").
        let path: String
        var id: String { path }
        var thumbURL: URL? { URL(string: "https://image.tmdb.org/t/p/w300" + path) }
        var fullURL: URL? { URL(string: "https://image.tmdb.org/t/p/w1280" + path) }
    }

    /// All TMDB backdrops of the best matching titles (IMDb id first when given, then title search).
    func searchBackdrops(_ query: String, preferSeries: Bool, imdbID: String?) async -> (hits: [BackdropHit], error: String?) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasKey else { return ([], "Add a TMDB key in Settings › API Manager.") }
        guard !q.isEmpty || imdbID != nil else { return ([], nil) }
        let apiKey = currentKey
        return await Task.detached(priority: .userInitiated) { () async -> (hits: [BackdropHit], error: String?) in
            do {
                var targets: [(kind: String, id: Int)] = []
                func add(_ kind: String, _ id: Int) {
                    if !targets.contains(where: { $0.kind == kind && $0.id == id }) { targets.append((kind, id)) }
                }
                if let imdbID,
                   let r = try? await Self.get(TMDBIDFind.self, path: "find/\(imdbID)",
                                               query: [.init(name: "external_source", value: "imdb_id")], apiKey: apiKey) {
                    let tv = r.tv_results.map { ("tv", $0.id) }
                    let mv = r.movie_results.map { ("movie", $0.id) }
                    for t in (preferSeries ? tv + mv : mv + tv) { add(t.0, t.1) }
                }
                if !q.isEmpty {
                    async let m = Self.get(TMDBSearchResponse.self, path: "search/movie",
                                           query: [.init(name: "query", value: q)], apiKey: apiKey)
                    async let s = Self.get(TMDBSearchResponse.self, path: "search/tv",
                                           query: [.init(name: "query", value: q)], apiKey: apiKey)
                    let (mr, sr) = try await (m, s)
                    let mv = mr.results.prefix(2).map { ("movie", $0.id) }
                    let tv = sr.results.prefix(2).map { ("tv", $0.id) }
                    for t in (preferSeries ? tv + mv : mv + tv) { add(t.0, t.1) }
                }
                let picked = Array(targets.prefix(4))
                var lists = [[String]](repeating: [], count: picked.count)
                await withTaskGroup(of: (Int, [String]).self) { group in
                    for (i, t) in picked.enumerated() {
                        group.addTask {
                            let r = try? await Self.get(TMDBImagesResponse.self, path: "\(t.kind)/\(t.id)/images",
                                                        query: [.init(name: "include_image_language", value: "en,null")],
                                                        apiKey: apiKey)
                            return (i, (r?.backdrops ?? []).map(\.file_path))
                        }
                    }
                    for await (i, list) in group { lists[i] = list }
                }
                var seen = Set<String>()
                let hits = lists.flatMap { $0 }.filter { seen.insert($0).inserted }.prefix(60).map { BackdropHit(path: $0) }
                return (Array(hits), nil)
            } catch let e as TMDBError {
                return ([], e.notFound ? nil : e.message)
            } catch {
                return ([], error.localizedDescription)
            }
        }.value
    }

    // MARK: Poster search

    struct PosterHit: Identifiable, Hashable {
        let title: String
        let year: String?
        /// TMDB poster path ("/abc.jpg"); also the dedupe key across movie / tv results.
        let path: String
        var id: String { path }
        var thumbURL: URL? { URL(string: "https://image.tmdb.org/t/p/w185" + path) }
        var fullURL: URL? { URL(string: "https://image.tmdb.org/t/p/w500" + path) }
    }

    /// Searches movies and TV together, de-duplicated by poster; the preferred kind comes first.
    func searchPosters(_ query: String, preferSeries: Bool) async -> (hits: [PosterHit], error: String?) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return ([], nil) }
        guard hasKey else { return ([], "Add a TMDB key in Settings › API Manager.") }
        let apiKey = currentKey
        return await Task.detached(priority: .userInitiated) { () async -> (hits: [PosterHit], error: String?) in
            async let movies = Self.searchOne("search/movie", q, apiKey: apiKey)
            async let shows = Self.searchOne("search/tv", q, apiKey: apiKey)
            let (m, s) = await (movies, shows)
            var seen = Set<String>()
            var out: [PosterHit] = []
            for batch in (preferSeries ? [s, m] : [m, s]) {
                for hit in batch.hits where seen.insert(hit.path).inserted { out.append(hit) }
            }
            return (Array(out.prefix(40)), out.isEmpty ? (m.error ?? s.error) : nil)
        }.value
    }

    private nonisolated static func searchOne(_ path: String, _ q: String,
                                              apiKey: String) async -> (hits: [PosterHit], error: String?) {
        do {
            let r = try await get(TMDBPosterSearch.self, path: path,
                                  query: [.init(name: "query", value: q)], apiKey: apiKey)
            let hits = r.results.compactMap { e -> PosterHit? in
                guard let p = e.poster_path, !p.isEmpty else { return nil }
                let date = e.release_date ?? e.first_air_date ?? ""
                return PosterHit(title: e.title ?? e.name ?? "Untitled",
                                 year: date.count >= 4 ? String(date.prefix(4)) : nil, path: p)
            }
            return (hits, nil)
        } catch let e as TMDBError {
            return ([], e.notFound ? nil : e.message)
        } catch {
            return ([], error.localizedDescription)
        }
    }

    // MARK: Related titles (recommendations / similar)

    /// A suggested title. `imdbID` is what the add-ons understand (Stremio ids), so a tap can open it like any catalog item.
    struct RelatedHit: Identifiable, Hashable {
        let tmdbID: Int
        let imdbID: String
        let title: String
        let year: String?
        /// TMDB poster path ("/abc.jpg").
        let posterPath: String
        var id: String { imdbID }
        var posterURL: URL? { URL(string: "https://image.tmdb.org/t/p/w342" + posterPath) }
    }

    /// "movie|<resolveKey>" / "tv|<resolveKey>" -> suggestions. Memory only; a title page revisit is instant.
    private var relatedCache: [String: [RelatedHit]] = [:]

    /// Titles TMDB recommends for this movie (or show), topped up with "similar" ones. Looks the title up by IMDb ID
    /// (the user's pin wins), then by title (+ year). Only titles with a poster and an IMDb id are returned.
    /// Failures are not cached, so they are retried the next time the page opens.
    func related(showKey: String, title: String, imdbID: String?, year: String?,
                 isSeries: Bool, limit: Int = 14) async -> (hits: [RelatedHit], error: String?) {
        guard hasKey else { return ([], "Add a TMDB key in Settings › API Manager.") }
        let ck = (isSeries ? "tv|" : "movie|") + resolveKey(showKey, imdbID)
        if let hit = relatedCache[ck] { return (hit, nil) }

        let apiKey = currentKey
        let lookupIMDb = imdbOverride(for: showKey) ?? imdbID
        let kind = isSeries ? "tv" : "movie"

        let result = await Task.detached(priority: .userInitiated) { () async -> (hits: [RelatedHit], error: String?) in
            do {
                // 1. This title's TMDB id.
                var tmdbID: Int?
                if let lookupIMDb,
                   let r = try? await Self.get(TMDBIDFind.self, path: "find/\(lookupIMDb)",
                                               query: [.init(name: "external_source", value: "imdb_id")], apiKey: apiKey) {
                    tmdbID = (isSeries ? r.tv_results : r.movie_results).first?.id
                }
                if tmdbID == nil {
                    let q = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !q.isEmpty else { return ([], nil) }
                    var query: [URLQueryItem] = [.init(name: "query", value: q)]
                    if let year, year.count == 4 {
                        query.append(.init(name: isSeries ? "first_air_date_year" : "year", value: year))
                    }
                    let r = try await Self.get(TMDBRelatedList.self, path: "search/\(kind)", query: query, apiKey: apiKey)
                    tmdbID = r.results.first?.id
                }
                guard let tmdbID else { return ([], nil) }

                // 2. Recommendations first (better), then "similar" to fill up. Either may fail on its own.
                let lang: [URLQueryItem] = [.init(name: "language", value: "en-US")]
                async let rec = try? Self.get(TMDBRelatedList.self, path: "\(kind)/\(tmdbID)/recommendations",
                                              query: lang, apiKey: apiKey)
                async let sim = try? Self.get(TMDBRelatedList.self, path: "\(kind)/\(tmdbID)/similar",
                                              query: lang, apiKey: apiKey)
                let (recList, simList) = await (rec, sim)
                var seen: Set<Int> = [tmdbID]
                var candidates: [TMDBRelatedList.R] = []
                for r in (recList?.results ?? []) + (simList?.results ?? []) {
                    guard r.poster_path?.isEmpty == false, seen.insert(r.id).inserted else { continue }
                    candidates.append(r)
                }
                candidates = Array(candidates.prefix(limit + 6))   // a few spares: some have no IMDb id

                // 3. IMDb ids, all at once (keeps TMDB's order).
                var imdb = [String?](repeating: nil, count: candidates.count)
                await withTaskGroup(of: (Int, String?).self) { group in
                    for (i, c) in candidates.enumerated() {
                        group.addTask {
                            let e = try? await Self.get(TMDBExternalIDs.self, path: "\(kind)/\(c.id)/external_ids",
                                                        query: [], apiKey: apiKey)
                            return (i, e?.imdb_id)
                        }
                    }
                    for await (i, id) in group { imdb[i] = id }
                }

                var out: [RelatedHit] = []
                var used = Set<String>()
                for (i, c) in candidates.enumerated() {
                    guard let id = imdb[i], !id.isEmpty, let poster = c.poster_path, used.insert(id).inserted else { continue }
                    let date = c.release_date ?? c.first_air_date ?? ""
                    out.append(RelatedHit(tmdbID: c.id, imdbID: id, title: c.title ?? c.name ?? "Untitled",
                                          year: date.count >= 4 ? String(date.prefix(4)) : nil, posterPath: poster))
                    if out.count >= limit { break }
                }
                return (out, nil)
            } catch let e as TMDBError {
                return ([], e.notFound ? nil : e.message)
            } catch {
                return ([], error.localizedDescription)
            }
        }.value

        if result.error == nil { relatedCache[ck] = result.hits }
        return result
    }

    // MARK: Cast & crew (movies)

    struct CastHit: Identifiable, Hashable {
        let personID: Int
        let name: String
        let character: String
        let profilePath: String?
        var id: String { "\(personID)|\(character)" }
        var photoURL: URL? { profilePath.flatMap { URL(string: "https://image.tmdb.org/t/p/w185" + $0) } }
    }

    struct CrewHit: Identifiable, Hashable {
        let personID: Int
        let name: String
        let job: String
        let profilePath: String?
        var id: String { "\(personID)|\(job)" }
        var photoURL: URL? { profilePath.flatMap { URL(string: "https://image.tmdb.org/t/p/w185" + $0) } }
    }

    struct PersonInfo: Hashable {
        let name: String
        let birthday: String?
        let deathday: String?
        let place: String?
        let gender: String?
        let profilePath: String?
        let biography: String?
        var photoURL: URL? { profilePath.flatMap { URL(string: "https://image.tmdb.org/t/p/w500" + $0) } }
    }

    struct WorkHit: Identifiable, Hashable {
        let tmdbID: Int
        let mediaType: String
        let title: String
        let year: String?
        let posterPath: String?
        let rating: Double?
        let role: String?
        var id: String { "\(mediaType)|\(tmdbID)" }
        var posterURL: URL? { posterPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w342" + $0) } }
        var pageURL: URL? { URL(string: "https://www.themoviedb.org/\(mediaType)/\(tmdbID)") }
    }

    private var creditsCache: [String: (cast: [CastHit], crew: [CrewHit])] = [:]
    private var personCache: [Int: (info: PersonInfo, works: [WorkHit])] = [:]

    private nonisolated static let crewRank: [String: Int] = [
        "Director": 0, "Writer": 1, "Screenplay": 2, "Story": 3, "Novel": 4, "Characters": 5,
        "Producer": 6, "Executive Producer": 7, "Original Music Composer": 8,
        "Director of Photography": 9, "Editor": 10,
    ]

    /// Cast and key crew of a MOVIE. Looks the movie up by IMDb id (the user's pin wins), then by title (+ year).
    func movieCredits(showKey: String, title: String, imdbID: String?, year: String?)
        async -> (cast: [CastHit], crew: [CrewHit], error: String?) {
        guard hasKey else { return ([], [], "Add a TMDB key in Settings › API Manager.") }
        let ck = "credits|" + resolveKey(showKey, imdbID)
        if let c = creditsCache[ck] { return (c.cast, c.crew, nil) }
        let apiKey = currentKey
        let lookupIMDb = imdbOverride(for: showKey) ?? imdbID

        let result = await Task.detached(priority: .userInitiated) { () async -> (cast: [CastHit], crew: [CrewHit], error: String?) in
            do {
                var movieID: Int?
                if let lookupIMDb,
                   let r = try? await Self.get(TMDBIDFind.self, path: "find/\(lookupIMDb)",
                                               query: [.init(name: "external_source", value: "imdb_id")], apiKey: apiKey) {
                    movieID = r.movie_results.first?.id
                }
                if movieID == nil {
                    let q = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !q.isEmpty else { return ([], [], nil) }
                    var query: [URLQueryItem] = [.init(name: "query", value: q)]
                    if let year, year.count == 4 { query.append(.init(name: "year", value: year)) }
                    let r = try await Self.get(TMDBRelatedList.self, path: "search/movie", query: query, apiKey: apiKey)
                    movieID = r.results.first?.id
                }
                guard let movieID else { return ([], [], "No TMDB match for this movie.") }

                let r = try await Self.get(TMDBCreditsResponse.self, path: "movie/\(movieID)/credits",
                                           query: [.init(name: "language", value: "en-US")], apiKey: apiKey)
                var seenCast = Set<String>()
                let cast = (r.cast ?? [])
                    .sorted { ($0.order ?? 9999) < ($1.order ?? 9999) }
                    .compactMap { c -> CastHit? in
                        guard let name = c.name, !name.isEmpty else { return nil }
                        let hit = CastHit(personID: c.id, name: name, character: c.character ?? "", profilePath: c.profile_path)
                        return seenCast.insert(hit.id).inserted ? hit : nil
                    }
                var seenCrew = Set<String>()
                let crew = (r.crew ?? [])
                    .compactMap { k -> CrewHit? in
                        guard let name = k.name, !name.isEmpty, let job = k.job, Self.crewRank[job] != nil else { return nil }
                        let hit = CrewHit(personID: k.id, name: name, job: job, profilePath: k.profile_path)
                        return seenCrew.insert(hit.id).inserted ? hit : nil
                    }
                    .sorted { (Self.crewRank[$0.job] ?? 99, $0.name) < (Self.crewRank[$1.job] ?? 99, $1.name) }
                return (cast, crew, nil)
            } catch let e as TMDBError {
                return ([], [], e.notFound ? "No TMDB match for this movie." : e.message)
            } catch {
                return ([], [], error.localizedDescription)
            }
        }.value

        if result.error == nil { creditsCache[ck] = (result.cast, result.crew) }
        return result
    }

    /// A person's details and the titles they worked on (movies and TV, newest first).
    func person(id: Int) async -> (info: PersonInfo?, works: [WorkHit], error: String?) {
        guard hasKey else { return (nil, [], "Add a TMDB key in Settings › API Manager.") }
        if let c = personCache[id] { return (c.info, c.works, nil) }
        let apiKey = currentKey

        let result = await Task.detached(priority: .userInitiated) { () async -> (info: PersonInfo?, works: [WorkHit], error: String?) in
            do {
                async let p = Self.get(TMDBPersonResponse.self, path: "person/\(id)",
                                       query: [.init(name: "language", value: "en-US")], apiKey: apiKey)
                async let c = try? Self.get(TMDBCombinedCredits.self, path: "person/\(id)/combined_credits",
                                            query: [.init(name: "language", value: "en-US")], apiKey: apiKey)
                let person = try await p
                let credits = await c
                let gender: String? = { switch person.gender { case 1: return "Female"; case 2: return "Male"; case 3: return "Non-binary"; default: return nil } }()
                func clean(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }
                let info = PersonInfo(name: person.name ?? "", birthday: clean(person.birthday), deathday: clean(person.deathday),
                                      place: clean(person.place_of_birth), gender: gender,
                                      profilePath: clean(person.profile_path), biography: clean(person.biography))

                var seen = Set<String>()
                var works: [(date: String, hit: WorkHit)] = []
                for w in (credits?.cast ?? []) + (credits?.crew ?? []) {
                    guard let type = w.media_type, type == "movie" || type == "tv",
                          let poster = w.poster_path, !poster.isEmpty,
                          let title = w.title ?? w.name, !title.isEmpty else { continue }
                    let hit = WorkHit(tmdbID: w.id, mediaType: type, title: title, year: nil, posterPath: poster,
                                      rating: (w.vote_average ?? 0) > 0 ? w.vote_average : nil,
                                      role: clean(w.character) ?? clean(w.job))
                    guard seen.insert(hit.id).inserted else { continue }
                    let date = w.release_date ?? w.first_air_date ?? ""
                    let withYear = WorkHit(tmdbID: hit.tmdbID, mediaType: hit.mediaType, title: hit.title,
                                           year: date.count >= 4 ? String(date.prefix(4)) : nil,
                                           posterPath: hit.posterPath, rating: hit.rating, role: hit.role)
                    works.append((date, withYear))
                }
                works.sort { $0.date > $1.date }
                return (info, works.prefix(60).map(\.hit), nil)
            } catch let e as TMDBError {
                return (nil, [], e.notFound ? "Person not found on TMDB." : e.message)
            } catch {
                return (nil, [], error.localizedDescription)
            }
        }.value

        if result.error == nil, let info = result.info { personCache[id] = (info, result.works) }
        return result
    }

    // MARK: Trailers

    struct TrailerHit: Identifiable, Hashable {
        /// YouTube video id.
        let key: String
        let name: String
        /// "Trailer" / "Teaser" / ...
        let type: String
        let official: Bool
        /// nil: the show / movie itself. Otherwise the season the video belongs to.
        let season: Int?
        var id: String { key }
        var label: String { season.map { "Season \($0) · \(type)" } ?? type }
        var thumbURL: URL? { URL(string: "https://img.youtube.com/vi/\(key)/hqdefault.jpg") }
        var watchURL: URL? { URL(string: "https://www.youtube.com/watch?v=\(key)") }
    }

    private var trailersCache: [String: [TrailerHit]] = [:]

    /// Best YouTube clips of one /videos answer: trailers, then teasers (anything else only when there are none).
    private nonisolated static func pickTrailers(_ list: [TMDBVideosResponse.V], season: Int?, limit: Int) -> [TrailerHit] {
        let all = list.compactMap { v -> (TrailerHit, String)? in
            guard v.site == "YouTube", let key = v.key, !key.isEmpty else { return nil }
            return (TrailerHit(key: key, name: v.name ?? "Trailer", type: v.type ?? "Video",
                               official: v.official ?? false, season: season), v.published_at ?? "")
        }
        func rank(_ t: String) -> Int { t == "Trailer" ? 0 : (t == "Teaser" ? 1 : 2) }
        var pool = all.filter { $0.0.type == "Trailer" || $0.0.type == "Teaser" }
        if pool.isEmpty { pool = all }
        pool.sort { a, b in
            if rank(a.0.type) != rank(b.0.type) { return rank(a.0.type) < rank(b.0.type) }
            if a.0.official != b.0.official { return a.0.official }
            return a.1 > b.1
        }
        return Array(pool.map(\.0).prefix(limit))
    }

    /// Trailers (then teasers) of a movie or show, YouTube only. For a series: the show's own videos first, then
    /// each season's (TMDB keeps season trailers on the season, not on the show). Looks the title up by IMDb id
    /// (the user's pin wins), then by title (+ year). Failures are not cached.
    func trailers(showKey: String, title: String, imdbID: String?, year: String?,
                  isSeries: Bool) async -> (hits: [TrailerHit], error: String?) {
        guard hasKey else { return ([], "Add a TMDB key in Settings › API Manager.") }
        let ck = (isSeries ? "trailer-tv2|" : "trailer-movie|") + resolveKey(showKey, imdbID)
        if let hit = trailersCache[ck] { return (hit, nil) }
        let apiKey = currentKey
        let lookupIMDb = imdbOverride(for: showKey) ?? imdbID
        let kind = isSeries ? "tv" : "movie"
        let lang: [URLQueryItem] = [.init(name: "language", value: "en-US"),
                                    .init(name: "include_video_language", value: "en,null")]

        let result = await Task.detached(priority: .userInitiated) { () async -> (hits: [TrailerHit], error: String?) in
            do {
                var tmdbID: Int?
                if let lookupIMDb,
                   let r = try? await Self.get(TMDBIDFind.self, path: "find/\(lookupIMDb)",
                                               query: [.init(name: "external_source", value: "imdb_id")], apiKey: apiKey) {
                    tmdbID = (isSeries ? r.tv_results : r.movie_results).first?.id
                }
                if tmdbID == nil {
                    let q = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !q.isEmpty else { return ([], nil) }
                    var query: [URLQueryItem] = [.init(name: "query", value: q)]
                    if let year, year.count == 4 {
                        query.append(.init(name: isSeries ? "first_air_date_year" : "year", value: year))
                    }
                    let r = try await Self.get(TMDBRelatedList.self, path: "search/\(kind)", query: query, apiKey: apiKey)
                    tmdbID = r.results.first?.id
                }
                guard let tmdbID else { return ([], nil) }

                let main = try await Self.get(TMDBVideosResponse.self, path: "\(kind)/\(tmdbID)/videos",
                                              query: lang, apiKey: apiKey)
                var out = Self.pickTrailers(main.results ?? [], season: nil, limit: isSeries ? 2 : 6)

                if isSeries {
                    // One request for the season list, then every season's videos at once.
                    let info = try? await Self.get(TMDBShowSeasons.self, path: "tv/\(tmdbID)", query: [], apiKey: apiKey)
                    let numbers = (info?.seasons ?? []).map(\.season_number).filter { $0 > 0 }.sorted().prefix(25)
                    var bySeason: [Int: [TrailerHit]] = [:]
                    await withTaskGroup(of: (Int, [TrailerHit]).self) { group in
                        for n in numbers {
                            group.addTask {
                                let r = try? await Self.get(TMDBVideosResponse.self, path: "tv/\(tmdbID)/season/\(n)/videos",
                                                            query: lang, apiKey: apiKey)
                                return (n, Self.pickTrailers(r?.results ?? [], season: n, limit: 2))
                            }
                        }
                        for await (n, list) in group { bySeason[n] = list }
                    }
                    for n in numbers { out += bySeason[n] ?? [] }
                }

                var seen = Set<String>()
                return (out.filter { seen.insert($0.key).inserted }, nil)
            } catch let e as TMDBError {
                return ([], e.notFound ? nil : e.message)
            } catch {
                return ([], error.localizedDescription)
            }
        }.value

        if result.error == nil { trailersCache[ck] = result.hits }
        return result
    }

    // MARK: Network

    private nonisolated static func get<T: Decodable>(_ type: T.Type, path: String,
                                                      query: [URLQueryItem], apiKey: String) async throws -> T {
        var c = URLComponents(string: "https://api.themoviedb.org/3/" + path)!
        var items = query
        let bearer = apiKey.hasPrefix("eyJ")   // v4 read-access token is a JWT
        if !bearer { items.append(.init(name: "api_key", value: apiKey)) }
        c.queryItems = items
        guard let url = c.url else { throw TMDBError(message: "Bad URL") }
        var req = URLRequest(url: url)
        if bearer { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }

        let (data, resp) = try await APIKeyNetwork.session.data(for: req)
        if let http = resp as? HTTPURLResponse {
            switch http.statusCode {
            case 200..<300: break
            case 401:
                APIKeyNetwork.reportBadKey(.tmdb, status: 401)   // resync once; a new key bumps `generation`
                throw TMDBError(message: "Invalid TMDB API key.")
            case 404: throw TMDBError(message: "Not found", notFound: true)
            case 429: throw TMDBError(message: "TMDB rate limit reached. Try again shortly.")
            default: throw TMDBError(message: "TMDB error (\(http.statusCode)).")
            }
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private nonisolated static func resolveShow(apiKey: String, imdbID: String?, title: String) async throws -> Int {
        if let imdbID {
            let r = try await get(TMDBFindResponse.self, path: "find/\(imdbID)",
                                  query: [.init(name: "external_source", value: "imdb_id")], apiKey: apiKey)
            if let first = r.tv_results.first { return first.id }
        }
        let r = try await get(TMDBSearchResponse.self, path: "search/tv",
                              query: [.init(name: "query", value: title)], apiKey: apiKey)
        if let first = r.results.first { return first.id }
        throw TMDBError(message: "No TMDB match", notFound: true)
    }

    private nonisolated static func fetchSeason(apiKey: String, tvID: Int, season: Int) async throws -> [EpisodeInfo] {
        let r = try await get(TMDBSeasonResponse.self, path: "tv/\(tvID)/season/\(season)",
                              query: [.init(name: "language", value: "en-US")], apiKey: apiKey)
        return r.episodes.map { EpisodeInfo(number: $0.episode_number, still: $0.still_path, name: $0.name) }
    }

    // MARK: Same show?

    /// True when searching TMDB for `title` (any language) finds the show with this IMDb id.
    /// nil when it couldn't be checked (no key, offline).
    func search(_ title: String, finds imdbID: String) async -> Bool? {
        guard hasKey else { return nil }
        let apiKey = currentKey
        return await Task.detached(priority: .utility) { () async -> Bool? in
            do {
                let found = try await Self.get(TMDBFindResponse.self, path: "find/\(imdbID)",
                                               query: [.init(name: "external_source", value: "imdb_id")], apiKey: apiKey)
                guard let id = found.tv_results.first?.id else { return false }
                let r = try await Self.get(TMDBSearchResponse.self, path: "search/tv",
                                           query: [.init(name: "query", value: title)], apiKey: apiKey)
                return r.results.contains { $0.id == id }
            } catch {
                return nil
            }
        }.value
    }

    // MARK: Season sizes (Season Layout › Auto)

    /// Episodes per season (season 1, 2, 3 …; specials left out) as TMDB lists them. Used by Season Layout › Auto.
    func seasonSizes(showKey: String, title: String, imdbID: String?) async -> (sizes: [Int], error: String?) {
        guard hasKey else { return ([], "Add a TMDB key in Settings › API Manager.") }
        let apiKey = currentKey
        let lookup = imdbOverride(for: showKey) ?? imdbID
        return await Task.detached(priority: .userInitiated) { () async -> (sizes: [Int], error: String?) in
            do {
                let id = try await Self.resolveShow(apiKey: apiKey, imdbID: lookup, title: title)
                let r = try await Self.get(TMDBShowSeasons.self, path: "tv/\(id)", query: [], apiKey: apiKey)
                let sizes = (r.seasons ?? [])
                    .filter { $0.season_number > 0 && ($0.episode_count ?? 0) > 0 }
                    .sorted { $0.season_number < $1.season_number }
                    .map { $0.episode_count ?? 0 }
                return (sizes, sizes.isEmpty ? "TMDB has no season list for this show." : nil)
            } catch let e as TMDBError {
                return ([], e.notFound ? "No TMDB match for this show." : e.message)
            } catch {
                return ([], error.localizedDescription)
            }
        }.value
    }

    // MARK: Disk cache (seasons expire after 3 days so new stills show up)

    private nonisolated static var cacheDir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tmdb-seasons", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private nonisolated static func file(_ key: String) -> URL {
        cacheDir.appendingPathComponent(key.replacingOccurrences(of: "|", with: "_") + ".json")
    }

    private nonisolated static func readDisk(_ key: String) -> [EpisodeInfo]? {
        let f = file(key)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: f.path),
           let date = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(date) > 3 * 24 * 3600 { return nil }
        guard let d = try? Data(contentsOf: f) else { return nil }
        return try? JSONDecoder().decode([EpisodeInfo].self, from: d)
    }

    private nonisolated static func writeDisk(_ key: String, _ list: [EpisodeInfo]) {
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: file(key), options: .atomic) }
    }
}

// MARK: - Thumbnail view

struct EpisodeThumbnail: View {
    let urlString: String?
    let number: Int

    static let width: CGFloat = 96
    static let height: CGFloat = 54

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.white.opacity(0.1)
                Text(String(format: "E%02d", number))
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
            }
        }
        .frame(width: Self.width, height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.08)))
        .task(id: urlString) {
            image = await PosterLoader.load(urlString)
        }
    }
}
