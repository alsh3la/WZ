//
//  TVMazeEngine.swift
//  Grim
//
//  TVMaze (https://www.tvmaze.com/api) as a helper next to TMDB.
//  No API key needed. TV shows only (no movies).
//
//  • TVMaze… models      – show, episode, cast, crew, season, images, person credits, schedule
//  • TVMazeClient        – actor: throttled (20 calls / 10 s limit), retried, de-duplicated,
//                          cached on disk with a TTL (stale copy is served when offline)
//  • TVMazeQuery         – how a title is identified (IMDb id, TVDB id, title + year)
//  • TVMazeStore         – @MainActor ObservableObject, same style as TMDBStore:
//                          resolves the TVMaze show id, loads bundle + episodes, sync readers for views
//
//  Show lookup order: IMDb id → TheTVDB id → title search (exact name, then year).
//  One request returns show + cast + crew + seasons + AKAs + next / previous episode (embed).
//
//  TVMaze data is CC BY-SA: show "Data from TVMaze.com" somewhere in the app.
//

import CryptoKit
import SwiftUI

// MARK: - Errors

enum TVMazeError: LocalizedError {
    case badURL
    case notFound
    case rateLimited
    case http(Int)
    case decoding

    var errorDescription: String? {
        switch self {
        case .badURL: return "Bad TVMaze URL."
        case .notFound: return "Not found on TVMaze."
        case .rateLimited: return "TVMaze rate limit reached. Try again shortly."
        case .http(let code): return "TVMaze error (\(code))."
        case .decoding: return "Couldn't read TVMaze's answer."
        }
    }
}

// MARK: - Helpers

enum TVMazeText {
    /// TVMaze summaries are HTML ("<p><b>Name</b> text</p>"). Returns plain text, nil when empty.
    static func plain(_ html: String?) -> String? {
        guard var s = html, !s.isEmpty else { return nil }
        s = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "</p>\\s*<p>", with: "\n\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&#039;", "'"), ("&apos;", "'"),
            ("&rsquo;", "’"), ("&lsquo;", "‘"), ("&ldquo;", "“"), ("&rdquo;", "”"),
            ("&hellip;", "…"), ("&mdash;", "—"), ("&ndash;", "–"),
            ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&"),
        ]
        for (from, to) in entities { s = s.replacingOccurrences(of: from, with: to) }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }
}

enum TVMazeDates {
    nonisolated(unsafe) private static let stampFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    nonisolated(unsafe) private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// "2013-06-24T22:00:00+00:00" -> the exact broadcast instant.
    static func stamp(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        return stampFormatter.date(from: s)
    }

    /// "2013-06-24" -> that calendar day at 00:00 UTC.
    static func day(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        return dayFormatter.date(from: s)
    }

    static func dayString(_ date: Date) -> String { dayFormatter.string(from: date) }
}

// MARK: - Models

struct TVMazeImage: Codable, Hashable, Sendable {
    let medium: String?
    let original: String?
    var mediumURL: URL? { URL.lenientSecure(medium) }
    var originalURL: URL? { URL.lenientSecure(original) }
}

struct TVMazeRating: Codable, Hashable, Sendable {
    let average: Double?
}

struct TVMazeCountry: Codable, Hashable, Sendable {
    let name: String?
    let code: String?
    let timezone: String?
}

struct TVMazeNetwork: Codable, Hashable, Sendable {
    let id: Int?
    let name: String?
    let country: TVMazeCountry?
    let officialSite: String?
}

struct TVMazeSchedule: Codable, Hashable, Sendable {
    let time: String?
    let days: [String]?
}

struct TVMazeExternals: Codable, Hashable, Sendable {
    let tvrage: Int?
    let thetvdb: Int?
    let imdb: String?
}

struct TVMazeShow: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let url: String?
    let name: String
    let type: String?
    let language: String?
    let genres: [String]?
    let status: String?
    let runtime: Int?
    let averageRuntime: Int?
    let premiered: String?
    let ended: String?
    let officialSite: String?
    let schedule: TVMazeSchedule?
    let rating: TVMazeRating?
    let weight: Int?
    let network: TVMazeNetwork?
    let webChannel: TVMazeNetwork?
    let externals: TVMazeExternals?
    let image: TVMazeImage?
    let summary: String?
    let updated: Int?

    var genreList: [String] { genres ?? [] }
    var plainSummary: String? { TVMazeText.plain(summary) }
    var posterURL: URL? { image?.originalURL ?? image?.mediumURL }
    var imdbID: String? { externals?.imdb }
    var tvdbID: Int? { externals?.thetvdb }
    var ratingValue: Double? { rating?.average }
    var premiereDate: Date? { TVMazeDates.day(premiered) }
    var endedDate: Date? { TVMazeDates.day(ended) }
    var premiereYear: Int? { premiered.flatMap { Int($0.prefix(4)) } }
    var isRunning: Bool { status?.lowercased() == "running" }
    /// Network or streaming service, e.g. "HBO" / "Netflix".
    var broadcaster: String? { network?.name ?? webChannel?.name }
    /// "Mon, Tue at 21:00" (empty when TVMaze has no schedule).
    var scheduleText: String? {
        guard let days = schedule?.days, !days.isEmpty else { return nil }
        let d = days.joined(separator: ", ")
        if let t = schedule?.time, !t.isEmpty { return "\(d) at \(t)" }
        return d
    }
    /// Typical episode length in minutes.
    var typicalRuntime: Int? { averageRuntime ?? runtime }
}

