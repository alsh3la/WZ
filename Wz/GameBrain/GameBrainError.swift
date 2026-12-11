//
//  GameBrainNewsEngine.swift
//  Grim
//
//  Engine for the GameBrain API  (https://gamebrain.co/api/docs)
//
//  Endpoints used:
//    • GET /v1/games/{id}/news?offset=0&limit=10   → 1 token   { news: [ {title,url,source,image,published} ] }
//    • GET /v1/games/suggestions?query=...         → 0.1 token { results: [ {id,year,name,genre,image,link,adult_only} ] }
//    • GET /v1/games/{id}                          → 1 token   Game Detail: release_date ("yyyy-MM-dd"),
//                                                              image, screenshots, short_description,
//                                                              platforms, rating.mean, developer …
//    • Auth: `x-api-key` header.  402 = daily quota used · 429 = rate limited · 401/403 = bad key.
//    • Free plan: ONE request at a time → every request goes through `RequestGate` (strict FIFO).
//
//  Release dates (this version)
//    • GameBrain's "release_date" is really the ANNOUNCEMENT date: kept as announceDate.
//    • The real release date comes from IGDB (Twitch client-credentials OAuth, free):
//      releaseDate / datePrecision / igdbID. Checked once for released games, every 3 days otherwise.
//    • IGDB also supplies the poster (coverURL) used by the detail screen.
//
//  What's new in this version
//    • Followed AND wishlisted games carry their details (release date, screenshots, platforms, rating).
//    • Smart release countdown: "Tomorrow", "In 3 weeks", "Expected Mar 2027", "Released 2 days ago"…
//      handles day / month / year-only dates and rolls over at local midnight.
//    • Wishlist (independent of following) with its own persisted list.
//    • Details are fetched lazily and cached: once for released games, every 3 days for unreleased
//      ones (dates move), so steady-state token cost is ~0.
//
//  Storage: UserDefaults keys "gamebrain_*"; the API key lives in the Keychain.
//

import SwiftUI
import Security

// MARK: - Errors

enum GameBrainError: LocalizedError, Equatable {
    case missingKey
    case invalidKey
    case quotaExceeded
    case rateLimited
    case notFound
    case http(Int)
    case badResponse
    case network(String)
    case missingIGDB
    case invalidIGDB

    var errorDescription: String? {
        switch self {
        case .missingKey:      return "Add your GameBrain API key first."
        case .invalidKey:      return "GameBrain rejected the API key."
        case .quotaExceeded:   return "Daily GameBrain quota used up. It resets at midnight UTC."
        case .rateLimited:     return "GameBrain is rate limiting requests. Try again in a moment."
        case .notFound:        return "GameBrain doesn't know that game."
        case .http(let code):  return "GameBrain error (HTTP \(code))."
        case .badResponse:     return "GameBrain sent an unreadable response."
        case .missingIGDB:     return "Add your IGDB (Twitch) credentials first."
        case .invalidIGDB:     return "IGDB rejected the Twitch credentials."
        case .network(let m):  return m
        }
    }

    /// Errors that make every further request in a refresh pointless.
    var isFatal: Bool {
        self == .missingKey || self == .invalidKey || self == .quotaExceeded
    }
}

// MARK: - Models

/// How precisely the API knows a release date.
enum GameBrainDatePrecision: String, Codable, Hashable {
    case day, month, quarter, year
}

enum GameBrainReleaseStatus: Equatable {
    case unknown
    /// Only a year is known (from search suggestions), nothing from Game Detail yet.
    case yearOnly(Int)
    /// Exact day known, in the future.
    case upcoming(days: Int)
    case today
    /// Exact day known, in the past.
    case released(daysAgo: Int)
    /// Only a month / year is known and it hasn't passed yet.
    case expected
    /// Only a month / year is known and it has passed.
    case releasedEarlier
}

struct GameBrainGame: Identifiable, Codable, Equatable, Hashable {
    let id: Int
    var name: String
    var year: Int? = nil
    var genre: String? = nil
    var imageURL: URL? = nil
    var link: URL? = nil
    var adultOnly = false

    // Filled in by the Game Detail endpoint (all optional, so older saved data still decodes).
    var releaseDate: Date? = nil
    var datePrecision: GameBrainDatePrecision? = nil
    var summary: String? = nil
    var developer: String? = nil
    var platforms: [String]? = nil
    var screenshots: [URL]? = nil
    /// 0...1
    var rating: Double? = nil
    var detailsUpdated: Date? = nil

    /// GameBrain's own date: the ANNOUNCEMENT date.
    var announceDate: Date? = nil
    var announcePrecision: GameBrainDatePrecision? = nil
    /// `releaseDate` / `datePrecision` above are the REAL release date, from IGDB.
    var igdbID: Int? = nil
    var igdbUpdated: Date? = nil
    /// IGDB popularity (Discover): follows a game gets before release.
    var hypes: Int? = nil
    var follows: Int? = nil
    /// IGDB cover art (portrait poster) for the detail screen. nil on older saved games.
    var coverURL: URL? = nil
    /// YouTube video id of the trailer (IGDB `videos.video_id`). nil = none known.
    var trailerID: String? = nil
    /// true once IGDB was asked for videos, so games without a trailer aren't re-queried on every open.
    var trailerChecked: Bool? = nil
}

// MARK: Release helpers

extension GameBrainGame {
    func releaseStatus(now: Date = Date()) -> GameBrainReleaseStatus {
        let cal = Calendar.current
        guard let date = releaseDate else {
            // IGDB was asked and has no date: don't guess from the (announcement) year.
            if igdbUpdated != nil { return .unknown }
            guard let year else { return .unknown }
            return .yearOnly(year)
        }
        switch datePrecision ?? .day {
        case .day:
            let days = cal.dateComponents([.day],
                                          from: cal.startOfDay(for: now),
                                          to: cal.startOfDay(for: date)).day ?? 0
            if days > 0 { return .upcoming(days: days) }
            if days == 0 { return .today }
            return .released(daysAgo: -days)
        case .month:
            let a = cal.dateComponents([.year, .month], from: now)
            let b = cal.dateComponents([.year, .month], from: date)
            let na = (a.year ?? 0) * 12 + (a.month ?? 0)
            let nb = (b.year ?? 0) * 12 + (b.month ?? 0)
            return nb < na ? .releasedEarlier : .expected
        case .quarter:
            let a = cal.dateComponents([.year, .month], from: now)
            let b = cal.dateComponents([.year, .month], from: date)
            let qa = (a.year ?? 0) * 4 + ((a.month ?? 1) - 1) / 3
            let qb = (b.year ?? 0) * 4 + ((b.month ?? 1) - 1) / 3
            return qb < qa ? .releasedEarlier : .expected
        case .year:
            return cal.component(.year, from: date) < cal.component(.year, from: now) ? .releasedEarlier : .expected
        }
    }

    /// "Tomorrow", "In 3 weeks", "Expected Mar 2027", "Released 2 days ago" …
    func countdownText(now: Date = Date()) -> String {
        switch releaseStatus(now: now) {
        case .unknown:               return "TBA"
        case .yearOnly(let y):       return String(y)
        case .today:                 return "Out today"
        case .upcoming(let d):       return d == 1 ? "Tomorrow" : "In " + Self.span(d)
        case .released(let d):       return d == 1 ? "Released yesterday" : "Released \(Self.span(d)) ago"
        case .releasedEarlier:       return "Released"
        case .expected:
            guard let date = releaseDate else { return "Coming soon" }
            if datePrecision == .month, Calendar.current.isDate(date, equalTo: now, toGranularity: .month) {
                return "Releasing this month"
            }
            if datePrecision == .quarter, Calendar.current.isDate(date, equalTo: now, toGranularity: .quarter) {
                return "Releasing this quarter"
            }
            return "Expected " + dateText
        }
    }

