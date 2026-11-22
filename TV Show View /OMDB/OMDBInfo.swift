//
//  OMDBInfo.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//
//  OMDB client + caching for posters / movie & TV info.
//  • OMDBInfo        – decoded OMDB response
//  • OMDBStore       – shared observable store (API key, info cache, lookups)
//  • PosterLoader    – memory + disk cache for poster images
//
//  Get a free key at https://www.omdbapi.com/apikey.aspx
//  The key comes from API Manager (APIKeySnapshot / .omdb): local override > keys.json on R2 >
//  the old "omdb.apiKey" UserDefaults copy (migration only). OMDB only accepts the key as the
//  `apikey` query item, so every request goes through APIKeyNetwork.session (no disk URLCache).
//

import SwiftUI
import UIKit

// MARK: - Model

struct OMDBInfo: Codable, Hashable {
    var title: String?
    var year: String?
    var rated: String?
    var released: String?
    var runtime: String?
    var genre: String?
    var director: String?
    var writer: String?
    var actors: String?
    var plot: String?
    var language: String?
    var country: String?
    var awards: String?
    var poster: String?
    var imdbRating: String?
    var imdbVotes: String?
    var imdbID: String?
    var type: String?
    var totalSeasons: String?
    var response: String?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case title = "Title", year = "Year", rated = "Rated", released = "Released"
        case runtime = "Runtime", genre = "Genre", director = "Director", writer = "Writer"
        case actors = "Actors", plot = "Plot", language = "Language", country = "Country"
        case awards = "Awards", poster = "Poster", type = "Type"
        case response = "Response", error = "Error"
        case imdbRating, imdbVotes, imdbID, totalSeasons
    }

    /// OMDB uses "N/A" for missing values.
    private static func v(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s != "N/A" else { return nil }
        return s
    }

    var posterURL: String?   { Self.v(poster) }
    var ratingText: String?  { Self.v(imdbRating) }
    var ratedText: String?   { Self.v(rated) }
    var yearText: String?    { Self.v(year) }
    var runtimeText: String? { Self.v(runtime) }
    var genreText: String?   { Self.v(genre) }
    var plotText: String?    { Self.v(plot) }
    var directorText: String? { Self.v(director) }
    var writerText: String?  { Self.v(writer) }
    var actorsText: String?  { Self.v(actors) }
    var languageText: String? { Self.v(language) }
    var countryText: String? { Self.v(country) }
    var awardsText: String?  { Self.v(awards) }
    var votesText: String?   { Self.v(imdbVotes) }
    var seasonsText: String? { Self.v(totalSeasons) }
    var imdbIDText: String?  { Self.v(imdbID) }
    var imdbURL: URL? {
        guard let id = Self.v(imdbID) else { return nil }
        return URL(string: "https://www.imdb.com/title/\(id)/")
    }
}

// MARK: - Synced IMDb pin

/// A manual IMDb ID ("Source") chosen for a library title. Keyed by the library key.
/// "Reset to Automatic" stays as a "removed" record so it syncs; the newest record wins when merging devices.
struct OMDBOverrideEntry: Codable, Identifiable, Hashable {
    var id: String
    var imdbID: String?
    var updated: Date
    var removed: Bool
}

/// `?i=tt…&Season=N` answer: the episode list of one season (+ totalSeasons).
private struct OMDBSeasonResponse: Decodable {
    struct Ep: Decodable {
        let episode: String?
        enum CodingKeys: String, CodingKey { case episode = "Episode" }
    }
    let episodes: [Ep]?
    let totalSeasons: String?
    let response: String?
    let error: String?
    enum CodingKeys: String, CodingKey {
        case episodes = "Episodes", totalSeasons, response = "Response", error = "Error"
    }
}

// MARK: - Store

@MainActor
final class OMDBStore: ObservableObject {
    static let shared = OMDBStore()

    @Published private(set) var items: [String: OMDBInfo] = [:]
    @Published private(set) var missing: Set<String> = []
    /// Bumps whenever the key changes so views re-run their lookups.
    @Published private(set) var generation = 0
    @Published private(set) var lastError: String?
    @Published private(set) var hasKey: Bool

    private var inflight: Set<String> = []
    /// The key in use (never published, never logged).
    private var secret: APISecret?
    private var keyTask: Task<Void, Never>?

    /// The key itself. Kept so old call sites compile; keys are edited in API Manager now.
    @available(*, deprecated, message: "Replace the key field with APIKeyManagerRow(.omdb). Use hasKey for checks.")
    var apiKey: String { secret?.reveal() ?? "" }