struct TVMazeEpisode: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let url: String?
    let name: String?
    let season: Int
    /// nil for specials.
    let number: Int?
    /// "regular", "significant_special", "insignificant_special"
    let type: String?
    /// Local broadcast calendar day, "2013-06-24".
    let airdate: String?
    let airtime: String?
    /// Exact UTC instant, "2013-06-25T01:00:00+00:00".
    let airstamp: String?
    let runtime: Int?
    let rating: TVMazeRating?
    let image: TVMazeImage?
    let summary: String?

    var isSpecial: Bool { number == nil || (type ?? "regular") != "regular" }
    var plainSummary: String? { TVMazeText.plain(summary) }
    var stillURL: URL? { image?.mediumURL ?? image?.originalURL }
    var ratingValue: Double? { rating?.average }
    var hasKnownTime: Bool { !(airtime ?? "").isEmpty }

    /// Exact broadcast instant (falls back to the calendar day at 00:00 UTC).
    var airDate: Date? { TVMazeDates.stamp(airstamp) ?? TVMazeDates.day(airdate) }
    /// Calendar day the episode is released (what a "release date" label should show).
    var releaseDay: Date? { TVMazeDates.day(airdate) }
    var hasAired: Bool { (airDate ?? .distantFuture) <= Date() }

    /// "24 Jun 2013", formatted for the calendar day (not shifted by the device time zone).
    var releaseText: String? {
        guard let d = releaseDay else { return nil }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return d.formatted(style)
    }
}

struct TVMazePerson: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let url: String?
    let name: String
    let country: TVMazeCountry?
    let birthday: String?
    let deathday: String?
    let gender: String?
    let image: TVMazeImage?

    var photoURL: URL? { image?.mediumURL ?? image?.originalURL }
    var photoOriginalURL: URL? { image?.originalURL ?? image?.mediumURL }
}

struct TVMazeCharacter: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let url: String?
    let name: String
    let image: TVMazeImage?

    var imageURL: URL? { image?.mediumURL ?? image?.originalURL }
}

struct TVMazeCastMember: Codable, Identifiable, Hashable, Sendable {
    let person: TVMazePerson
    let character: TVMazeCharacter
    let selfRole: Bool?
    let voice: Bool?

    var id: String { "\(person.id)-\(character.id)" }
    var isVoice: Bool { voice ?? false }

    private enum CodingKeys: String, CodingKey {
        case person, character, voice
        case selfRole = "self"
    }
}

struct TVMazeCrewMember: Codable, Identifiable, Hashable, Sendable {
    /// "Creator", "Executive Producer", "Producer", "Developer"…
    let type: String
    let person: TVMazePerson

    var id: String { "\(person.id)-\(type)" }
}

struct TVMazeSeason: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let url: String?
    let number: Int?
    let name: String?
    let episodeOrder: Int?
    let premiereDate: String?
    let endDate: String?
    let network: TVMazeNetwork?
    let webChannel: TVMazeNetwork?
    let image: TVMazeImage?
    let summary: String?

    var plainSummary: String? { TVMazeText.plain(summary) }
    var premiere: Date? { TVMazeDates.day(premiereDate) }
    var end: Date? { TVMazeDates.day(endDate) }
}

struct TVMazeAKA: Codable, Hashable, Sendable {
    let name: String
    let country: TVMazeCountry?
}

struct TVMazeSearchHit: Decodable, Identifiable, Hashable, Sendable {
    let score: Double
    let show: TVMazeShow
    var id: Int { show.id }
}

struct TVMazePersonHit: Decodable, Identifiable, Hashable, Sendable {
    let score: Double
    let person: TVMazePerson
    var id: Int { person.id }
}

/// One entry of /shows/:id/images (poster, banner, background, typography).
struct TVMazeShowImage: Decodable, Identifiable, Hashable, Sendable {
    struct Resolution: Decodable, Hashable, Sendable {
        let url: String
        let width: Int?
        let height: Int?
    }
    struct Resolutions: Decodable, Hashable, Sendable {
        let original: Resolution?
        let medium: Resolution?
    }