    /// The real release date as precisely as it is known: "4 Feb 2025", "March 2027", "Q1 2027", "2027".
    var dateText: String {
        guard let date = releaseDate else {
            if igdbUpdated != nil { return "Release date TBA" }
            return year.map { String($0) } ?? "Release date TBA"
        }
        return Self.format(date, datePrecision ?? .day)
    }

    /// GameBrain's announcement date ("Mar 2024"), if known.
    var announcedText: String? {
        guard let date = announceDate else { return nil }
        return Self.format(date, announcePrecision ?? .day)
    }

    private static func format(_ date: Date, _ precision: GameBrainDatePrecision) -> String {
        switch precision {
        case .day:     return date.formatted(.dateTime.day().month(.abbreviated).year())
        case .month:   return date.formatted(.dateTime.month(.wide).year())
        case .quarter:
            let q = (Calendar.current.component(.month, from: date) - 1) / 3 + 1
            return "Q\(q) \(Calendar.current.component(.year, from: date))"
        case .year:    return date.formatted(.dateTime.year())
        }
    }

    /// Trailer on YouTube (opened in the in-app Safari sheet).
    var trailerURL: URL? {
        guard let id = trailerID, !id.isEmpty else { return nil }
        return URL(string: "https://www.youtube.com/watch?v=\(id)")
    }

    /// GameBrain details (art, summary, announcement date) are fetched once.
    var needsBrainDetails: Bool { detailsUpdated == nil }

    /// The IGDB release date is fetched once for released games and re-checked every 3 days otherwise (dates move).
    func needsRelease(now: Date = Date()) -> Bool {
        guard let updated = igdbUpdated else { return true }
        switch releaseStatus(now: now) {
        case .released, .releasedEarlier: return false
        default: return now.timeIntervalSince(updated) > 3 * 24 * 3600
        }
    }

    func needsDetails(now: Date = Date()) -> Bool {
        needsBrainDetails || needsRelease(now: now)
    }

    private static func span(_ days: Int) -> String {
        switch days {
        case ..<2:     return "1 day"
        case 2..<14:   return "\(days) days"
        case 14..<60:  return "\(days / 7) weeks"
        case 60..<730: return "\(days / 30) months"
        default:       return "\(days / 365) years"
        }
    }
}

struct GameBrainNewsItem: Identifiable, Codable, Equatable, Hashable {
    /// "<gameID>|<lowercased article url>"
    let id: String
    let gameID: Int
    var gameName: String
    let title: String
    let url: URL
    /// Publisher domain, e.g. "gamingbolt.com".
    let source: String
    let imageURL: URL?
    /// The API only gives a calendar day (UTC).
    let published: Date?

    /// Favicon base: the publisher's own site.
    var iconURL: URL { URL(string: "https://\(source)") ?? url }

    /// Lets the existing Game News card UI render GameBrain items too.
    var asGameNewsArticle: GameNewsArticle {
        GameNewsArticle(id: "gamebrain|\(id)",
                        sourceID: "gamebrain",
                        sourceTitle: source,
                        iconURL: iconURL,
                        title: title,
                        summary: gameName,
                        link: url,
                        date: published.map { min($0, Date()) },
                        imageURL: imageURL)
    }
}

// MARK: - Keychain (API key)

private enum GameBrainKeychain {
    private static let defaultService = "co.gamebrain.api-key"
    static let igdbIDService = "tv.igdb.client-id"
    static let igdbSecretService = "tv.igdb.client-secret"

