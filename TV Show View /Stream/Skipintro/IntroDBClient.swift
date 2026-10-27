//
//  IntroDBClient 2.swift
//  Grim
//
//  Created by rs on 27/10/2026.
//


//
//  IntroDBClient.swift
//  Grim
//
//  Created by rs on 27/10/2026.
//


//
//  IntroDBClient.swift
//  Grim
//
//  Backup intro timestamps from IntroDB (https://introdb.app/docs/api): GET /segments, anonymous reads.
//  Used only when SkipDB has nothing. IntroDB can't match against the stream length, so these
//  timestamps are unverified for the cut you are playing. Anything unusable returns nil.
//

import Foundation

public actor IntroDBClient {
    public static let shared = IntroDBClient()

    private struct Found { let intro: SkipSegment? }

    private struct Response: Decodable {
        struct Segment: Decodable {
            let startSec: Double
            let endSec: Double
            let confidence: Double?
            enum CodingKeys: String, CodingKey { case startSec = "start_sec", endSec = "end_sec", confidence }
        }
        let intro: Lossy<Segment>?
    }

    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()
    private var cache = TTLCache<Found>(ttl: 3600)

    /// The intro of one episode. nil = none / failed. `no_intro` (confirmed none) also counts as none.
    public func intro(imdbID: String, season: Int, episode: Int) async -> SkipSegment? {
        let key = "\(imdbID)|\(season)|\(episode)"
        if let hit = cache.get(key) { return hit.intro }

        var comps = URLComponents(string: "https://api.introdb.app/segments")
        comps?.queryItems = [
            URLQueryItem(name: "imdb_id", value: imdbID),
            URLQueryItem(name: "season", value: String(season)),
            URLQueryItem(name: "episode", value: String(episode)),
        ]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch { return nil }   // offline / cancelled: not cached
        guard let http = resp as? HTTPURLResponse else { return nil }
        if http.statusCode == 404 { cache.set(key, Found(intro: nil)); return nil }
        guard http.statusCode == 200, let dto = try? JSONDecoder().decode(Response.self, from: data) else { return nil }

        var seg: SkipSegment?
        if let s = dto.intro?.value, s.startSec.isFinite, s.endSec.isFinite, s.startSec >= 0, s.endSec - s.startSec >= 5 {
            seg = SkipSegment(start: s.startSec, end: s.endSec, match: "unverified",
                              confidence: s.confidence ?? 0, source: "IntroDB")
        }
        cache.set(key, Found(intro: seg))
        return seg
    }
}