    let id: Int
    let type: String?
    let main: Bool?
    let resolutions: Resolutions?

    var originalURL: URL? { URL.lenientSecure(resolutions?.original?.url) }
    var mediumURL: URL? { URL.lenientSecure(resolutions?.medium?.url ?? resolutions?.original?.url) }
    var isPoster: Bool { type == "poster" }
    var isBackground: Bool { type == "background" }
    var isBanner: Bool { type == "banner" }
}

/// /people/:id/castcredits?embed=show
struct TVMazeCastCredit: Decodable, Identifiable, Hashable, Sendable {
    let show: TVMazeShow?
    let selfRole: Bool?
    let voice: Bool?
    var id: Int { show?.id ?? 0 }

    private enum CodingKeys: String, CodingKey {
        case voice, embedded = "_embedded"
        case selfRole = "self"
    }
    private struct Embedded: Decodable { let show: TVMazeShow? }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selfRole = try c.decodeIfPresent(Bool.self, forKey: .selfRole)
        voice = try c.decodeIfPresent(Bool.self, forKey: .voice)
        show = try c.decodeIfPresent(Embedded.self, forKey: .embedded)?.show
    }
}

/// /schedule?country=US&date=… (an episode plus its show)
struct TVMazeScheduleEntry: Decodable, Identifiable, Hashable, Sendable {
    let episode: TVMazeEpisode
    let show: TVMazeShow?
    var id: Int { episode.id }

    private enum Keys: String, CodingKey { case embedded = "_embedded" }
    private struct Embedded: Decodable { let show: TVMazeShow? }

    init(from decoder: Decoder) throws {
        episode = try TVMazeEpisode(from: decoder)
        let c = try decoder.container(keyedBy: Keys.self)
        show = try c.decodeIfPresent(Embedded.self, forKey: .embedded)?.show
    }
}

/// Show + cast + crew + seasons + AKAs + next / previous episode, from ONE request.
struct TVMazeShowBundle: Decodable, Hashable, Sendable {
    let show: TVMazeShow
    let cast: [TVMazeCastMember]
    let crew: [TVMazeCrewMember]
    let seasons: [TVMazeSeason]
    let akas: [TVMazeAKA]
    /// As of the moment the bundle was fetched; use `TVMazeStore.nextEpisode(for:)` for a live answer.
    let nextEpisode: TVMazeEpisode?
    let previousEpisode: TVMazeEpisode?

    private enum Keys: String, CodingKey { case embedded = "_embedded" }
    private struct Embedded: Decodable {
        let cast: [TVMazeCastMember]?
        let crew: [TVMazeCrewMember]?
        let seasons: [TVMazeSeason]?
        let akas: [TVMazeAKA]?
        let nextepisode: TVMazeEpisode?
        let previousepisode: TVMazeEpisode?
    }

    init(from decoder: Decoder) throws {
        show = try TVMazeShow(from: decoder)
        let c = try decoder.container(keyedBy: Keys.self)
        let e = try c.decodeIfPresent(Embedded.self, forKey: .embedded)
        cast = e?.cast ?? []
        crew = e?.crew ?? []
        seasons = e?.seasons ?? []
        akas = e?.akas ?? []
        nextEpisode = e?.nextepisode
        previousEpisode = e?.previousepisode
    }

    func crew(ofType type: String) -> [TVMazeCrewMember] {
        crew.filter { $0.type.caseInsensitiveCompare(type) == .orderedSame }
    }

    var creators: [TVMazeCrewMember] { crew(ofType: "Creator") }
    var executiveProducers: [TVMazeCrewMember] { crew(ofType: "Executive Producer") }
}

// MARK: - Query

/// How a title is identified. `showKey` is the same key the rest of the app uses (e.g. `MediaDetail.itemID`).
struct TVMazeQuery: Hashable, Sendable {
    var showKey: String
    var title: String
    var year: Int?
    var imdbID: String?
    var tvdbID: Int?

    init(showKey: String, title: String, year: Int? = nil, imdbID: String? = nil, tvdbID: Int? = nil) {
        self.showKey = showKey
        self.title = title
        self.year = year
        self.imdbID = imdbID
        self.tvdbID = tvdbID
    }

    var cacheKey: String { "\(showKey)|\(imdbID ?? "")|\(tvdbID.map(String.init) ?? "")" }
}

// MARK: - Client