    private static func base(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service]
    }

    static func read(_ service: String = defaultService) -> String? {
        var query = base(service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Pass nil / empty to delete.
    static func write(_ key: String?, service: String = defaultService) {
        SecItemDelete(base(service) as CFDictionary)
        guard let key, !key.isEmpty, let data = key.data(using: .utf8) else { return }
        var add = base(service)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Request gate (free plan = one request at a time)

private actor RequestGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
    }

    func leave() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

// MARK: - API client (stateless)

enum GameBrainAPI {
    private static let base = URL(string: "https://api.gamebrain.co/v1")!
    private static let gate = RequestGate()

    struct Quota {
        var request: Double?
        var used: Double?
        var left: Double?
    }

    // Wire models (tolerant: the API may omit or null fields).

    private struct NewsResponse: Decodable { let news: [NewsDTO]? }
    private struct NewsDTO: Decodable {
        let title: String?
        let url: String?
        let source: String?
        let image: String?
        let published: String?
    }

    private struct SuggestResponse: Decodable { let results: [SuggestDTO]? }
    private struct SuggestDTO: Decodable {
        let id: Int
        let name: String
        let year: Int?
        let genre: String?
        let image: String?
        let link: String?
        let adultOnly: Bool?

        enum CodingKeys: String, CodingKey {
            case id, name, year, genre, image, link
            case adultOnly = "adult_only"
        }
    }

    /// Game Detail. Every field is decoded leniently so an unexpected shape
    /// (e.g. a genre that isn't a string) can never make a lookup fail.
    private struct DetailDTO: Decodable {
        let name: String?
        let year: Int?
        let genre: String?
        let image: String?
        let link: String?
        let releaseDate: String?
        let summary: String?
        let developer: String?
        let platforms: [String]?
        let screenshots: [String]?
        let rating: Double?
        let adultOnly: Bool?

        private struct Named: Decodable { let name: String? }
        private struct Rating: Decodable { let mean: Double? }

        enum CodingKeys: String, CodingKey {
            case name, year, genre, image, link, developer, platforms, screenshots, rating
            case releaseDate = "release_date"
            case summary = "short_description"
            case adultOnly = "adult_only"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try? c.decode(String.self, forKey: .name)
            year = try? c.decode(Int.self, forKey: .year)
            genre = try? c.decode(String.self, forKey: .genre)
            image = try? c.decode(String.self, forKey: .image)
            link = try? c.decode(String.self, forKey: .link)
            releaseDate = try? c.decode(String.self, forKey: .releaseDate)
            summary = try? c.decode(String.self, forKey: .summary)
            developer = try? c.decode(String.self, forKey: .developer)
            platforms = (try? c.decode([Named].self, forKey: .platforms))?.compactMap { $0.name }
            screenshots = try? c.decode([String].self, forKey: .screenshots)
            rating = (try? c.decode(Rating.self, forKey: .rating))?.mean
            adultOnly = try? c.decode(Bool.self, forKey: .adultOnly)
        }
    }

    // MARK: Date parsing

    /// "2025-02-04" → day · "2027-03" → month · "2027" → year. Time suffixes are ignored.
    /// The date is stored at local noon so time zones can never push it onto another calendar day.
    static func parseRelease(_ raw: String?) -> (date: Date, precision: GameBrainDatePrecision)? {
        guard let raw else { return nil }
        let head = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(10))
        let parts = head.split(separator: "-").compactMap { Int($0) }
        guard let year = parts.first, (1950...2200).contains(year) else { return nil }

        var comps = DateComponents()
        comps.year = year
        comps.hour = 12
        var precision = GameBrainDatePrecision.year
        if parts.count >= 2, (1...12).contains(parts[1]) {
            comps.month = parts[1]
            precision = .month
            if parts.count >= 3, (1...31).contains(parts[2]) {
                comps.day = parts[2]
                precision = .day
            } else {
                comps.day = 1
            }
        } else {
            comps.month = 1
            comps.day = 1
        }
        guard let date = Calendar.current.date(from: comps) else { return nil }
        return (date, precision)
    }

    // MARK: Endpoints

    /// Game Detail: name, release date, thumbnail, screenshots, platforms… Costs 1 token.
    /// A 404 means the ID doesn't exist. Without a usable name the game is called "Game #<id>".
    static func game(id: Int, key: String) async throws -> (game: GameBrainGame, quota: Quota) {
        let (dto, quota): (DetailDTO, Quota) = try await get("games/\(id)", query: [], key: key)
        let name = dto.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let release = parseRelease(dto.releaseDate)
        let summary = dto.summary?.trimmingCharacters(in: .whitespacesAndNewlines)

        let game = GameBrainGame(
            id: id,
            name: name.isEmpty ? "Game #\(id)" : name,
            year: dto.year ?? release.map { Calendar.current.component(.year, from: $0.date) },
            genre: dto.genre,
            imageURL: dto.image.flatMap { URL(string: $0) },
            link: dto.link.flatMap { URL(string: $0) },
            adultOnly: dto.adultOnly ?? false,
            summary: (summary?.isEmpty ?? true) ? nil : summary,
            developer: dto.developer,
            platforms: dto.platforms,
            screenshots: dto.screenshots?.compactMap { URL(string: $0) },
            rating: dto.rating,
            detailsUpdated: Date(),
            announceDate: release?.date,
            announcePrecision: release?.precision)
        return (game, quota)
    }

    /// News and articles that mention `game`. `limit` is clamped to 1...10 (API maximum). Costs 1 token.
    static func news(for game: GameBrainGame, offset: Int = 0, limit: Int = 10,
                     key: String) async throws -> (items: [GameBrainNewsItem], quota: Quota) {
        let (resp, quota): (NewsResponse, Quota) = try await get(
            "games/\(game.id)/news",
            query: [URLQueryItem(name: "offset", value: String(max(offset, 0))),
                    URLQueryItem(name: "limit", value: String(min(max(limit, 1), 10)))],
            key: key)

        let dayFormatter = ISO8601DateFormatter()
        dayFormatter.formatOptions = [.withFullDate]

        let items: [GameBrainNewsItem] = (resp.news ?? []).compactMap { dto in
            guard let title = dto.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  let urlString = dto.url, let url = URL(string: urlString) else { return nil }
            var source = (dto.source ?? url.host ?? "").trimmingCharacters(in: .whitespaces)
            if source.hasPrefix("www.") { source.removeFirst(4) }
            return GameBrainNewsItem(
                id: "\(game.id)|\(url.absoluteString.lowercased())",
                gameID: game.id,
                gameName: game.name,
                title: title,
                url: url,
                source: source.isEmpty ? "gamebrain.co" : source,
                imageURL: dto.image.flatMap { $0.isEmpty ? nil : URL(string: $0) },
                published: dto.published.flatMap { dayFormatter.date(from: $0) })
        }
        return (items, quota)
    }

    /// Type-ahead game search ("elden" → Elden Ring…). `limit` is clamped to 1...10. Costs 0.1 token.
    static func suggestions(_ query: String, limit: Int = 8,
                            key: String) async throws -> (games: [GameBrainGame], quota: Quota) {
        let (resp, quota): (SuggestResponse, Quota) = try await get(
            "games/suggestions",
            query: [URLQueryItem(name: "query", value: query),
                    URLQueryItem(name: "limit", value: String(min(max(limit, 1), 10)))],
            key: key)

        let games = (resp.results ?? []).map { dto in
            GameBrainGame(id: dto.id,
                          name: dto.name,
                          year: dto.year,
                          genre: dto.genre,
                          imageURL: dto.image.flatMap { URL(string: $0) },
                          link: dto.link.flatMap { URL(string: $0) },
                          adultOnly: dto.adultOnly ?? false)
        }
        return (games, quota)
    }

    // MARK: Transport

    /// Serialises every request (free plan: one at a time), then performs it.
    private static func get<T: Decodable>(_ path: String, query: [URLQueryItem],
                                          key: String) async throws -> (T, Quota) {
        guard !key.isEmpty else { throw GameBrainError.missingKey }
        await gate.enter()
        do {
            let result: (T, Quota) = try await send(path, query: query, key: key)
            await gate.leave()
            return result
        } catch {
            await gate.leave()
            throw error
        }
    }

    private static func send<T: Decodable>(_ path: String, query: [URLQueryItem],
                                           key: String) async throws -> (T, Quota) {
        guard var comps = URLComponents(url: base.appendingPathComponent(path),
                                        resolvingAgainstBaseURL: false) else { throw GameBrainError.badResponse }
        comps.queryItems = query.isEmpty ? nil : query
        guard let url = comps.url else { throw GameBrainError.badResponse }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        // One automatic retry on HTTP 429.
        for attempt in 0..<2 {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: request)
            } catch let e as URLError where e.code != .cancelled {
                throw GameBrainError.network(e.localizedDescription)
            }
            guard let http = response as? HTTPURLResponse else { throw GameBrainError.badResponse }

            if http.statusCode == 429, attempt == 0 {
                let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 1.5
                try await Task.sleep(for: .seconds(min(max(wait, 0.5), 5)))
                continue
            }

            switch http.statusCode {
            case 200..<300:
                do {
                    return (try JSONDecoder().decode(T.self, from: data), quota(from: http))
                } catch {
                    throw GameBrainError.badResponse
                }
            case 401, 403: throw GameBrainError.invalidKey
            case 402:      throw GameBrainError.quotaExceeded
            case 404:      throw GameBrainError.notFound
            case 429:      throw GameBrainError.rateLimited
            default:       throw GameBrainError.http(http.statusCode)
            }
        }
        throw GameBrainError.rateLimited
    }

    private static func quota(from http: HTTPURLResponse) -> Quota {
        func value(_ name: String) -> Double? {
            http.value(forHTTPHeaderField: name).flatMap { Double($0) }
        }
        return Quota(request: value("X-API-Quota-Request"),
                     used: value("X-API-Quota-Used"),
                     left: value("X-API-Quota-Left"))
    }
}

// MARK: - IGDB (real release dates)
//  https://api-docs.igdb.com  ·  auth: Twitch client credentials (https://dev.twitch.tv/console)
//  POST https://api.igdb.com/v4/games  (APIcalypse body)  ·  4 requests/s