    private var currentKey: String { secret?.reveal() ?? "" }

    private init() {
        secret = APIKeySnapshot.secret(.omdb)
        hasKey = secret != nil
        let d = UserDefaults.standard
        var migrated = false
        if let data = d.data(forKey: "omdb.imdbOverrides.v2"),
           let decoded = try? JSONDecoder().decode([OMDBOverrideEntry].self, from: data) {
            overrideRecords = Self.overridesByID(Self.prunedOverrides(decoded))
        } else if let old = d.dictionary(forKey: "omdb.imdbOverrides") as? [String: String] {
            let now = Date()
            overrideRecords = old.reduce(into: [:]) { out, pair in
                out[pair.key] = OMDBOverrideEntry(id: pair.key, imdbID: pair.value, updated: now, removed: false)
            }
            migrated = true
        }
        overrides = Self.activeOverrides(overrideRecords)
        if migrated { persistOverrides() }
        keyTask = Task { [weak self] in
            for await event in APIKeyEvents.shared.subscribe() {
                guard case .keysChanged = event else { continue }
                self?.keyMayHaveChanged()
            }
        }
    }

    /// Saves a local override in API Manager (empty clears it; keys.json then applies again).
    @available(*, deprecated, message: "Replace the key field with APIKeyManagerRow(.omdb).")
    func setKey(_ key: String) {
        try? APIKeyResolver.setOverrideNow(.omdb, value: key)
        keyMayHaveChanged()
    }

    private func keyMayHaveChanged() {
        let now = APIKeySnapshot.secret(.omdb)
        guard now != secret else { return }
        secret = now
        hasKey = now != nil
        missing = []
        lastError = nil
        generation += 1
    }

    /// "Invalid API key!" starts the resync / auto-heal path. "Request limit reached!" does not.
    private func note(_ message: String) -> String {
        if message.localizedCaseInsensitiveContains("invalid api key") {
            APIKeyNetwork.reportBadKey(.omdb, status: 401)
        }
        return APIKeyRedaction.scrub(message)
    }

    func info(for key: String) -> OMDBInfo? { items[key] }

    // MARK: Manual source (IMDb ID override)

    private let overridesV2Defaults = "omdb.imdbOverrides.v2"   // v1 was a plain dictionary (migrated)

    /// Every record, including "removed" ones (needed for sync).
    private var overrideRecords: [String: OMDBOverrideEntry] = [:]

    /// library key -> IMDb ID chosen by the user (fixes wrong / missing matches). Active pins only.
    @Published private(set) var overrides: [String: String] = [:]

    func hasOverride(_ key: String) -> Bool { overrides[key] != nil }

    /// Extracts "tt1234567" from a bare ID or any IMDb URL.
    nonisolated static func parseIMDbID(_ text: String) -> String? {
        guard let r = text.range(of: #"tt\d{6,10}"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return text[r].lowercased()
    }

    func setOverride(key: String, imdbID: String) {
        overrideRecords[key] = OMDBOverrideEntry(id: key, imdbID: imdbID, updated: Date(), removed: false)
        overridesChanged()
        resetEntry(key)
    }

    func clearOverride(key: String) {
        if hasOverride(key) {
            overrideRecords[key] = OMDBOverrideEntry(id: key, imdbID: nil, updated: Date(), removed: true)
            overridesChanged()
        }
        resetEntry(key)
    }

    // MARK: Sync (manual sources)

    /// Copy of every record (resets included), for Drive sync.
    func snapshotOverrides() -> [OMDBOverrideEntry] { Array(overrideRecords.values) }

    /// Merges records from another device: per title the most recently changed one wins.
    /// Does not post `streamSyncDirty` (no sync loop). Titles whose source changed are re-fetched.
    func mergeOverrides(_ remote: [OMDBOverrideEntry]) {
        var changedKeys: [String] = []
        var touched = false
        for r in remote {
            if let l = overrideRecords[r.id], l.updated >= r.updated { continue }
            let before = overrides[r.id]
            overrideRecords[r.id] = r
            touched = true
            if before != (r.removed ? nil : r.imdbID) { changedKeys.append(r.id) }
        }
        guard touched else { return }
        overrideRecords = Self.overridesByID(Self.prunedOverrides(Array(overrideRecords.values)))
        overrides = Self.activeOverrides(overrideRecords)
        persistOverrides()
        for k in changedKeys { resetEntry(k) }
    }

    private func overridesChanged() {
        overrides = Self.activeOverrides(overrideRecords)
        persistOverrides()
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    private func persistOverrides() {
        if let data = try? JSONEncoder().encode(Array(overrideRecords.values)) {
            UserDefaults.standard.set(data, forKey: overridesV2Defaults)
        }
    }

    private static func activeOverrides(_ records: [String: OMDBOverrideEntry]) -> [String: String] {
        records.compactMapValues { $0.removed ? nil : $0.imdbID }
    }

    private static func overridesByID(_ list: [OMDBOverrideEntry]) -> [String: OMDBOverrideEntry] {
        Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updated >= b.updated ? a : b })
    }