actor TVMazeClient {
    static let shared = TVMazeClient()

    private static let base = "https://api.tvmaze.com"
    /// TVMaze allows 20 calls per 10 seconds per IP; stay just under it.
    private static let maxCalls = 18
    private static let window: TimeInterval = 10

    private enum TTL {
        static let search: TimeInterval = 24 * 3600
        static let bundle: TimeInterval = 12 * 3600
        static let episodes: TimeInterval = 6 * 3600
        static let schedule: TimeInterval = 3600
        static let slow: TimeInterval = 7 * 24 * 3600
    }

    private let session: URLSession
    private var calls: [Date] = []
    private var inflight: [String: Task<Data, Error>] = [:]

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 20
        session = URLSession(configuration: cfg)
    }

    // MARK: Shows

    func lookupShow(imdb: String) async throws -> TVMazeShow {
        try await get(TVMazeShow.self, "/lookup/shows", [.init(name: "imdb", value: imdb)], ttl: TTL.slow)
    }

    func lookupShow(tvdb: Int) async throws -> TVMazeShow {
        try await get(TVMazeShow.self, "/lookup/shows", [.init(name: "thetvdb", value: String(tvdb))], ttl: TTL.slow)
    }

    func searchShows(_ query: String) async throws -> [TVMazeSearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return try await get([TVMazeSearchHit].self, "/search/shows", [.init(name: "q", value: q)], ttl: TTL.search)
    }

    func show(id: Int) async throws -> TVMazeShow {
        try await get(TVMazeShow.self, "/shows/\(id)", ttl: TTL.bundle)
    }

    /// Show + cast + crew + seasons + AKAs + next / previous episode in one call.
    func bundle(id: Int, refresh: Bool = false) async throws -> TVMazeShowBundle {
        let embeds = ["cast", "crew", "seasons", "akas", "nextepisode", "previousepisode"]
        return try await get(TVMazeShowBundle.self, "/shows/\(id)",
                             embeds.map { .init(name: "embed[]", value: $0) }, ttl: TTL.bundle, refresh: refresh)
    }

    /// Every episode, specials included (`number == nil`).
    func episodes(id: Int, specials: Bool = true, refresh: Bool = false) async throws -> [TVMazeEpisode] {
        try await get([TVMazeEpisode].self, "/shows/\(id)/episodes",
                      specials ? [.init(name: "specials", value: "1")] : [], ttl: TTL.episodes, refresh: refresh)
    }

    func episode(showID: Int, season: Int, number: Int) async throws -> TVMazeEpisode {
        try await get(TVMazeEpisode.self, "/shows/\(showID)/episodebynumber",
                      [.init(name: "season", value: String(season)), .init(name: "number", value: String(number))],
                      ttl: TTL.episodes)
    }

    func episodes(showID: Int, airdate: String) async throws -> [TVMazeEpisode] {
        try await get([TVMazeEpisode].self, "/shows/\(showID)/episodesbydate",
                      [.init(name: "date", value: airdate)], ttl: TTL.episodes)
    }

    func seasons(id: Int) async throws -> [TVMazeSeason] {
        try await get([TVMazeSeason].self, "/shows/\(id)/seasons", ttl: TTL.bundle)
    }

    func cast(id: Int) async throws -> [TVMazeCastMember] {
        try await get([TVMazeCastMember].self, "/shows/\(id)/cast", ttl: TTL.bundle)
    }

    func crew(id: Int) async throws -> [TVMazeCrewMember] {
        try await get([TVMazeCrewMember].self, "/shows/\(id)/crew", ttl: TTL.bundle)
    }

    func akas(id: Int) async throws -> [TVMazeAKA] {
        try await get([TVMazeAKA].self, "/shows/\(id)/akas", ttl: TTL.slow)
    }

    /// Posters, banners, backgrounds.
    func images(id: Int) async throws -> [TVMazeShowImage] {
        try await get([TVMazeShowImage].self, "/shows/\(id)/images", ttl: TTL.slow)
    }

    // MARK: People

    func searchPeople(_ query: String) async throws -> [TVMazePersonHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return try await get([TVMazePersonHit].self, "/search/people", [.init(name: "q", value: q)], ttl: TTL.search)
    }

    func person(id: Int) async throws -> TVMazePerson {
        try await get(TVMazePerson.self, "/people/\(id)", ttl: TTL.slow)
    }

    /// Shows an actor appeared in.
    func castCredits(personID: Int) async throws -> [TVMazeCastCredit] {
        try await get([TVMazeCastCredit].self, "/people/\(personID)/castcredits",
                      [.init(name: "embed", value: "show")], ttl: TTL.slow)
    }

    // MARK: Schedule

    /// Episodes airing on `date` in `country` (ISO code, e.g. "US", "GB").
    func schedule(country: String = "US", date: Date = Date()) async throws -> [TVMazeScheduleEntry] {
        try await get([TVMazeScheduleEntry].self, "/schedule",
                      [.init(name: "country", value: country), .init(name: "date", value: TVMazeDates.dayString(date))],
                      ttl: TTL.schedule)
    }

    // MARK: Resolve

    /// TVMaze show for an IMDb id, a TheTVDB id, or a title (+ year), in that order.
    func resolve(imdbID: String?, tvdbID: Int?, title: String, year: Int?) async throws -> TVMazeShow {
        if let imdbID, !imdbID.isEmpty {
            do { return try await lookupShow(imdb: imdbID) } catch TVMazeError.notFound {}
        }
        if let tvdbID {
            do { return try await lookupShow(tvdb: tvdbID) } catch TVMazeError.notFound {}
        }
        let hits = try await searchShows(title)
        if let best = Self.bestMatch(hits, title: title, year: year) { return best.show }
        throw TVMazeError.notFound
    }

    private static func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    static func bestMatch(_ hits: [TVMazeSearchHit], title: String, year: Int?) -> TVMazeSearchHit? {
        guard !hits.isEmpty else { return nil }
        let t = norm(title)
        var pool = hits.filter { norm($0.show.name) == t }
        if pool.isEmpty, !t.isEmpty {
            pool = hits.filter {
                let n = norm($0.show.name)
                return !n.isEmpty && (n.contains(t) || t.contains(n))
            }
        }
        if pool.isEmpty { pool = Array(hits.prefix(1)) }
        if let year, let match = pool.first(where: { hit in
            guard let p = hit.show.premiereYear else { return false }
            return abs(p - year) <= 1
        }) { return match }
        return pool.first
    }

    // MARK: Cache control

    func clearCache() {
        try? FileManager.default.removeItem(at: cacheDir)
    }

    // MARK: Transport

    private func get<T: Decodable>(_ type: T.Type, _ path: String, _ query: [URLQueryItem] = [],
                                   ttl: TimeInterval, refresh: Bool = false) async throws -> T {
        let data = try await load(path, query, ttl: ttl, refresh: refresh)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw TVMazeError.decoding }
    }

    private func load(_ path: String, _ query: [URLQueryItem], ttl: TimeInterval, refresh: Bool = false) async throws -> Data {
        guard var comps = URLComponents(string: Self.base + path) else { throw TVMazeError.badURL }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw TVMazeError.badURL }
        let key = url.absoluteString

        if !refresh, let fresh = readDisk(key, ttl: ttl) { return fresh }
        if let running = inflight[key] { return try await running.value }

        let task = Task { try await self.download(url) }
        inflight[key] = task
        defer { inflight[key] = nil }
        do {
            let data = try await task.value
            writeDisk(key, data)
            return data
        } catch TVMazeError.notFound {
            throw TVMazeError.notFound
        } catch {
            if let stale = readDisk(key, ttl: .infinity) { return stale }   // offline / TVMaze down: last good copy
            throw error
        }
    }

    /// Waits until a call slot is free (sliding 10 s window).
    private func acquireSlot() async throws {
        while true {
            let now = Date()
            calls.removeAll { now.timeIntervalSince($0) >= Self.window }
            if calls.count < Self.maxCalls {
                calls.append(now)
                return
            }
            let wait = Self.window - now.timeIntervalSince(calls[0]) + 0.05
            try await Task.sleep(for: .seconds(max(wait, 0.05)))
        }
    }

    private func download(_ url: URL) async throws -> Data {
        var attempt = 0
        while true {
            try await acquireSlot()
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            do {
                let (data, resp) = try await session.data(for: req)   // lookup redirects (301) are followed
                guard let http = resp as? HTTPURLResponse else { return data }
                switch http.statusCode {
                case 200..<300:
                    return data
                case 404:
                    throw TVMazeError.notFound
                case 429:
                    attempt += 1
                    guard attempt <= 3 else { throw TVMazeError.rateLimited }
                    let retry = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 2
                    try await Task.sleep(for: .seconds(min(max(retry, 1), 10)))
                case 500..<600 where attempt < 1:
                    attempt += 1
                    try await Task.sleep(for: .milliseconds(600))
                default:
                    throw TVMazeError.http(http.statusCode)
                }
            } catch let e as URLError where attempt < 2 && [.timedOut, .networkConnectionLost].contains(e.code) {
                attempt += 1
                try await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    // MARK: Disk cache

    private var cacheDir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tvmaze", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func file(_ key: String) -> URL {
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return cacheDir.appendingPathComponent(hash + ".json")
    }

    private func readDisk(_ key: String, ttl: TimeInterval) -> Data? {
        let f = file(key)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: f.path),
              let date = attrs[.modificationDate] as? Date,
              Date().timeIntervalSince(date) <= ttl else { return nil }
        return try? Data(contentsOf: f)
    }

    private func writeDisk(_ key: String, _ data: Data) {
        try? data.write(to: file(key), options: .atomic)
    }
}

