//
//  TraktAirSchedule.swift
//  Grim
//
//  Air dates and times from Trakt for one show, used by the TV Calendar, the "Airing This Week"
//  rail and upcoming episode rows. Public endpoints only: the `trakt-api-key` header (client ID
//  from Info.plist, via applyTraktHeaders) and no sign-in.
//
//    show id:   GET /search/imdb/{tt…}?type=show   (else GET /search/show?query=…)
//    show:      GET /shows/{id}?extended=full       (network, runtime, airs day/time/timezone)
//    window:    GET /shows/{id}/last_episode + /next_episode (204 when none)
//    episodes:  GET /shows/{id}/seasons/{n}?extended=full for those seasons (first_aired in UTC)
//
//  3–5 calls per show, cached 30 min in memory; Trakt ids are remembered in UserDefaults.
//  A failed refresh keeps the last good copy.
//

import Foundation

struct TraktAirEpisode: Sendable, Hashable {
    let season: Int
    let number: Int
    let title: String?
    /// Exact air moment (Trakt stores it in UTC). nil: not scheduled yet.
    let firstAired: Date?
    let runtime: Int?
}

struct TraktAirSchedule: Sendable {
    struct Airs: Sendable, Hashable {
        let day: String?
        let time: String?
        let timezone: String?
    }

    let traktID: Int
    let network: String?
    let runtime: Int?
    let airs: Airs?
    let episodes: [TraktAirEpisode]
    let fetched: Date

    func episode(season: Int, number: Int) -> TraktAirEpisode? {
        episodes.first { $0.season == season && $0.number == number }
    }
}