    /// Reset records older than 180 days are dropped.
    private static func prunedOverrides(_ list: [OMDBOverrideEntry]) -> [OMDBOverrideEntry] {
        let cutoff = Date().addingTimeInterval(-180 * 24 * 60 * 60)
        return list.filter { !($0.removed && $0.updated < cutoff) }
    }

    private func resetEntry(_ key: String) {
        items[key] = nil
        missing.remove(key)
        lastError = nil
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: Self.file(key)) }
        generation += 1
    }

    struct SearchHit: Identifiable, Hashable, Decodable {
        let title: String
        let year: String?
        let imdbID: String
        let type: String?
        let poster: String?
        var id: String { imdbID }
        var posterURL: String? { (poster == nil || poster == "N/A") ? nil : poster }

        enum CodingKeys: String, CodingKey {
            case title = "Title", year = "Year", imdbID, type = "Type", poster = "Poster"
        }
    }

    private struct SearchResponse: Decodable {
        let search: [SearchHit]?
        let response: String?
        let error: String?
        enum CodingKeys: String, CodingKey { case search = "Search", response = "Response", error = "Error" }
    }

    /// Free-text search on OMDB. Returns hits, or an error message ("" means no results).
    func search(_ query: String, series: Bool) async -> (hits: [SearchHit], error: String?) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return ([], nil) }
        guard hasKey else { return ([], "Add an OMDB API key in Settings › API Manager.") }
        let apiKey = currentKey
        let result: (hits: [SearchHit], error: String?) = await Task.detached(priority: .userInitiated) {
            var c = URLComponents(string: "https://www.omdbapi.com/")!
            c.queryItems = [
                .init(name: "apikey", value: apiKey),
                .init(name: "s", value: q),
                .init(name: "type", value: series ? "series" : "movie")
            ]
            guard let url = c.url else { return ([], "Bad URL") }
            do {
                let (data, _) = try await APIKeyNetwork.session.data(from: url)
                let r = try JSONDecoder().decode(SearchResponse.self, from: data)
                if r.response == "True" { return (r.search ?? [], nil) }
                let err = r.error ?? "Unknown error"
                if err.localizedCaseInsensitiveContains("not found") { return ([], nil) }
                return ([], err)
            } catch {
                return ([], error.localizedDescription)
            }
        }.value
        return (result.hits, result.error.map(note))
    }

    /// Looks up `title` (and optional `year`), using memory → disk → network.
    func load(key: String, title: String, year: Int?, isSeries: Bool) async {
        if items[key] != nil || missing.contains(key) || inflight.contains(key) { return }

        if let cached = await Task.detached(priority: .utility, operation: { Self.readDisk(key) }).value {
            items[key] = cached
            return
        }
        guard hasKey else { return }

        inflight.insert(key)
        defer { inflight.remove(key) }

        let apiKey = currentKey
        let forcedID = overrides[key]
        let outcome = await Task.detached(priority: .userInitiated) {
            await Self.fetch(apiKey: apiKey, title: title, year: year, isSeries: isSeries, imdbID: forcedID)
        }.value
        // The source may have been changed while this request was in flight.
        guard overrides[key] == forcedID else { return }

        switch outcome {
        case .found(let info):
            items[key] = info
            lastError = nil
            let copy = info
            Task.detached(priority: .utility) { Self.writeDisk(key, copy) }
        case .notFound:
            missing.insert(key)
        case .failure(let message):
            lastError = note(message)   // transient / key problem: don't mark as missing
        }
    }

    // MARK: Network

    private enum Outcome { case found(OMDBInfo), notFound, failure(String) }

    private nonisolated static func fetch(apiKey: String, title: String, year: Int?, isSeries: Bool,
                                          imdbID: String? = nil) async -> Outcome {
        var c = URLComponents(string: "https://www.omdbapi.com/")!
        var q: [URLQueryItem] = [
            .init(name: "apikey", value: apiKey),
            .init(name: "plot", value: "full")
        ]
        if let imdbID {
            // Manual source: exact lookup by IMDb ID (ignores title / year / type).
            q.append(.init(name: "i", value: imdbID))
        } else {
            q.append(.init(name: "t", value: title))
            q.append(.init(name: "type", value: isSeries ? "series" : "movie"))
            if let year, !isSeries { q.append(.init(name: "y", value: String(year))) }
        }
        c.queryItems = q
        guard let url = c.url else { return .failure("Bad URL") }

        do {
            let (data, _) = try await APIKeyNetwork.session.data(from: url)
            let info = try JSONDecoder().decode(OMDBInfo.self, from: data)
            if info.response == "True" { return .found(info) }
            let err = info.error ?? "Unknown error"
            if err.localizedCaseInsensitiveContains("not found") { return .notFound }
            return .failure(err)   // e.g. "Invalid API key!", "Request limit reached!"
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: Season sizes (Season Layout › Auto)

    /// Episodes per season as IMDb lists them (through OMDB): season 1, 2, 3 … Season 1 also tells how many seasons there are.
    func seasonSizes(imdbID: String) async -> (sizes: [Int], error: String?) {
        guard hasKey else { return ([], "Add an OMDB API key in Settings › API Manager.") }
        let apiKey = currentKey
        let result = await Task.detached(priority: .userInitiated) { () async -> (sizes: [Int], error: String?) in
            do {
                let first = try await Self.fetchSeason(apiKey: apiKey, imdbID: imdbID, season: 1)
                guard first.response == "True" else { return ([], first.error ?? "IMDb has no seasons for this id.") }
                let total = min(max(Int(first.totalSeasons ?? "") ?? 1, 1), 40)
                var sizes = [Int](repeating: 0, count: total)
                sizes[0] = first.episodes?.count ?? 0
                if total > 1 {
                    try await withThrowingTaskGroup(of: (Int, Int).self) { group in
                        for s in 2...total {
                            group.addTask {
                                let r = try await Self.fetchSeason(apiKey: apiKey, imdbID: imdbID, season: s)
                                return (s - 1, r.response == "True" ? (r.episodes?.count ?? 0) : 0)
                            }
                        }
                        for try await (i, n) in group { sizes[i] = n }
                    }
                }
                let clean = sizes.filter { $0 > 0 }
                return (clean, clean.isEmpty ? "IMDb lists no episodes for this show." : nil)
            } catch {
                return ([], error.localizedDescription)
            }
        }.value
        return (result.sizes, result.error.map(note))
    }

    private nonisolated static func fetchSeason(apiKey: String, imdbID: String, season: Int) async throws -> OMDBSeasonResponse {
        var c = URLComponents(string: "https://www.omdbapi.com/")!
        c.queryItems = [.init(name: "apikey", value: apiKey), .init(name: "i", value: imdbID),
                        .init(name: "Season", value: String(season))]
        guard let url = c.url else { throw URLError(.badURL) }
        let (data, _) = try await APIKeyNetwork.session.data(from: url)
        return try JSONDecoder().decode(OMDBSeasonResponse.self, from: data)
    }

    // MARK: Disk cache

    private nonisolated static var cacheDir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("omdb-info", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private nonisolated static func file(_ key: String) -> URL {
        let safe = Data(key.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return cacheDir.appendingPathComponent(String(safe.prefix(180)) + ".json")
    }

    private nonisolated static func readDisk(_ key: String) -> OMDBInfo? {
        guard let d = try? Data(contentsOf: file(key)) else { return nil }
        return try? JSONDecoder().decode(OMDBInfo.self, from: d)
    }

    private nonisolated static func writeDisk(_ key: String, _ info: OMDBInfo) {
        if let d = try? JSONEncoder().encode(info) { try? d.write(to: file(key), options: .atomic) }
    }
}

// MARK: - Poster loader

enum PosterLoader {
    private static let memory = NSCache<NSString, UIImage>()

    private static var dir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("omdb-posters", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func load(_ urlString: String?) async -> UIImage? {
        guard let urlString, let url = URL(string: urlString) else { return nil }
        let key = urlString as NSString
        if let img = memory.object(forKey: key) { return img }

        let safe = Data(urlString.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        let path = dir.appendingPathComponent(String(safe.suffix(120)))

        if let d = try? Data(contentsOf: path), let img = UIImage(data: d) {
            memory.setObject(img, forKey: key)
            return img
        }
        guard let (data, _) = try? await URLSession.shared.data(from: url), let img = UIImage(data: data) else { return nil }
        try? data.write(to: path, options: .atomic)
        memory.setObject(img, forKey: key)
        return img
    }
}