// MARK: - Synced match

/// A TVMaze show the user matched by hand (Customizer → TVMaze → Match…). Keyed by the show's item id.
/// "Use Automatic Match" stays as a "removed" record so it syncs; the newest record wins when merging devices.
struct TVMazeOverrideEntry: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var showID: Int?
    var updated: Date
    var removed: Bool
}

// MARK: - Store

@MainActor
final class TVMazeStore: ObservableObject {
    static let shared = TVMazeStore()

    /// Master switch (Discover › API Keys). Off: nothing is fetched and every reader returns empty.
    @Published private(set) var isEnabled: Bool
    /// Bumps on `reload` / `clearCache` / pin changes so views re-run their lookups.
    @Published private(set) var generation = 0
    @Published private(set) var lastError: String?
    /// TVMaze show id -> show + cast + crew + seasons + AKAs.
    @Published private(set) var bundles: [Int: TVMazeShowBundle] = [:]
    /// TVMaze show id -> every episode (specials included), in TVMaze order.
    @Published private(set) var episodesByShow: [Int: [TVMazeEpisode]] = [:]

    private var episodeIndex: [Int: [String: TVMazeEpisode]] = [:]   // "season|number"
    private var showIDs: [String: Int]
    /// Every pin record, including "removed" ones (needed for sync).
    private var pinRecords: [String: TVMazeOverrideEntry]
    /// showKey -> TVMaze id typed by the user (wins over automatic matching). Active pins only.
    private var pins: [String: Int]
    private var missing: Set<String> = []
    private var loading: [String: Task<Void, Never>] = [:]
    private let client: TVMazeClient
    private let idsDefaults = "tvmaze.showIDs"
    private let pinsDefaults = "tvmaze.pins"              // v1: plain dictionary (migrated)
    private let pinsV2Defaults = "tvmaze.pins.v2"
    private let enabledDefaults = "tvmaze.enabled"

