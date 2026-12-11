//
//  SkipSegment.swift
//  Grim
//
//  Created by rs on 27/10/2026.
//


//
//  SkipDBClient.swift
//  Grim
//
//  Intro timestamps from SkipDB (https://skipdb.tv/docs): GET /api/segments, open, 120 requests/min.
//  Only the intro segment is used. Anything unusable (no data, out-of-range match, error, offline)
//  returns nil; the engine then tries IntroDBClient, and finally the manual Skip Intro button.
//  SkipSegment (shared by both clients) lives here.
//

import Foundation

public struct SkipSegment: Sendable, Equatable {
    public let start: TimeInterval
    public let end: TimeInterval
    /// exact | shifted | agnostic (SkipDB, out-of-range is never returned) or unverified (IntroDB).
    public let match: String
    public let confidence: Double
    /// "SkipDB", "IntroDB" or "TheIntroDB".
    public let source: String
}

/// The kinds of timeline segment the online databases know about.
public enum SegmentKind: String, Sendable, CaseIterable {
    case recap, intro, credits, preview
}

/// Everything one lookup found for an episode (any field may be nil).
public struct SkipMarks: Sendable, Equatable {
    public var recap: SkipSegment?
    public var intro: SkipSegment?
    public var credits: SkipSegment?
    public var preview: SkipSegment?

    public init(recap: SkipSegment? = nil, intro: SkipSegment? = nil,
                credits: SkipSegment? = nil, preview: SkipSegment? = nil) {
        self.recap = recap; self.intro = intro; self.credits = credits; self.preview = preview
    }

    public static let empty = SkipMarks()

    public subscript(kind: SegmentKind) -> SkipSegment? {
        get {
            switch kind {
            case .recap: return recap
            case .intro: return intro
            case .credits: return credits
            case .preview: return preview
            }
        }
        set {
            switch kind {
            case .recap: recap = newValue
            case .intro: intro = newValue
            case .credits: credits = newValue
            case .preview: preview = newValue
            }
        }
    }

    /// `self` wins; anything it is missing comes from `other`.
    public func filling(from other: SkipMarks) -> SkipMarks {
        var out = self
        for kind in SegmentKind.allCases where out[kind] == nil { out[kind] = other[kind] }
        return out
    }

    /// For the scrubber, in time order.
    public var timeline: [TimelineMark] {
        SegmentKind.allCases
            .compactMap { kind in self[kind].map { TimelineMark(kind: kind, start: $0.start, end: $0.end) } }
            .sorted { $0.start < $1.start }
    }
}

/// One coloured stretch on the scrubber.
public struct TimelineMark: Sendable, Equatable, Identifiable {
    public let kind: SegmentKind
    public let start: TimeInterval
    public let end: TimeInterval
    public var id: String { "\(kind.rawValue)|\(start)" }
}

public actor SkipDBClient {
    public static let shared = SkipDBClient()

    private struct Found { let intro: SkipSegment? }

    private struct Response: Decodable {
        struct Segment: Decodable {
            let startMS: Double
            let endMS: Double
            let match: String?
            let confidence: Double?
            enum CodingKeys: String, CodingKey {
                case startMS = "start_ms", endMS = "end_ms", match, confidence
            }
        }
        struct Segments: Decodable { let intro: Lossy<Segment>? }
        let segments: Segments?
    }

    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()
    private var cache = TTLCache<Found>(ttl: 3600)

    /// The intro of one episode, matched to this stream's length (seconds). nil = none / unsure / failed.
    public func intro(imdbID: String, season: Int, episode: Int, duration: TimeInterval) async -> SkipSegment? {
        let secs = Int(duration.rounded())
        let key = "\(imdbID)|\(season)|\(episode)|\(secs)"
        if let hit = cache.get(key) { return hit.intro }

        var comps = URLComponents(string: "https://api.skipdb.tv/api/segments")
        comps?.queryItems = [
            URLQueryItem(name: "imdb_id", value: imdbID),
            URLQueryItem(name: "season", value: String(season)),
            URLQueryItem(name: "episode", value: String(episode)),
            URLQueryItem(name: "type", value: "intro"),
            URLQueryItem(name: "duration", value: String(secs)),
            URLQueryItem(name: "adjust", value: "conservative"),   // may shift earlier, never later
        ]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch { return nil }   // offline / cancelled: not cached
        guard let http = resp as? HTTPURLResponse else { return nil }
        if http.statusCode == 404 { cache.set(key, Found(intro: nil)); return nil }
        guard http.statusCode == 200, let dto = try? JSONDecoder().decode(Response.self, from: data) else { return nil }

        let seg = dto.segments?.intro?.value.flatMap(Self.make)
        cache.set(key, Found(intro: seg))
        return seg
    }

    private static func make(_ s: Response.Segment) -> SkipSegment? {
        let match = s.match ?? "agnostic"
        guard match != "out-of-range" else { return nil }          // too uncertain: use the manual button
        let start = s.startMS / 1000, end = s.endMS / 1000
        // 0...0 is SkipDB's "confirmed: this episode has no intro" marker; real segments are 5s or longer.
        guard start.isFinite, end.isFinite, start >= 0, end - start >= 5 else { return nil }
        return SkipSegment(start: start, end: end, match: match, confidence: s.confidence ?? 0, source: "SkipDB")
    }
}
