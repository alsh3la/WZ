//
//  TheIntroDBClient.swift
//  Grim
//
//  Created by rs on 27/10/2026.
//


//
//  TheIntroDBClient.swift
//  Grim
//
//  Third intro source: TheIntroDB (https://theintrodb.org/docs), GET /v4/media,
//  anonymous reads (30 requests / 10 s, 5,000 lookups / day). Same pattern as
//  IntroDBClient, but it also returns recap, credits and preview — so it feeds the
//  scrubber markers and the Up Next card, not just the Skip Intro button.
//  Priority for the intro itself stays SkipDB (matched to this stream's length),
//  then IntroDB, then TheIntroDB; the merge happens in PlaybackEngine.
//

import Foundation

public actor TheIntroDBClient {
    public static let shared = TheIntroDBClient()

    private struct Found { let marks: SkipMarks }

    private struct Response: Decodable {
        struct Segment: Decodable {
            let startMS: Double?
            let endMS: Double?
            enum CodingKeys: String, CodingKey { case startMS = "start_ms", endMS = "end_ms" }
        }
        // Every array is always present but may hold nulls; Lossy skips those.
        let intro: [Lossy<Segment>]?
        let recap: [Lossy<Segment>]?
        let credits: [Lossy<Segment>]?
        let preview: [Lossy<Segment>]?
    }

    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()
    private var cache = TTLCache<Found>(ttl: 3600)

    /// Everything TheIntroDB knows about one episode. Missing / failed kinds stay nil.
    public func marks(imdbID: String, season: Int, episode: Int, duration: TimeInterval) async -> SkipMarks {
        let secs = Int(duration.rounded())
        let key = "\(imdbID)|\(season)|\(episode)|\(secs)"
        if let hit = cache.get(key) { return hit.marks }

        var comps = URLComponents(string: "https://api.theintrodb.org/v4/media")
        comps?.queryItems = [
            URLQueryItem(name: "imdb_id", value: imdbID),
            URLQueryItem(name: "season", value: String(season)),
            URLQueryItem(name: "episode", value: String(episode)),
        ]
        // Picks the release version whose length matches this stream.
        if secs > 0 { comps?.queryItems?.append(URLQueryItem(name: "duration_ms", value: String(secs * 1000))) }
        guard let url = comps?.url else { return .empty }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch { return .empty }   // offline / cancelled: not cached
        guard let http = resp as? HTTPURLResponse else { return .empty }
        if http.statusCode == 404 { cache.set(key, Found(marks: .empty)); return .empty }
        guard http.statusCode == 200, let dto = try? JSONDecoder().decode(Response.self, from: data) else { return .empty }

        var marks = SkipMarks.empty
        for kind in SegmentKind.allCases {
            let list: [Lossy<Response.Segment>]?
            switch kind {
            case .intro:   list = dto.intro
            case .recap:   list = dto.recap
            case .credits: list = dto.credits
            case .preview: list = dto.preview
            }
            // Intro / recap: start optional (nil = from the top), end required.
            // Credits / preview: start required, end optional (nil = runs to the media end).
            let leadIn = kind == .intro || kind == .recap
            for seg in list ?? [] {
                guard let s = seg.value, let made = Self.make(s, leadIn: leadIn, duration: duration) else { continue }
                marks[kind] = made   // first usable segment of this kind wins
                break
            }
        }
        cache.set(key, Found(marks: marks))
        return marks
    }

    private static func make(_ s: Response.Segment, leadIn: Bool, duration: TimeInterval) -> SkipSegment? {
        var start = s.startMS.map { $0 / 1000 }
        var end = s.endMS.map { $0 / 1000 }
        if leadIn {
            start = start ?? 0
            guard let e = end, e.isFinite else { return nil }
            end = e
        } else {
            guard let st = start, st.isFinite else { return nil }
            start = st
            end = end ?? max(duration, st + 1)   // open end: the segment runs to the media end
        }
        // 0...0 is TheIntroDB's "confirmed: this episode has no such segment".
        guard let st = start, let e = end, st.isFinite, e.isFinite, st >= 0, e > st else { return nil }
        return SkipSegment(start: st, end: e, match: "unverified", confidence: 0, source: "TheIntroDB")
    }
}