    init(client: TVMazeClient = .shared) {
        self.client = client
        let d = UserDefaults.standard
        showIDs = (d.dictionary(forKey: idsDefaults) as? [String: Int]) ?? [:]
        var migrated = false
        if let data = d.data(forKey: "tvmaze.pins.v2"),
           let decoded = try? JSONDecoder().decode([TVMazeOverrideEntry].self, from: data) {
            pinRecords = Self.byID(Self.pruned(decoded))
        } else if let old = d.dictionary(forKey: "tvmaze.pins") as? [String: Int] {
            let now = Date()
            pinRecords = old.reduce(into: [:]) { out, pair in
                out[pair.key] = TVMazeOverrideEntry(id: pair.key, showID: pair.value, updated: now, removed: false)
            }
            migrated = true
        } else {
            pinRecords = [:]
        }
        pins = Self.active(pinRecords)
        isEnabled = (d.object(forKey: enabledDefaults) as? Bool) ?? true
        if migrated { persistPins() }
    }

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        UserDefaults.standard.set(on, forKey: enabledDefaults)
        lastError = nil
        generation += 1
    }

    /// The one way views should build a query, so every screen shares the same cache entry:
    /// the add-on's id (or the IMDb id pinned for thumbnails) is used when it is an IMDb id, else the title.
    func query(showKey: String, title: String, year: Int? = nil) -> TVMazeQuery {
        TVMazeQuery(showKey: showKey, title: title, year: year,
                    imdbID: TMDBStore.shared.imdbOverride(for: showKey) ?? OMDBStore.parseIMDbID(showKey))
    }

    // MARK: Loading (call from .task)

    /// Resolves the TVMaze show and loads its bundle (+ episodes). Many views can call it at once; they share one load.
    func load(_ q: TVMazeQuery, withEpisodes: Bool = true) async {
        guard isEnabled else { return }
        let key = q.cacheKey + (withEpisodes ? "|e" : "")
        if let running = loading[key] { await running.value; return }
        let task = Task { await self.performLoad(q, withEpisodes: withEpisodes) }
        loading[key] = task
        await task.value
        loading[key] = nil
    }

    private func performLoad(_ q: TVMazeQuery, withEpisodes: Bool) async {
        guard let id = await resolveShowID(q) else { return }
        if bundles[id] == nil {
            do {
                bundles[id] = try await client.bundle(id: id)
                lastError = nil
            } catch TVMazeError.notFound {
            } catch {
                lastError = error.localizedDescription
            }
        }
        if withEpisodes, episodesByShow[id] == nil {
            do {
                setEpisodes(try await client.episodes(id: id), for: id)
                lastError = nil
            } catch TVMazeError.notFound {
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    /// The title's IMDb id changed (e.g. Thumbnails → From IMDb ID…): forget "no match" and load with the new id.
    func rematch(_ q: TVMazeQuery) async {
        guard isEnabled else { return }
        missing = []
        generation += 1
        await load(q)
    }

    /// Downloads this title again, ignoring the disk copy.
    func reload(_ q: TVMazeQuery) async {
        guard isEnabled else { return }
        missing.remove(q.cacheKey)
        if let id = rawShowID(q) {
            do {
                bundles[id] = try await client.bundle(id: id, refresh: true)
                setEpisodes(try await client.episodes(id: id, refresh: true), for: id)
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
        } else {
            await load(q)
        }
        generation += 1
    }

    func clearCache() async {
        await client.clearCache()
        bundles = [:]
        episodesByShow = [:]
        episodeIndex = [:]
        missing = []
        lastError = nil
        generation += 1
    }

    // MARK: Matching

    private func rawShowID(_ q: TVMazeQuery) -> Int? { pins[q.showKey] ?? showIDs[q.cacheKey] }

    func isPinned(for q: TVMazeQuery) -> Bool { pins[q.showKey] != nil }

    /// TVMaze id for a title: pin, then IMDb → TheTVDB → title search. Remembered between launches.
    func resolveShowID(_ q: TVMazeQuery) async -> Int? {
        if let id = rawShowID(q) { return id }
        let ck = q.cacheKey
        if missing.contains(ck) { return nil }
        // Nothing to search with yet (a view without a title): don't remember that as "no match".
        if q.title.trimmingCharacters(in: .whitespaces).isEmpty, q.imdbID == nil, q.tvdbID == nil { return nil }
        do {
            let show = try await client.resolve(imdbID: q.imdbID, tvdbID: q.tvdbID, title: q.title, year: q.year)
            showIDs[ck] = show.id
            UserDefaults.standard.set(showIDs, forKey: idsDefaults)
            lastError = nil
            return show.id
        } catch TVMazeError.notFound {
            missing.insert(ck)
            return nil
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    /// Pins a show by hand. Accepts an IMDb id ("tt0944947"), a tvmaze.com link, or a plain TVMaze id.
    /// Returns the matched show, nil when the text isn't usable or TVMaze has no such show.
    @discardableResult
    func pin(_ input: String, for q: TVMazeQuery) async -> TVMazeShow? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        do {
            let show: TVMazeShow
            if let imdb = OMDBStore.parseIMDbID(text) {
                show = try await client.lookupShow(imdb: imdb)
            } else if let id = Self.parseShowID(text) {
                show = try await client.show(id: id)
            } else {
                lastError = "Paste an IMDb ID or a tvmaze.com link."
                return nil
            }
            setPin(show.id, for: q.showKey)
            missing.remove(q.cacheKey)
            lastError = nil
            generation += 1
            await load(q)
            return show
        } catch TVMazeError.notFound {
            lastError = "TVMaze has no show for that."
            return nil
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func clearPin(for q: TVMazeQuery) async {
        guard pins[q.showKey] != nil else { return }
        setPin(nil, for: q.showKey)
        missing.remove(q.cacheKey)
        generation += 1
        await load(q)
    }

    // MARK: Sync (manual matches)

    private func setPin(_ showID: Int?, for showKey: String) {
        pinRecords[showKey] = TVMazeOverrideEntry(id: showKey, showID: showID, updated: Date(), removed: showID == nil)
        pins = Self.active(pinRecords)
        persistPins()
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    /// Copy of every record (resets included), for Drive sync.
    func snapshotPins() -> [TVMazeOverrideEntry] { Array(pinRecords.values) }

    /// Merges matches from another device: per show the most recently changed one wins.
    /// Does not post `streamSyncDirty` (no sync loop). Bumps `generation` so open screens reload.
    func mergePins(_ remote: [TVMazeOverrideEntry]) {
        var changed = false
        for r in remote {
            if let l = pinRecords[r.id], l.updated >= r.updated { continue }
            if pins[r.id] != (r.removed ? nil : r.showID) { missing = [] }
            pinRecords[r.id] = r
            changed = true
        }
        guard changed else { return }
        pinRecords = Self.byID(Self.pruned(Array(pinRecords.values)))
        pins = Self.active(pinRecords)
        persistPins()
        generation += 1
    }

    private func persistPins() {
        if let data = try? JSONEncoder().encode(Array(pinRecords.values)) {
            UserDefaults.standard.set(data, forKey: pinsV2Defaults)
        }
    }

    private static func active(_ records: [String: TVMazeOverrideEntry]) -> [String: Int] {
        records.compactMapValues { $0.removed ? nil : $0.showID }
    }

    private static func byID(_ list: [TVMazeOverrideEntry]) -> [String: TVMazeOverrideEntry] {
        Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updated >= b.updated ? a : b })
    }

    /// Reset records older than 180 days are dropped.
    private static func pruned(_ list: [TVMazeOverrideEntry]) -> [TVMazeOverrideEntry] {
        let cutoff = Date().addingTimeInterval(-180 * 24 * 60 * 60)
        return list.filter { !($0.removed && $0.updated < cutoff) }
    }

    private static func parseShowID(_ text: String) -> Int? {
        if let r = text.range(of: #"tvmaze\.com/shows/(\d+)"#, options: [.regularExpression, .caseInsensitive]) {
            let digits = text[r].filter(\.isNumber)
            return Int(digits)
        }
        return text.allSatisfy(\.isNumber) ? Int(text) : nil
    }

    private func setEpisodes(_ list: [TVMazeEpisode], for id: Int) {
        episodesByShow[id] = list
        var index: [String: TVMazeEpisode] = [:]
        for e in list {
            guard let n = e.number, !e.isSpecial else { continue }
            index["\(e.season)|\(n)"] = e
        }
        episodeIndex[id] = index
    }

    // MARK: Sync readers (for views; empty until `load` finished)

    func showID(for q: TVMazeQuery) -> Int? { isEnabled ? rawShowID(q) : nil }

    func bundle(for q: TVMazeQuery) -> TVMazeShowBundle? { showID(for: q).flatMap { bundles[$0] } }

    func show(for q: TVMazeQuery) -> TVMazeShow? { bundle(for: q)?.show }

    func cast(for q: TVMazeQuery, limit: Int? = nil) -> [TVMazeCastMember] {
        let list = bundle(for: q)?.cast ?? []
        return limit.map { Array(list.prefix($0)) } ?? list
    }

    func crew(for q: TVMazeQuery) -> [TVMazeCrewMember] { bundle(for: q)?.crew ?? [] }

    func seasons(for q: TVMazeQuery) -> [TVMazeSeason] { bundle(for: q)?.seasons ?? [] }

    func episodes(for q: TVMazeQuery) -> [TVMazeEpisode] {
        showID(for: q).flatMap { episodesByShow[$0] } ?? []
    }

    /// Regular numbered episodes only. Season / episode numbers are TVMaze's (they can differ from TMDB's).
    func episode(for q: TVMazeQuery, season: Int, number: Int) -> TVMazeEpisode? {
        showID(for: q).flatMap { episodeIndex[$0]?["\(season)|\(number)"] }
    }

    func specials(for q: TVMazeQuery) -> [TVMazeEpisode] { episodes(for: q).filter(\.isSpecial) }

    /// Exact broadcast instant of an episode.
    func releaseDate(for q: TVMazeQuery, season: Int, number: Int) -> Date? {
        episode(for: q, season: season, number: number)?.airDate
    }

    /// "24 Jun 2013" for an episode.
    func releaseText(for q: TVMazeQuery, season: Int, number: Int) -> String? {
        episode(for: q, season: season, number: number)?.releaseText
    }

    /// First episode that has not aired yet (live: evaluated against "now").
    func nextEpisode(for q: TVMazeQuery) -> TVMazeEpisode? {
        let now = Date()
        return episodes(for: q)
            .filter { ($0.airDate ?? .distantPast) > now }
            .min { ($0.airDate ?? .distantFuture) < ($1.airDate ?? .distantFuture) }
    }

    /// Most recent episode that already aired.
    func latestAiredEpisode(for q: TVMazeQuery) -> TVMazeEpisode? {
        let now = Date()
        return episodes(for: q)
            .filter { ($0.airDate ?? .distantFuture) <= now }
            .max { ($0.airDate ?? .distantPast) < ($1.airDate ?? .distantPast) }
    }

    // MARK: On-demand queries (not stored)

    func searchShows(_ query: String) async -> [TVMazeSearchHit] {
        guard isEnabled else { return [] }
        do { return try await client.searchShows(query) }
        catch TVMazeError.notFound { return [] }
        catch { lastError = error.localizedDescription; return [] }
    }

    func searchPeople(_ query: String) async -> [TVMazePersonHit] {
        guard isEnabled else { return [] }
        do { return try await client.searchPeople(query) }
        catch TVMazeError.notFound { return [] }
        catch { lastError = error.localizedDescription; return [] }
    }

    /// Posters / banners / backgrounds for a title (e.g. extra backdrop choices).
    func images(for q: TVMazeQuery) async -> [TVMazeShowImage] {
        guard isEnabled, let id = await resolveShowID(q) else { return [] }
        do { return try await client.images(id: id) }
        catch TVMazeError.notFound { return [] }
        catch { lastError = error.localizedDescription; return [] }
    }

    /// Other shows an actor appeared in.
    func credits(personID: Int) async -> [TVMazeCastCredit] {
        guard isEnabled else { return [] }
        do { return try await client.castCredits(personID: personID) }
        catch TVMazeError.notFound { return [] }
        catch { lastError = error.localizedDescription; return [] }
    }

    /// What airs on a day in a country.
    func schedule(country: String = "US", date: Date = Date()) async -> [TVMazeScheduleEntry] {
        guard isEnabled else { return [] }
        do { return try await client.schedule(country: country, date: date) }
        catch TVMazeError.notFound { return [] }
        catch { lastError = error.localizedDescription; return [] }
    }
}