private actor IGDBAuth {
    static let shared = IGDBAuth()
    private var token: String?
    private var expires = Date.distantPast
    private var clientID = ""

    private struct TokenResponse: Decodable {
        let access_token: String
        let expires_in: Double?
    }

    func token(clientID: String, secret: String, forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let token, Date() < expires, self.clientID == clientID { return token }

        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
        guard let url = URL(string: "https://id.twitch.tv/oauth2/token") else { throw GameBrainError.badResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = "client_id=\(enc(clientID))&client_secret=\(enc(secret))&grant_type=client_credentials"
            .data(using: .utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let e as URLError where e.code != .cancelled {
            throw GameBrainError.network(e.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw GameBrainError.badResponse }
        switch http.statusCode {
        case 200..<300: break
        case 400, 401, 403: throw GameBrainError.invalidIGDB
        default: throw GameBrainError.http(http.statusCode)
        }
        guard let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
            throw GameBrainError.badResponse
        }
        token = decoded.access_token
        expires = Date().addingTimeInterval(max((decoded.expires_in ?? 3600) - 300, 60))
        self.clientID = clientID
        return decoded.access_token
    }
}

enum IGDBAPI {
    struct Release {
        let igdbID: Int
        /// nil when IGDB knows the game but has no date yet (TBD).
        let date: Date?
        let precision: GameBrainDatePrecision?
        // Game data (so GameBrain tokens aren't needed for it).
        let summary: String?
        let developer: String?
        let genre: String?
        let platforms: [String]?
        let screenshots: [URL]
        /// Portrait poster.
        let cover: URL?
        /// 0...1
        let rating: Double?
        /// YouTube video id of the best trailer, if any.
        let trailerID: String?
    }

    private struct VideoDTO: Decodable {
        let video_id: String?
        let name: String?
    }

    private struct ReleaseDTO: Decodable {
        let date: Double?
        let human: String?
        let y: Int?
        let m: Int?
    }

    private struct ImageDTO: Decodable { let image_id: String? }
    private struct NamedDTO: Decodable { let name: String? }
    private struct CompanyDTO: Decodable {
        let developer: Bool?
        let company: NamedDTO?
    }

    private struct GameDTO: Decodable {
        let id: Int
        let name: String?
        let summary: String?
        let rating: Double?
        let hypes: Int?
        let follows: Int?
        let cover: ImageDTO?
        let firstReleaseDate: Double?
        let releaseDates: [ReleaseDTO]?
        let screenshots: [ImageDTO]?
        let platforms: [NamedDTO]?
        let genres: [NamedDTO]?
        let companies: [CompanyDTO]?
        let videos: [VideoDTO]?

        enum CodingKeys: String, CodingKey {
            case id, name, summary, screenshots, platforms, genres, hypes, follows, cover, videos
            case rating = "total_rating"
            case firstReleaseDate = "first_release_date"
            case releaseDates = "release_dates"
            case companies = "involved_companies"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(Int.self, forKey: .id)
            name = try? c.decode(String.self, forKey: .name)
            summary = try? c.decode(String.self, forKey: .summary)
            rating = try? c.decode(Double.self, forKey: .rating)
            hypes = try? c.decode(Int.self, forKey: .hypes)
            follows = try? c.decode(Int.self, forKey: .follows)
            cover = try? c.decode(ImageDTO.self, forKey: .cover)
            firstReleaseDate = try? c.decode(Double.self, forKey: .firstReleaseDate)
            releaseDates = try? c.decode([ReleaseDTO].self, forKey: .releaseDates)
            screenshots = try? c.decode([ImageDTO].self, forKey: .screenshots)
            platforms = try? c.decode([NamedDTO].self, forKey: .platforms)
            genres = try? c.decode([NamedDTO].self, forKey: .genres)
            companies = try? c.decode([CompanyDTO].self, forKey: .companies)
            videos = try? c.decode([VideoDTO].self, forKey: .videos)
        }
    }

    private struct Entry {
        let key: Int          // end of the period as yyyymmdd: earliest "latest possible" date wins
        let rank: Int         // 0 day · 1 month · 2 quarter · 3 year (finer wins a tie)
        let date: Date
        let precision: GameBrainDatePrecision
    }

    // MARK: Public

    /// Finds the game on IGDB by name and returns its earliest real release date.
    /// nil = no matching game. Throws missingIGDB / invalidIGDB / network errors.
    static func release(for game: GameBrainGame, clientID: String, secret: String) async throws -> Release? {
        guard !clientID.isEmpty, !secret.isEmpty else { throw GameBrainError.missingIGDB }
        guard !game.name.hasPrefix("Game #") else { return nil }

        let body: String
        if let known = game.igdbID {
            // Already matched once: look it up by ID, no name guessing.
            body = "fields \(baseFields); where id = \(known);"
        } else {
            let safe = game.name
                .replacingOccurrences(of: "\\", with: " ")
                .replacingOccurrences(of: "\"", with: " ")
            body = "search \"\(safe)\"; fields \(baseFields); limit 10;"
        }
        let results = try await post(body, clientID: clientID, secret: secret)
        let match = game.igdbID != nil ? results.first : bestMatch(results, for: game)
        guard let match else { return nil }
        return makeRelease(match)
    }

    private static let baseFields = "name,summary,total_rating,first_release_date,release_dates.date,release_dates.human,release_dates.y,release_dates.m,screenshots.image_id,cover.image_id,platforms.name,genres.name,involved_companies.developer,involved_companies.company.name,videos.video_id,videos.name"

    private static func makeRelease(_ match: GameDTO) -> Release {
        let picked = pick(match)
        let summary = match.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shots = (match.screenshots ?? []).compactMap { $0.image_id }.prefix(8).compactMap {
            URL(string: "https://images.igdb.com/igdb/image/upload/t_screenshot_big/\($0).jpg")
        }
        let cover = match.cover?.image_id.flatMap {
            URL(string: "https://images.igdb.com/igdb/image/upload/t_cover_big_2x/\($0).jpg")
        }
        let platforms = (match.platforms ?? []).compactMap { $0.name }
        return Release(igdbID: match.id,
                       date: picked?.date,
                       precision: picked?.precision,
                       summary: (summary?.isEmpty ?? true) ? nil : summary,
                       developer: (match.companies ?? []).first { $0.developer == true }?.company?.name,
                       genre: match.genres?.first?.name,
                       platforms: platforms.isEmpty ? nil : platforms,
                       screenshots: Array(shots),
                       cover: cover,
                       rating: match.rating.map { min(max($0 / 100, 0), 1) },
                       trailerID: pickTrailer(match.videos))
    }

    /// Prefers an "Official Trailer", then launch / release-date trailers, any "trailer", then teasers / announcements.
    /// Gameplay and other videos are ignored, so the button never opens the wrong thing.
    private static func pickTrailer(_ videos: [VideoDTO]?) -> String? {
        func score(_ v: VideoDTO) -> Int {
            let n = (v.name ?? "").lowercased()
            if n.contains("official trailer") { return 0 }
            if n.contains("launch trailer") || n.contains("release date trailer") { return 1 }
            if n.contains("trailer") { return 2 }
            if n.contains("teaser") || n.contains("announce") { return 3 }
            return 4
        }
        let list = (videos ?? []).filter { !($0.video_id ?? "").isEmpty }
        let best = list.enumerated().min { (score($0.element), $0.offset) < (score($1.element), $1.offset) }
        guard let best, score(best.element) < 4 else { return nil }
        return best.element.video_id
    }

    /// Upcoming releases (next ~18 months) ranked by IGDB hype. These games have no GameBrain ID,
    /// so they get a negative id (-igdbID); following one resolves its GameBrain ID later.
    static func upcoming(clientID: String, secret: String, limit: Int = 150) async throws -> [GameBrainGame] {
        guard !clientID.isEmpty, !secret.isEmpty else { throw GameBrainError.missingIGDB }
        let start = Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        let end = start + 540 * 86_400
        func body(_ extra: String) -> String {
            "fields \(baseFields),hypes\(extra); where first_release_date >= \(start) & first_release_date < \(end) & hypes > 1; sort hypes desc; limit \(limit);"
        }
        let results: [GameDTO]
        do {
            results = try await post(body(",follows"), clientID: clientID, secret: secret)
        } catch GameBrainError.http(400) {
            // `follows` isn't available on every IGDB version: retry with hypes only.
            results = try await post(body(""), clientID: clientID, secret: secret)
        }

        var seen = Set<Int>()
        return results.compactMap { m -> GameBrainGame? in
            guard let name = m.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  seen.insert(m.id).inserted else { return nil }
            let r = makeRelease(m)
            return GameBrainGame(id: -m.id,
                                 name: name,
                                 year: r.date.map { Calendar.current.component(.year, from: $0) },
                                 genre: r.genre,
                                 imageURL: r.screenshots.first ?? r.cover,
                                 releaseDate: r.date,
                                 datePrecision: r.precision,
                                 summary: r.summary,
                                 developer: r.developer,
                                 platforms: r.platforms,
                                 screenshots: r.screenshots,
                                 rating: r.rating,
                                 detailsUpdated: Date(),
                                 igdbID: m.id,
                                 igdbUpdated: Date(),
                                 hypes: m.hypes,
                                 follows: m.follows,
                                 coverURL: r.cover,
                                 trailerID: r.trailerID,
                                 trailerChecked: true)
        }
    }

    // MARK: Matching

    static func normalize(_ s: String) -> String {
        String(s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber })
    }

    private static func bestMatch(_ results: [GameDTO], for game: GameBrainGame) -> GameDTO? {
        let target = normalize(game.name)
        guard !target.isEmpty else { return nil }
        var pool = results.filter { normalize($0.name ?? "") == target }
        if pool.isEmpty {
            // Loose fallback: first result whose name starts the same way.
            if let loose = results.first(where: {
                let n = normalize($0.name ?? "")
                return !n.isEmpty && (n.hasPrefix(target) || target.hasPrefix(n))
            }) { pool = [loose] }
        }
        guard let year = game.year, pool.count > 1 else { return pool.first }
        func releaseYear(_ g: GameDTO) -> Int? {
            pick(g).map { Calendar.current.component(.year, from: $0.date) }
        }
        // Remakes share a name: take the one closest to the year GameBrain reports.
        return pool.min { abs((releaseYear($0) ?? 9999) - year) < abs((releaseYear($1) ?? 9999) - year) }
    }

    // MARK: Date picking

    private static func pick(_ g: GameDTO) -> (date: Date, precision: GameBrainDatePrecision)? {
        var entries = (g.releaseDates ?? []).compactMap(entry)
        if entries.isEmpty, let ts = g.firstReleaseDate, let p = utcParts(ts), let e = makeDay(p.0, p.1, p.2) {
            entries = [e]
        }
        guard let best = entries.min(by: { ($0.key, $0.rank) < ($1.key, $1.rank) }) else { return nil }
        return (best.date, best.precision)
    }

    /// Reads IGDB's `human` string: "Nov 12, 2027" · "Nov 2027" · "Q1 2027" · "2027" · "TBD".
    private static func entry(_ rd: ReleaseDTO) -> Entry? {
        let human = (rd.human ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if human.uppercased().contains("TBD") { return nil }
        let t = human.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)

        switch t.count {
        case 0:
            guard let ts = rd.date, let p = utcParts(ts) else { return nil }
            return makeDay(p.0, p.1, p.2)
        case 1:
            guard let y = Int(t[0]) else { return nil }
            return makeYear(y)
        case 2:
            if t[0].uppercased().hasPrefix("Q"), let q = Int(t[0].dropFirst()), (1...4).contains(q), let y = Int(t[1]) {
                return makeQuarter(y, q)
            }
            if let y = Int(t[1]), let m = rd.m ?? monthNumber(t[0]), (1...12).contains(m) {
                return makeMonth(y, m)
            }
            return nil
        default:
            guard let d = Int(t[1]), let y = Int(t[2]), let m = rd.m ?? monthNumber(t[0]) else { return nil }
            return makeDay(y, m, d)
        }
    }

    private static func monthNumber(_ s: String) -> Int? {
        let names = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        return names.firstIndex(of: String(s.lowercased().prefix(3))).map { $0 + 1 }
    }

    private static func utcParts(_ ts: Double) -> (Int, Int, Int)? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let c = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: ts))
        guard let y = c.year, let m = c.month, let d = c.day else { return nil }
        return (y, m, d)
    }

    /// Local noon, so time zones can never push the date onto another calendar day.
    private static func localNoon(_ y: Int, _ m: Int, _ d: Int) -> Date? {
        var comps = DateComponents()
        comps.year = y; comps.month = m; comps.day = d; comps.hour = 12
        return Calendar.current.date(from: comps)
    }

    private static func makeDay(_ y: Int, _ m: Int, _ d: Int) -> Entry? {
        guard (1950...2200).contains(y), (1...12).contains(m), (1...31).contains(d),
              let date = localNoon(y, m, d) else { return nil }
        return Entry(key: y * 10000 + m * 100 + d, rank: 0, date: date, precision: .day)
    }

    private static func makeMonth(_ y: Int, _ m: Int) -> Entry? {
        guard (1950...2200).contains(y), let date = localNoon(y, m, 1) else { return nil }
        return Entry(key: y * 10000 + m * 100 + 31, rank: 1, date: date, precision: .month)
    }

    private static func makeQuarter(_ y: Int, _ q: Int) -> Entry? {
        guard (1950...2200).contains(y), let date = localNoon(y, (q - 1) * 3 + 1, 1) else { return nil }
        return Entry(key: y * 10000 + q * 3 * 100 + 31, rank: 2, date: date, precision: .quarter)
    }

    private static func makeYear(_ y: Int) -> Entry? {
        guard (1950...2200).contains(y), let date = localNoon(y, 1, 1) else { return nil }
        return Entry(key: y * 10000 + 1231, rank: 3, date: date, precision: .year)
    }

    // MARK: Transport

    private static func post(_ body: String, clientID: String, secret: String) async throws -> [GameDTO] {
        guard let url = URL(string: "https://api.igdb.com/v4/games") else { throw GameBrainError.badResponse }
        var refreshToken = false
        var triedRefresh = false
        var retried429 = false

        while true {
            let token = try await IGDBAuth.shared.token(clientID: clientID, secret: secret, forceRefresh: refreshToken)
            refreshToken = false

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 20
            request.setValue(clientID, forHTTPHeaderField: "Client-ID")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
            request.httpBody = body.data(using: .utf8)

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: request)
            } catch let e as URLError where e.code != .cancelled {
                throw GameBrainError.network(e.localizedDescription)
            }
            guard let http = response as? HTTPURLResponse else { throw GameBrainError.badResponse }

            switch http.statusCode {
            case 200..<300:
                do { return try JSONDecoder().decode([GameDTO].self, from: data) }
                catch { throw GameBrainError.badResponse }
            case 401:
                if !triedRefresh { triedRefresh = true; refreshToken = true; continue }
                throw GameBrainError.invalidIGDB
            case 403:
                throw GameBrainError.invalidIGDB
            case 429:
                if !retried429 {
                    retried429 = true
                    try await Task.sleep(for: .seconds(1))
                    continue
                }
                throw GameBrainError.rateLimited
            default:
                throw GameBrainError.http(http.statusCode)
            }
        }
    }
}

