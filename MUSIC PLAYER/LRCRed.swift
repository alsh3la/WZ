//
//  LRCRed.swift
//  Grim
//
//  Created by rs on 01/11/2026.
//


//
//  LRCRed.swift
//  Grim
//
//  Second lyrics source (used when LRCLIB has nothing, or only unsynced text).
//   1. Search  : https://lrc.red/api/v1?q=<title artist>   (fallback: /search.json?q=)
//   2. Document: https://lrc.red/s/<ISRC>.ttml             (Apple-style TTML)
//   3. TTML is converted to LRC ([mm:ss.xx] line stamps, optional <mm:ss.xx> word stamps).
//

import Foundation

nonisolated enum LRCRed {
    /// true  -> enhanced LRC:  [00:12.30]<00:12.30>Hel<00:12.55>lo <00:13.00>world
    /// false -> plain line-synced LRC (works everywhere).
    static let wordLevel = false

    private static let base = "https://lrc.red"
    private static let maxDurationGap = 8.0

    private nonisolated struct Hit {
        let isrc: String
        let title: String
        let artist: String
        let duration: Double      // seconds, 0 = unknown
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.httpAdditionalHeaders = ["User-Agent": "Grim/1.0"]
        return URLSession(configuration: c)
    }()

    // MARK: Public

    /// Synced LRC text, or nil if lrc.red has nothing usable for this song.
    static func lyrics(title: String, artist: String, duration: Double) async -> String? {
        let term = [title, artist].filter { !$0.isEmpty }.joined(separator: " ")
        guard !term.isEmpty else { return nil }

        var hits = await search(path: "/api/v1", term: term)
        if hits.isEmpty { hits = await search(path: "/search.json", term: term) }

        for hit in rank(hits, title: title, artist: artist, duration: duration).prefix(3) {
            guard let url = URL(string: "\(base)/s/\(hit.isrc).ttml"),
                  let data = await get(url),
                  let lrc = lrc(fromTTML: data, wordLevel: wordLevel) else { continue }
            return lrc
        }
        return nil
    }

    // MARK: Network

    private static func get(_ url: URL) async -> Data? {
        guard let (d, r) = try? await session.data(from: url),
              (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }

    private static func search(path: String, term: String) async -> [Hit] {
        guard var c = URLComponents(string: base + path) else { return [] }
        c.queryItems = [URLQueryItem(name: "q", value: term)]
        guard let url = c.url, let data = await get(url) else { return [] }
        return hits(from: data)
    }

    /// Tolerant of the response shape: a bare array, or an object holding one.
    private static func hits(from data: Data) -> [Hit] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var items: [[String: Any]] = []
        if let a = root as? [[String: Any]] {
            items = a
        } else if let d = root as? [String: Any] {
            for k in ["hits", "results", "data", "items", "songs", "tracks"] {
                if let a = d[k] as? [[String: Any]] { items = a; break }
            }
        }

        func str(_ d: [String: Any], _ keys: [String]) -> String {
            for k in keys { if let s = d[k] as? String { return s } }
            return ""
        }

        return items.compactMap { d in
            let code = str(d, ["isrc"]).replacingOccurrences(of: "-", with: "").uppercased()
            guard code.range(of: #"^[A-Z]{2}[A-Z0-9]{3}\d{7}$"#, options: .regularExpression) != nil else { return nil }

            var dur = 0.0
            for k in ["duration", "durationMs", "duration_ms"] {
                if let n = d[k] as? NSNumber { dur = n.doubleValue; break }
            }
            if dur > 1000 { dur /= 1000 }       // milliseconds -> seconds

            return Hit(isrc: code,
                       title: str(d, ["title", "name", "trackName"]),
                       artist: str(d, ["artist", "artistName"]),
                       duration: dur)
        }
    }

    // MARK: Matching

    private static func norm(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func rank(_ hits: [Hit], title: String, artist: String, duration: Double) -> [Hit] {
        let t = norm(title), a = norm(artist)

        func score(_ h: Hit) -> Double? {          // lower = better, nil = reject
            var v = 0.0
            let ht = norm(h.title)
            if !ht.isEmpty, !t.isEmpty {
                if ht == t { v -= 100 }
                else if ht.contains(t) || t.contains(ht) { v -= 40 }
                else { return nil }
            }
            let ha = norm(h.artist)
            if !ha.isEmpty, !a.isEmpty {
                if ha.contains(a) || a.contains(ha) { v -= 30 } else { v += 50 }
            }
            if duration > 0, h.duration > 0 {
                let gap = abs(h.duration - duration)
                if gap > maxDurationGap { return nil }
                v += gap
            }
            return v
        }

        return hits.compactMap { h in score(h).map { (h, $0) } }
            .sorted { $0.1 < $1.1 }
            .map { $0.0 }
    }

    // MARK: TTML -> LRC

    static func lrc(fromTTML data: Data, wordLevel: Bool) -> String? {
        let reader = TTMLReader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse() || !reader.lines.isEmpty else { return nil }

        let lines = reader.lines.sorted { $0.begin < $1.begin }
        guard lines.count >= 2 else { return nil }

        return lines.map { l in
            "[\(stamp(l.begin))]" + (wordLevel ? l.enhanced : l.text)
        }.joined(separator: "\n")
    }

    fileprivate static func stamp(_ t: Double) -> String {
        let cs = Int((max(t, 0) * 100).rounded())
        return String(format: "%02d:%02d.%02d", cs / 6000, (cs / 100) % 60, cs % 100)
    }

    fileprivate static func seconds(_ raw: String?) -> Double? {
        guard var s = raw?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasSuffix("ms") { return Double(s.dropLast(2)).map { $0 / 1000 } }
        if s.hasSuffix("s") { s.removeLast() }
        var total = 0.0
        for part in s.split(separator: ":") {
            guard let v = Double(part) else { return nil }
            total = total * 60 + v
        }
        return total
    }

    private nonisolated final class TTMLReader: NSObject, XMLParserDelegate {
        struct Line {
            var begin: Double
            var text: String
            var enhanced: String
        }

        var lines: [Line] = []

        private var begin: Double?
        private var text = ""
        private var enhanced = ""
        private var inLine = false
        /// > 0 while inside a role-tagged span (background vocals, translation, romanisation).
        private var skip = 0
        private var skipStack: [Bool] = []

        private func collapse(_ s: String) -> String {
            s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attrs: [String: String] = [:]) {
            switch name {
            case "p":
                begin = LRCRed.seconds(attrs["begin"])
                text = ""
                enhanced = ""
                inLine = true
                skip = 0
                skipStack = []
            case "span" where inLine:
                let skipped = attrs["ttm:role"] != nil || skip > 0
                skipStack.append(skipped)
                if skipped { skip += 1 }
                else if let b = LRCRed.seconds(attrs["begin"]) { enhanced += "<\(LRCRed.stamp(b))>" }
            case "br" where inLine && skip == 0:
                text += " "
                enhanced += " "
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard inLine, skip == 0 else { return }
            text += string
            enhanced += string
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            switch name {
            case "span" where inLine:
                if skipStack.popLast() == true { skip -= 1 }
            case "p" where inLine:
                inLine = false
                let t = collapse(text)
                if let b = begin, !t.isEmpty {
                    lines.append(Line(begin: b, text: t, enhanced: collapse(enhanced)))
                }
            default:
                break
            }
        }
    }
}