actor TraktAirAPI {
    static let shared = TraktAirAPI()

    private static let idsKey = "grim.trakt.showIDs.v1"
    private static let maxAge: TimeInterval = 1800
    private static let notFoundRetry: TimeInterval = 6 * 3600

    private var ids: [String: Int]
    private var cache: [Int: TraktAirSchedule] = [:]
    private var inflight: [Int: Task<TraktAirSchedule?, Never>] = [:]
    /// Lookup key -> when Trakt had no match (not retried for 6 h).
    private var notFound: [String: Date] = [:]
    private let session: URLSession

    private init() {
        ids = (UserDefaults.standard.dictionary(forKey: Self.idsKey) as? [String: Int]) ?? [:]
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.urlCache = nil
        session = URLSession(configuration: cfg)
    }

    /// The show's schedule, or nil (no client ID, no match, or Trakt unreachable with nothing cached).
    func schedule(title: String, imdb: String?, force: Bool = false) async -> TraktAirSchedule? {
        // Trakt needs the client ID from Info.plist. TraktConfig is read on the main actor, which works
        // whatever isolation it has.
        guard await MainActor.run(body: { TraktConfig.isConfigured }) else { return nil }
        guard let id = await showID(title: title, imdb: imdb) else { return nil }
        if !force, let hit = cache[id], Date().timeIntervalSince(hit.fetched) < Self.maxAge { return hit }
        if let running = inflight[id] { return await running.value }

        let task = Task { await self.load(id) }
        inflight[id] = task
        let fresh = await task.value
        inflight[id] = nil
        if let fresh { cache[id] = fresh; return fresh }
        return cache[id]   // keep the last good copy
    }

    // MARK: Lookup

    private func showID(title: String, imdb: String?) async -> Int? {
        let key = imdb.map { "imdb|\($0)" } ?? "q|" + title.lowercased()
        if let id = ids[key] { return id }
        if let miss = notFound[key], Date().timeIntervalSince(miss) < Self.notFoundRetry { return nil }

        var found: Int?
        var failed = false
        do {
            if let imdb {
                let hits: [SearchHit]? = try await get("search/imdb/\(imdb)", query: [.init(name: "type", value: "show")])
                found = hits?.first(where: { $0.show != nil })?.show?.ids.trakt
            }
            if found == nil {
                let q = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !q.isEmpty {
                    let hits: [SearchHit]? = try await get("search/show", query: [.init(name: "query", value: q),
                                                                                    .init(name: "limit", value: "1")])
                    found = hits?.first?.show?.ids.trakt
                }
            }
        } catch {
            failed = true   // network / 5xx: try again next time, don't remember a miss
        }
        if let found {
            ids[key] = found
            UserDefaults.standard.set(ids, forKey: Self.idsKey)
        } else if !failed {
            notFound[key] = Date()
        }
        return found
    }

    // MARK: Load

    private func load(_ id: Int) async -> TraktAirSchedule? {
        do {
            async let showReq: ShowDTO? = get("shows/\(id)", query: [.init(name: "extended", value: "full")])
            async let lastReq: EpisodeRef? = get("shows/\(id)/last_episode")
            async let nextReq: EpisodeRef? = get("shows/\(id)/next_episode")
            let (show, last, next) = try await (showReq, lastReq, nextReq)

            let seasons = Set([last?.season, next?.season].compactMap { $0 }.filter { $0 > 0 })
            var episodes: [TraktAirEpisode] = []
            for season in seasons.sorted() {
                let list: [EpisodeDTO]? = try await get("shows/\(id)/seasons/\(season)",
                                                        query: [.init(name: "extended", value: "full")])
                episodes += (list ?? []).compactMap { e in
                    guard let s = e.season, let n = e.number else { return nil }
                    return TraktAirEpisode(season: s, number: n, title: e.title,
                                           firstAired: Self.date(e.first_aired), runtime: e.runtime)
                }
            }
            return TraktAirSchedule(
                traktID: id, network: show?.network, runtime: show?.runtime,
                airs: show?.airs.map { .init(day: $0.day, time: $0.time, timezone: $0.timezone) },
                episodes: episodes, fetched: Date())
        } catch {
            return nil
        }
    }

    // MARK: Transport

    private struct HTTPFailure: Error { let status: Int }

    /// nil for 204 / 404. Throws on other failures. Honors Retry-After on 429 (twice at most).
    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T? {
        let request: URLRequest = try await MainActor.run {
            guard var c = URLComponents(url: TraktConfig.baseURL.appendingPathComponent(path),
                                        resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
            if !query.isEmpty { c.queryItems = query }
            guard let url = c.url else { throw URLError(.badURL) }
            var r = URLRequest(url: url)
            r.timeoutInterval = 20
            r.applyTraktHeaders(token: nil)   // trakt-api-version + trakt-api-key (client ID); no token
            return r
        }

        for attempt in 0..<3 {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            switch http.statusCode {
            case 200..<300:
                if http.statusCode == 204 || data.isEmpty { return nil }
                return try JSONDecoder().decode(T.self, from: data)
            case 404:
                return nil
            case 429 where attempt < 2:
                let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 2
                try await Task.sleep(for: .seconds(min(max(wait, 1), 10)))
            default:
                throw HTTPFailure(status: http.statusCode)
            }
        }
        throw HTTPFailure(status: 429)
    }

    private static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    // MARK: Wire format

    private struct IDs: Decodable { let trakt: Int }
    private struct ShowRef: Decodable { let ids: IDs }
    private struct SearchHit: Decodable { let show: ShowRef? }
    private struct AirsDTO: Decodable { let day: String?; let time: String?; let timezone: String? }
    private struct ShowDTO: Decodable { let network: String?; let runtime: Int?; let airs: AirsDTO? }
    private struct EpisodeRef: Decodable { let season: Int?; let number: Int? }
    private struct EpisodeDTO: Decodable {
        let season: Int?
        let number: Int?
        let title: String?
        let first_aired: String?
        let runtime: Int?
    }
}

/// "Today 9:00 PM", "Tomorrow 9:00 PM", "Thu 9:00 PM" (this week), else "Thu 30 Nov, 9:00 PM".
enum TraktAirText {
    static func short(_ date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) { return "Today \(time)" }
        if cal.isDateInTomorrow(date) { return "Tomorrow \(time)" }
        if let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: date)).day,
           (0..<7).contains(days) {
            return date.formatted(.dateTime.weekday(.abbreviated)) + " " + time
        }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + ", " + time
    }
}

// MARK: - Main-actor cache for views

/// Trakt schedules per title (keyed by the add-on item id), readable synchronously and observed by SwiftUI.
/// Filled by the title page and the Customizer; read by UpcomingEpisodes.apply (Show Upcoming Episodes).
@MainActor
@Observable
final class TraktAirStore {
    static let shared = TraktAirStore()
    private(set) var schedules: [String: TraktAirSchedule] = [:]

    func schedule(for itemID: String) -> TraktAirSchedule? { schedules[itemID] }

    /// Loads (or reloads) one title. A nil answer clears the entry, so a re-match to an id Trakt doesn't have
    /// can't leave the old show's episodes behind.
    @discardableResult
    func load(itemID: String, title: String, imdb: String?, force: Bool = false) async -> TraktAirSchedule? {
        let s = await TraktAirAPI.shared.schedule(title: title, imdb: imdb, force: force)
        schedules[itemID] = s
        return s
    }
}