// MARK: - Store

@MainActor
final class GameBrainNewsStore: ObservableObject {
    static let shared = GameBrainNewsStore()

    @Published private(set) var trackedGames: [GameBrainGame] = []
    /// Games saved for later (independent of following): release date + countdown, no news polling.
    @Published private(set) var wishlist: [GameBrainGame] = []
    /// Cached articles for tracked games (one entry per game+article), newest first.
    @Published private(set) var items: [GameBrainNewsItem] = []
    @Published private(set) var suggestions: [GameBrainGame] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var isLoadingDetails = false
    @Published private(set) var isSearching = false
    /// Upcoming releases from IGDB (negative ids), most hyped first.
    @Published private(set) var discover: [GameBrainGame] = []
    @Published private(set) var isLoadingDiscover = false
    /// Set after following a Discover game: the News tab jumps to this game, then clears it.
    @Published var pendingNewsGameID: Int?
    @Published private(set) var discoverUpdated: Date?
    @Published private(set) var lastRefresh: Date?
    /// Names of games that failed in the last full refresh.
    @Published private(set) var failedNames: [String] = []
    @Published private(set) var lastError: GameBrainError?
    /// Tokens left today, from the `X-API-Quota-Left` header (nil until a request has been made).
    @Published private(set) var quotaLeft: Double?
    @Published private(set) var hasKey: Bool
    /// IGDB (Twitch) client id + secret are both saved.
    @Published private(set) var hasIGDB: Bool

    private let trackedKey = "gamebrain_tracked_v1"
    private let wishlistKey = "gamebrain_wishlist_v1"
    private let cacheKey = "gamebrain_cache_v1"
    private let lastKey = "gamebrain_last_refresh"
    private let checkedKey = "gamebrain_news_checked_v1"
    // v3: drops cached Discover games saved before posters (coverURL) and trailers (trailerID) existed.
    private let discoverKey = "gamebrain_discover_v3"
    private let discoverTimeKey = "gamebrain_discover_time"
    /// When each followed game's news was last requested. A game is only re-requested after `newsInterval`
    /// (even if it has no articles), so opening the screen never burns tokens by itself.
    private var newsChecked: [Int: Date] = [:]
    private let newsInterval: TimeInterval = 6 * 60 * 60
    private let perGameCap = 50
    private let totalCap = 400
    /// Small pause between calls: stays far below the free plan's 60 requests/minute.
    private let gap: Duration = .milliseconds(350)

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: trackedKey),
           let decoded = try? JSONDecoder().decode([GameBrainGame].self, from: data) {
            trackedGames = decoded.map(Self.migrated)
        }
        if let data = d.data(forKey: wishlistKey),
           let decoded = try? JSONDecoder().decode([GameBrainGame].self, from: data) {
            wishlist = decoded.map(Self.migrated)
        }
        if let data = d.data(forKey: cacheKey),
           let decoded = try? JSONDecoder().decode([GameBrainNewsItem].self, from: data) {
            items = decoded
        }
        lastRefresh = d.object(forKey: lastKey) as? Date
        if let data = d.data(forKey: checkedKey),
           let decoded = try? JSONDecoder().decode([Int: Date].self, from: data) {
            newsChecked = decoded
        }
        if let data = d.data(forKey: discoverKey),
           let decoded = try? JSONDecoder().decode([GameBrainGame].self, from: data) {
            discover = decoded
        }
        discoverUpdated = d.object(forKey: discoverTimeKey) as? Date
        hasKey = GameBrainKeychain.read() != nil
        hasIGDB = !(GameBrainKeychain.read(GameBrainKeychain.igdbIDService) ?? "").isEmpty
            && !(GameBrainKeychain.read(GameBrainKeychain.igdbSecretService) ?? "").isEmpty
    }

    /// Older saved games stored GameBrain's date as `releaseDate`. It is the announcement date.
    private static func migrated(_ g: GameBrainGame) -> GameBrainGame {
        guard g.igdbUpdated == nil, g.announceDate == nil, let old = g.releaseDate else { return g }
        var c = g
        c.announceDate = old
        c.announcePrecision = g.datePrecision
        c.releaseDate = nil
        c.datePrecision = nil
        return c
    }

    // MARK: API key

    func setAPIKey(_ key: String?) {
        let cleaned = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        GameBrainKeychain.write(cleaned)
        hasKey = !(cleaned ?? "").isEmpty
        lastError = nil
    }

    private var apiKey: String { GameBrainKeychain.read() ?? "" }

    // MARK: IGDB credentials

    private var igdbCredentials: (id: String, secret: String) {
        (GameBrainKeychain.read(GameBrainKeychain.igdbIDService) ?? "",
         GameBrainKeychain.read(GameBrainKeychain.igdbSecretService) ?? "")
    }

    /// Pass nil for both to remove. Saving fetches real release dates right away.
    func setIGDBCredentials(clientID: String?, secret: String?) {
        let id = clientID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sec = secret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        GameBrainKeychain.write(id, service: GameBrainKeychain.igdbIDService)
        GameBrainKeychain.write(sec, service: GameBrainKeychain.igdbSecretService)
        hasIGDB = !id.isEmpty && !sec.isEmpty
        lastError = nil
        if hasIGDB { Task { await refreshDetails() } }
    }

    /// True when a request is still due: GameBrain details missing, or (IGDB connected) release date missing / stale.
    func needsDetails(_ game: GameBrainGame, now: Date = Date()) -> Bool {
        hasIGDB ? game.needsRelease(now: now) : game.needsBrainDetails
    }

    // MARK: Derived

    /// Cached articles of followed games, newest first, with the same article from several games shown once.
    var latest: [GameBrainNewsItem] {
        let followed = Set(trackedGames.map(\.id))
        var seen = Set<URL>()
        return items.filter { followed.contains($0.gameID) && seen.insert($0.url).inserted }
    }

    func items(for gameID: Int) -> [GameBrainNewsItem] {
        items.filter { $0.gameID == gameID }
    }

    /// Same game: same GameBrain id, or same IGDB id (Discover games only have an IGDB id).
    private static func same(_ a: GameBrainGame, _ b: GameBrainGame) -> Bool {
        a.id == b.id || (a.igdbID != nil && a.igdbID == b.igdbID)
    }

    func isTracked(_ game: GameBrainGame) -> Bool {
        trackedGames.contains { Self.same($0, game) }
    }

    func isWishlisted(_ game: GameBrainGame) -> Bool {
        wishlist.contains { Self.same($0, game) }
    }

    /// The freshest copy we have of a game (followed list first, then wishlist).
    func game(id: Int) -> GameBrainGame? {
        trackedGames.first { $0.id == id } ?? wishlist.first { $0.id == id } ?? discover.first { $0.id == id }
    }

    /// Soonest upcoming release first, then games without a date, then released games (newest first).
    func sortedByRelease(_ games: [GameBrainGame]) -> [GameBrainGame] {
        let now = Date()
        func rank(_ g: GameBrainGame) -> Int {
            switch g.releaseStatus(now: now) {
            case .upcoming, .today, .expected:   return 0
            case .unknown, .yearOnly:            return 1
            case .released, .releasedEarlier:    return 2
            }
        }
        return games.sorted { a, b in
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            let missing: Date = ra == 2 ? .distantPast : .distantFuture
            let da = a.releaseDate ?? missing, db = b.releaseDate ?? missing
            if da != db { return ra == 2 ? da > db : da < db }
            return a.name < b.name
        }
    }

    /// The followed or wishlisted game that releases next (exact date known), if any.
    var nextRelease: GameBrainGame? {
        let now = Date()
        var seen = Set<Int>()
        return (trackedGames + wishlist)
            .filter { seen.insert($0.id).inserted }
            .filter {
                switch $0.releaseStatus(now: now) {
                case .upcoming, .today: return true
                default: return false
                }
            }
            .min { ($0.releaseDate ?? .distantFuture) < ($1.releaseDate ?? .distantFuture) }
    }

    // MARK: Tracked games

    /// Starts following a game, loads its first page of news and its details (release date…).
    func track(_ game: GameBrainGame) {
        guard !isTracked(game) else { return }
        let entry = wishlist.first { $0.id == game.id } ?? game
        trackedGames.append(entry)
        saveTracked()
        Task {
            await refresh(only: [entry.id])
            await refreshDetails(ids: [entry.id])
        }
    }

    func untrack(_ game: GameBrainGame) {
        let ids = trackedGames.filter { Self.same($0, game) }.map(\.id)
        trackedGames.removeAll { Self.same($0, game) }
        for id in ids {
            newsChecked[id] = nil
            items.removeAll { $0.gameID == id }
        }
        saveChecked()
        saveTracked()
        saveCache()
    }

    // MARK: Wishlist

    func toggleWishlist(_ game: GameBrainGame) {
        if let index = wishlist.firstIndex(where: { Self.same($0, game) }) {
            let removed = wishlist.remove(at: index)
            saveWishlist()
            // Articles loaded for a game that is neither followed nor wishlisted are just clutter.
            if !isTracked(removed) {
                items.removeAll { $0.gameID == removed.id }
                saveCache()
            }
        } else {
            let entry = trackedGames.first { Self.same($0, game) } ?? game
            wishlist.append(entry)
            saveWishlist()
            if needsDetails(entry) {
                Task { await refreshDetails(ids: [entry.id]) }
            }
        }
    }

    // MARK: Discover (IGDB)

    /// Follows any game. A Discover game (negative id, IGDB only) is first matched to its GameBrain id
    /// by name (0.1 token), keeping the IGDB data and its wishlist heart.
    /// Returns the followed game's GameBrain id (nil on failure). Its first page of news is loaded
    /// before returning, so the News tab has it ready.
    @discardableResult
    func follow(_ game: GameBrainGame) async -> Int? {
        if game.id > 0 { track(game); return game.id }
        if let existing = trackedGames.first(where: { Self.same($0, game) }) { return existing.id }
        guard hasKey else { lastError = .missingKey; return nil }
        do {
            let (found, quota) = try await GameBrainAPI.suggestions(game.name, limit: 10, key: apiKey)
            apply(quota)
            let target = IGDBAPI.normalize(game.name)
            guard let match = found.first(where: { IGDBAPI.normalize($0.name) == target }) else {
                lastError = .notFound
                return nil
            }
            let real = GameBrainGame(id: match.id,
                                     name: match.name,
                                     year: game.year ?? match.year,
                                     genre: game.genre ?? match.genre,
                                     imageURL: match.imageURL ?? game.imageURL,
                                     link: match.link,
                                     adultOnly: match.adultOnly,
                                     releaseDate: game.releaseDate,
                                     datePrecision: game.datePrecision,
                                     summary: game.summary,
                                     developer: game.developer,
                                     platforms: game.platforms,
                                     screenshots: game.screenshots,
                                     rating: game.rating,
                                     detailsUpdated: game.detailsUpdated,
                                     announceDate: game.announceDate,
                                     announcePrecision: game.announcePrecision,
                                     igdbID: game.igdbID,
                                     igdbUpdated: game.igdbUpdated,
                                     hypes: game.hypes,
                                     follows: game.follows,
                                     coverURL: game.coverURL,
                                     trailerID: game.trailerID,
                                     trailerChecked: game.trailerChecked)
            if let i = wishlist.firstIndex(where: { Self.same($0, game) }) {
                wishlist[i] = real
                saveWishlist()
            }
            lastError = nil
            if !isTracked(real) {
                trackedGames.append(real)
                saveTracked()
            }
            await refresh(only: [real.id])
            return real.id
        } catch {
            if !isCancellation(error) { record(error) }
            return nil
        }
    }

    /// Upcoming releases from IGDB (free). Cached for 6 h; `force` = pull-to-refresh.
    func refreshDiscover(force: Bool = false) async {
        guard hasIGDB else { lastError = .missingIGDB; return }
        if !force, !discover.isEmpty, let t = discoverUpdated, Date().timeIntervalSince(t) < 6 * 60 * 60 { return }
        guard !isLoadingDiscover else { return }
        isLoadingDiscover = true
        defer { isLoadingDiscover = false }
        let creds = igdbCredentials
        do {
            let games = try await IGDBAPI.upcoming(clientID: creds.id, secret: creds.secret)
            discover = games
            discoverUpdated = Date()
            saveDiscover()
            lastError = nil
        } catch {
            if !isCancellation(error) { record(error) }
        }
    }

    // MARK: Search

    /// Type-ahead search. Call it (debounced) as the user types; the latest results land in `suggestions`.
    func suggest(_ query: String) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { suggestions = []; return }
        isSearching = true
        defer { isSearching = false }
        do {
            let (games, quota) = try await GameBrainAPI.suggestions(q, key: apiKey)
            apply(quota)
            suggestions = games
            lastError = nil
        } catch {
            if !isCancellation(error) { record(error) }
        }
    }

    /// Finds a game by its GameBrain ID. Already-known games are answered from the local lists
    /// unless their details are missing.
    /// Returns nil (and sets `lastError`) when the ID doesn't exist or the request fails.
    func lookUp(id: Int) async -> GameBrainGame? {
        guard id > 0 else { return nil }
        if let known = game(id: id), known.detailsUpdated != nil { return known }
        guard hasKey else { lastError = .missingKey; return nil }
        isSearching = true
        defer { isSearching = false }
        do {
            let (game, quota) = try await GameBrainAPI.game(id: id, key: apiKey)
            apply(quota)
            applyDetails(game)
            lastError = nil
            return game
        } catch {
            if !isCancellation(error) { record(error) }
            return nil
        }
    }

    func clearSuggestions() { suggestions = [] }

    // MARK: Refresh

    /// News older than `minInterval` (default 6 h) is refreshed — each tracked game costs 1 token —
    /// then missing / stale game details are filled in (cheap: released games are fetched once).
    func refreshIfDue() async {
        await refresh()          // only games whose news is older than `newsInterval`
        await refreshDetails()   // only games with missing / stale details
    }

    /// Pull-to-refresh: news for every followed game, then any details that are due.
    func refreshAll() async {
        await refresh(force: true)
        await refreshDetails()
    }

    /// Fetches the newest page for each tracked game (or only `ids`), one request at a time.
    /// Returns the number of cached articles.
    @discardableResult
    func refresh(only ids: Set<Int>? = nil, force: Bool = false) async -> Int {
        guard !isRefreshing else { return items.count }
        let now0 = Date()
        let targets = trackedGames.filter { g in
            guard ids?.contains(g.id) ?? true else { return false }
            if force { return true }
            guard let checked = newsChecked[g.id] else { return true }
            return now0.timeIntervalSince(checked) > newsInterval
        }
        guard !targets.isEmpty else { return items.count }
        guard hasKey else { lastError = .missingKey; return items.count }

        isRefreshing = true
        defer { isRefreshing = false }

        var failed: [String] = []
        var fatal = false
        for (index, game) in targets.enumerated() {
            if Task.isCancelled { break }
            do {
                let (fresh, quota) = try await GameBrainAPI.news(for: game, key: apiKey)
                apply(quota)
                merge(fresh, for: game)
                newsChecked[game.id] = Date()
                saveChecked()
                lastError = nil
            } catch {
                if isCancellation(error) { break }
                record(error)
                if let e = error as? GameBrainError, e == .notFound {
                    newsChecked[game.id] = Date()
                    saveChecked()
                }
                failed.append(game.name)
                if let e = error as? GameBrainError, e.isFatal { fatal = true; break }
            }
            if index < targets.count - 1 { try? await Task.sleep(for: gap) }
        }

        // A fatal error (bad key / quota) means nothing was really refreshed: keep the old timestamp.
        if ids == nil && !fatal {
            let now = Date()
            lastRefresh = now
            UserDefaults.standard.set(now, forKey: lastKey)
            failedNames = failed.sorted()
        }
        return items.count
    }

    /// Game data (release date, summary, screenshots, platforms, rating, developer) comes from IGDB and
    /// costs no GameBrain tokens. GameBrain details (1 token, once per game) are only a fallback when IGDB
    /// isn't connected or doesn't know the game. Returns the number of games updated.
    @discardableResult
    func refreshDetails(ids: Set<Int>? = nil, force: Bool = false) async -> Int {
        guard hasKey else { return 0 }
        var seen = Set<Int>()
        let pool = (trackedGames + wishlist).filter { seen.insert($0.id).inserted }
        let targets = pool.filter { (ids?.contains($0.id) ?? true) && (force || needsDetails($0)) }
        guard !targets.isEmpty else { return 0 }

        isLoadingDetails = true
        defer { isLoadingDetails = false }

        var updated = 0
        var igdbBroken = false
        outer: for (index, game) in targets.enumerated() {
            if Task.isCancelled { break }
            var skipBrain = false

            // 1. IGDB: real release date + game data (free).
            if hasIGDB, !igdbBroken, force || game.needsRelease() {
                let creds = igdbCredentials
                do {
                    let release = try await IGDBAPI.release(for: game, clientID: creds.id, secret: creds.secret)
                    applyRelease(release, to: game.id)
                    updated += 1
                    lastError = nil
                } catch {
                    if isCancellation(error) { break outer }
                    record(error)
                    if let e = error as? GameBrainError, e == .invalidIGDB || e == .missingIGDB {
                        igdbBroken = true
                    } else {
                        skipBrain = true   // temporary IGDB trouble: don't spend a token as a stand-in
                    }
                }
            }

            // 2. GameBrain fallback (1 token, once): IGDB missing, broken or doesn't know the game.
            let latest = self.game(id: game.id) ?? game
            if !skipBrain, game.id > 0, latest.needsBrainDetails || (force && !hasIGDB) {
                do {
                    let (fresh, quota) = try await GameBrainAPI.game(id: game.id, key: apiKey)
                    apply(quota)
                    applyDetails(fresh)
                    updated += 1
                    lastError = nil
                } catch {
                    if isCancellation(error) { break outer }
                    if let e = error as? GameBrainError {
                        if e == .notFound {
                            // Don't ask again on every refresh.
                            var stamped = game
                            stamped.detailsUpdated = Date()
                            applyDetails(stamped)
                        } else {
                            record(e)
                            if e.isFatal { break outer }
                        }
                    } else {
                        record(error)
                    }
                }
            }

            if index < targets.count - 1 { try? await Task.sleep(for: gap) }
        }
        return updated
    }

    /// Older articles for one game (next page). Works for any game (followed or not).
    /// Returns how many new articles were added.
    @discardableResult
    func loadMore(for game: GameBrainGame) async -> Int {
        guard hasKey else { lastError = .missingKey; return 0 }
        let before = items(for: game.id).count
        do {
            let (older, quota) = try await GameBrainAPI.news(for: game, offset: before, limit: 10, key: apiKey)
            apply(quota)
            merge(older, for: game)
            lastError = nil
        } catch {
            if !isCancellation(error) { record(error) }
        }
        return items(for: game.id).count - before
    }

    func clearCache() {
        items = []
        lastRefresh = nil
        newsChecked = [:]
        UserDefaults.standard.removeObject(forKey: checkedKey)
        UserDefaults.standard.removeObject(forKey: cacheKey)
        UserDefaults.standard.removeObject(forKey: lastKey)
    }

    // MARK: Internals

    /// Writes fresh details into every copy of the game (followed list and wishlist),
    /// keeping fields the detail call didn't return.
    private func applyDetails(_ fresh: GameBrainGame) {
        func merged(_ old: GameBrainGame) -> GameBrainGame {
            var g = fresh
            if g.name.hasPrefix("Game #") { g.name = old.name }
            g.year = old.releaseDate != nil ? old.year : (fresh.year ?? old.year)
            g.genre = fresh.genre ?? old.genre
            g.imageURL = fresh.imageURL ?? old.imageURL
            g.link = fresh.link ?? old.link
            g.adultOnly = fresh.adultOnly || old.adultOnly
            // The real release date belongs to IGDB: GameBrain never overwrites it.
            g.releaseDate = old.releaseDate
            g.datePrecision = old.datePrecision
            g.igdbID = old.igdbID
            g.igdbUpdated = old.igdbUpdated
            g.hypes = old.hypes
            g.follows = old.follows
            g.coverURL = old.coverURL
            g.trailerID = old.trailerID
            g.trailerChecked = old.trailerChecked
            // GameBrain's date is the announcement date. A not-found stamp has none: keep what we had.
            if fresh.announceDate != nil {
                g.announceDate = fresh.announceDate
                g.announcePrecision = fresh.announcePrecision
            } else {
                g.announceDate = old.announceDate
                g.announcePrecision = old.announcePrecision
            }
            g.summary = fresh.summary ?? old.summary
            g.developer = fresh.developer ?? old.developer
            g.platforms = fresh.platforms ?? old.platforms
            g.screenshots = fresh.screenshots ?? old.screenshots
            g.rating = fresh.rating ?? old.rating
            return g
        }
        if let i = trackedGames.firstIndex(where: { $0.id == fresh.id }) {
            trackedGames[i] = merged(trackedGames[i])
            saveTracked()
        }
        if let i = wishlist.firstIndex(where: { $0.id == fresh.id }) {
            wishlist[i] = merged(wishlist[i])
            saveWishlist()
        }
    }

    /// Writes the IGDB result into every copy of the game. nil (no match) keeps the old date
    /// but still stamps the check, so unmatched games aren't re-queried on every refresh.
    private func applyRelease(_ release: IGDBAPI.Release?, to id: Int) {
        func patched(_ old: GameBrainGame) -> GameBrainGame {
            var g = old
            g.igdbUpdated = Date()
            g.trailerChecked = true
            if let release {
                g.igdbID = release.igdbID
                g.releaseDate = release.date
                g.datePrecision = release.precision
                if let date = release.date { g.year = Calendar.current.component(.year, from: date) }
                // IGDB is the game-data source: details count as loaded, GameBrain isn't asked for them.
                g.detailsUpdated = Date()
                if let v = release.summary { g.summary = v }
                if let v = release.developer { g.developer = v }
                if let v = release.platforms { g.platforms = v }
                if let v = release.rating { g.rating = v }
                if let v = release.cover { g.coverURL = v }
                if let v = release.trailerID { g.trailerID = v }
                if !release.screenshots.isEmpty { g.screenshots = release.screenshots }
                if g.genre == nil { g.genre = release.genre }
                if g.imageURL == nil { g.imageURL = release.screenshots.first ?? release.cover }
            }
            return g
        }
        if let i = trackedGames.firstIndex(where: { $0.id == id }) {
            trackedGames[i] = patched(trackedGames[i])
            saveTracked()
        }
        if let i = wishlist.firstIndex(where: { $0.id == id }) {
            wishlist[i] = patched(wishlist[i])
            saveWishlist()
        }
    }

    /// Adds new articles (existing ones are kept, so pages loaded with `loadMore` survive a refresh),
    /// then sorts newest-first and applies the caps.
    private func merge(_ fresh: [GameBrainNewsItem], for game: GameBrainGame) {
        var all = items
        var seen = Set(all.map(\.id))
        for item in fresh where seen.insert(item.id).inserted { all.append(item) }

        // Keep the stored game name current (it can change if the game is re-tracked).
        all = all.map { item in
            guard item.gameID == game.id, item.gameName != game.name else { return item }
            var copy = item
            copy.gameName = game.name
            return copy
        }

        all.sort { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }

        var perGame: [Int: Int] = [:]
        all = all.filter { item in
            let n = perGame[item.gameID, default: 0]
            guard n < perGameCap else { return false }
            perGame[item.gameID] = n + 1
            return true
        }
        items = Array(all.prefix(totalCap))
        saveCache()
    }

    private func apply(_ quota: GameBrainAPI.Quota) {
        if let left = quota.left { quotaLeft = left }
    }

    private func record(_ error: Error) {
        lastError = (error as? GameBrainError) ?? .network(error.localizedDescription)
    }

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let e = error as? URLError, e.code == .cancelled { return true }
        return false
    }

    private func saveTracked() {
        if let data = try? JSONEncoder().encode(trackedGames) {
            UserDefaults.standard.set(data, forKey: trackedKey)
        }
    }

    private func saveWishlist() {
        if let data = try? JSONEncoder().encode(wishlist) {
            UserDefaults.standard.set(data, forKey: wishlistKey)
        }
    }

    private func saveDiscover() {
        if let data = try? JSONEncoder().encode(discover) {
            UserDefaults.standard.set(data, forKey: discoverKey)
        }
        UserDefaults.standard.set(discoverUpdated, forKey: discoverTimeKey)
    }

    private func saveChecked() {
        if let data = try? JSONEncoder().encode(newsChecked) {
            UserDefaults.standard.set(data, forKey: checkedKey)
        }
    }

    private func saveCache() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
    }
}
