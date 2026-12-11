//
//  ScanProposal.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  StepEditorHelper.swift
//  Addon Playground — Smart Scan
//
//  1. Session scan   Recording ▸ finds the search / catalog / meta / streams requests, pins them as
//                    steps, picks the extraction rules, turns recorded values into {{variables}} and
//                    chains the steps (catalog id → meta {{id}}, episode url → streams {{ep.url}}).
//  2. Step scan      One step ▸ finds its list, fields and values from the sample response.
//
//  `SmartScan` is pure (no UI, no actor) so it runs off the main thread.
//  Everything it proposes is verified against the real response with the recipe engine's own
//  `Extraction` before it is returned: a rule that matches nothing is dropped.
//

import Foundation
import SwiftSoup

// MARK: - Proposal

struct ScanProposal: Sendable {
    var role: StepRole
    var values: [ValueRule] = []
    var list: Extractor?
    var fields: [ValueRule] = []
    var itemCount = 0
    var score: Double = 0

    var isUsable: Bool { !values.isEmpty || (list != nil && !fields.isEmpty) }

    var summary: String {
        var parts: [String] = []
        if !values.isEmpty { parts.append("\(values.count) value(s)") }
        if list != nil { parts.append("list of \(itemCount) with \(fields.count) field(s)") }
        return parts.isEmpty ? "Nothing found" : "Found " + parts.joined(separator: " + ")
    }
}

/// "Server switcher": the page lists links to ITSELF with another query (`?serv=1…6`), one per player.
struct ServerList: Sendable {
    var list: Extractor
    var fields: [ValueRule]
    var names: [String]
}

struct StepGuess: Sendable {
    var exchangeID: String
    var role: StepRole
    var proposal: ScanProposal
    var score: Double
    var servers: ServerList?
    /// A Meta request that carries ONLY the episode list (AJAX / JSON); the show page itself is another request.
    var episodesOnly = false
}

// MARK: - Episode wording (shared by Smart Scan and Suggest rules)

/// Episode / season wording in the languages these sites use. Every pattern has the number in group 1.
enum EpisodePatterns {
    static let detect = #"(?i)(\bepisodes?\b|\bep\.?\s*\d|bölüm|bolum|sezon|season|temporada|capítulo|capitulo|épisode|saison|episodio|\bfolge|حلقة|الحلقة|حلقه|موسم|серия|эпизод|\bs\d+\s*[ex]\d+|\b\d+\s*x\s*\d+\b)"#

    static let episodeNumber: [String] = [
        #"(?i)(?:\bepisodes?|\bep\.?|bölüm|bolum|capítulo|capitulo|épisode|episodio|\bfolge|حلقة|الحلقة|حلقه|الحلقه|серия|эпизод)\s*[:\-]?\s*(\d+)"#,
        #"(?i)(\d+)\s*\.?\s*(?:bölüm|bolum|episode|حلقة|серия)"#,
        #"(?i)\bs\d+\s*e(\d+)"#,
        #"(?i)\b\d+\s*x\s*(\d+)\b"#,
        #"\bE(\d{1,4})\b"#,
        #"(\d{1,4})\s*$"#
    ]
    /// "الموسم الثالث" (= season 3): Arabic sites spell seasons as ordinal WORDS. The regex takes the digit or the word
    /// after "الموسم"; `replace:` filters map the word to its number (longer words first: الأولى before الأول).
    static let arabicSeasonRegex = #"(?:الموسم|موسم)\s*(\d+|[^\s\d]+)"#
    static let arabicOrdinals: [(word: String, number: String)] = [
        ("الأولى", "1"), ("الاولى", "1"), ("الأول", "1"), ("الاول", "1"), ("الثاني", "2"), ("الثانى", "2"), ("الثالث", "3"),
        ("الرابع", "4"), ("الخامس", "5"), ("السادس", "6"), ("السابع", "7"), ("الثامن", "8"), ("التاسع", "9"), ("العاشر", "10")
    ]

    /// The season filter chain when most of `texts` carry an Arabic season (digit or ordinal word), else nil.
    static func arabicSeasonFilters(over texts: [String]) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: arabicSeasonRegex) else { return nil }
        var hits = 0
        for t in texts {
            let ns = t as NSString
            guard let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound else { continue }
            let word = ns.substring(with: m.range(at: 1))
            if Int(word) != nil || arabicOrdinals.contains(where: { $0.word == word }) { hits += 1 }
        }
        guard hits > 0, hits * 2 >= texts.count else { return nil }
        return ["regex:" + arabicSeasonRegex] + arabicOrdinals.map { "replace:\($0.word)=>\($0.number)" }
    }

    /// For episode links whose text carries no number (".../episode-12/", ".../bolum-3").
    static let seasonNumber: [String] = [
        #"(?i)(?:season|sezon|temporada|saison|staffel|stagione|موسم|الموسم|сезон)\s*[:\-]?\s*(\d+)"#,
        #"(?i)(\d+)\s*\.?\s*(?:sezon|season|temporada|saison|موسم)"#,
        #"(?i)\bs(\d+)\s*e\d+"#,
        #"(?i)\b(\d+)\s*x\s*\d+\b"#
    ]

    /// For episode links whose text carries no number (".../episode-12/", ".../bolum-3").
    static let episodeInURL: [String] = [
        #"(?i)(?<![a-z])(?:episode|ep|bolum|bölüm|folge|capitulo|hal(?:ka)?|e)[-_/ ]?(\d{1,4})(?:[-_/.?#]|$)"#,
        #"(?i)[-_/](\d{1,4})/?(?:[?#].*)?$"#
    ]

    static func looksLikeEpisode(_ s: String) -> Bool { s.range(of: detect, options: .regularExpression) != nil }

    /// The pattern that finds a number in most of `texts`. `distinct`: episode numbers must differ from item to
    /// item (a trailing "2024" on every row is a year, not an episode); seasons repeat, so they skip that test.
    static func bestRegex(_ patterns: [String], over texts: [String], distinct: Bool) -> String? {
        var best: (pattern: String, hits: Int)?
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            var values: [String] = []
            for t in texts {
                let ns = t as NSString
                if let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)),
                   m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound {
                    values.append(ns.substring(with: m.range(at: 1)))
                }
            }
            guard values.count * 2 >= texts.count else { continue }
            if distinct, Double(Set(values).count) < Double(values.count) * 0.7 { continue }
            if best == nil || values.count > best!.hits { best = (p, values.count) }
        }
        return best?.pattern
    }
}

// MARK: - Scanner (pure)

enum SmartScan {

    // MARK: Entry points

    /// Best rule set for `role` in one response (JSON, HTML, or JSON embedded in a <script>).
    static func propose(role: StepRole, body: String, url: URL, loose: Bool = false) -> ScanProposal? {
        guard role != .helper else { return nil }
        var best: ScanProposal?

        func consider(_ candidate: ScanProposal) {
            guard candidate.isUsable else { return }
            let checked = verified(candidate, body: body, url: url)
            guard accepts(checked, loose: loose), checked.score > 0 else { return }
            if best == nil || checked.score > best!.score { best = checked }
        }

        if looksLikeJSON(body), let root = JSONParse.parse(body) {
            for p in jsonProposals(role: role, root: root, kind: .json, scope: nil, loose: loose) { consider(p) }
        } else if let doc = try? HTMLDoc(html: body, baseURL: url) {
            for p in htmlProposals(role: role, doc: doc, loose: loose) { consider(p) }
            for embedded in embeddedJSON(doc) {
                            // JSON-LD is page metadata (WebPage / ImageObject / BreadcrumbList…): its urls are site pages and images,
                            // never a player list.
                            if role == .streams, embedded.scope.contains("ld+json") { continue }
                            for p in jsonProposals(role: role, root: embedded.root, kind: .scriptJSON, scope: embedded.scope, loose: loose) { consider(p) }
                        }
        }
        if role == .streams, let p = regexStreams(body: body) { consider(p) }
        return best
    }

    /// Media URLs anywhere in the source (scripts, JSON, escaped `\/` or `\u0026`).
    static let mediaRegex = #"https?:[\\/]{2}[^"'\s<>]+?\.(?:m3u8|mp4|mpd)(?:\?[^"'\s<>]*)?"#

    static func regexStreams(body: String) -> ScanProposal? {
        guard body.range(of: mediaRegex, options: .regularExpression) != nil else { return nil }
        var p = ScanProposal(role: .streams)
        p.list = Extractor(kind: .regex, path: mediaRegex)
        p.fields = [ValueRule(name: "url", from: Extractor(kind: .json, path: "$",
                                                           filters: ["replace:\\/=>/", "replace:\\u0026=>&"]))]
        return p
    }

    // MARK: Stream sources (shared with Suggest rules)

    /// iframe selector that skips ads, trackers, social widgets and YouTube trailers.
    static func iframeSelector(_ attr: String) -> String {
        let bad = ["doubleclick", "googlesyndication", "googletagmanager", "facebook.com", "youtube.com", "youtube-nocookie",
                   "disqus", "recaptcha", "twitter.com", "adsterra", "popads"]
        return "iframe[\(attr)]" + bad.map { ":not([\(attr)*=\"\($0)\"])" }.joined()
    }

    static let streamSpecs: [(sel: String, attr: String)] = [
        ("video source[src]", "abs:src"), ("source[src]", "abs:src"), ("video[src]", "abs:src"), ("video[data-src]", "abs:data-src"),
        (iframeSelector("src"), "abs:src"), (iframeSelector("data-src"), "abs:data-src"),
        (iframeSelector("data-lazy-src"), "abs:data-lazy-src"), (iframeSelector("data-litespeed-src"), "abs:data-litespeed-src"),
        ("a[href*=\".m3u8\"]", "abs:href"), ("a[href*=\".mp4\"]", "abs:href"),
        ("meta[property=\"og:video\"]", "content"), ("meta[property=\"og:video:url\"]", "content"),
        ("meta[property=\"og:video:secure_url\"]", "content"), ("meta[itemprop=embedUrl]", "content"),
        ("[data-embed]", "data-embed"), ("[data-url]", "data-url"), ("[data-link]", "data-link"),
        ("[data-video]", "data-video"), ("[data-iframe]", "data-iframe"),
        ("[data-src]:not(img):not(iframe):not(video)", "abs:data-src")
    ]

    /// Quality of a stream element: a label/size attribute ("1080", "720p", "HD"), else the number in its URL.
    static func qualityRule(for el: Element, urlAttr: String) -> ValueRule? {
        func rule(_ attr: String, _ rx: String) -> ValueRule {
            ValueRule(name: "quality", from: Extractor(kind: .css, path: "&", attr: attr, filters: ["regex:\(rx)"]))
        }
        for a in ["data-quality", "data-res", "data-height", "data-size", "data-label", "size", "label", "res", "title"] {
            let v = ((try? el.attr(a)) ?? "").trimmingCharacters(in: .whitespaces)
            if v.isEmpty { continue }
            if v.range(of: #"\d{3,4}\s*p\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return rule(a, "(\\d{3,4})\\s*[pP]") }
            if a != "title", v.range(of: #"^\d{3,4}$"#, options: .regularExpression) != nil,
               v.range(of: #"^(?:19|20)\d{2}$"#, options: .regularExpression) == nil { return rule(a, "(\\d{3,4})") }
            if v.range(of: #"(?i)\b(?:4k|fhd|hd|sd)\b"#, options: .regularExpression) != nil { return rule(a, "(?i)\\b(4k|fhd|hd|sd)\\b") }
        }
        let raw = urlAttr.hasPrefix("abs:") ? String(urlAttr.dropFirst(4)) : urlAttr
        let u = (try? el.attr(raw)) ?? ""
        if u.range(of: #"(\d{3,4})p\b"#, options: .regularExpression) != nil { return rule(urlAttr, "(\\d{3,4})p") }
        return nil
    }

    /// Every (role, request) candidate, best first. The Helper candidate (if any) is appended last.
    static func rank(exchanges: [RecordedExchange], bodies: [String: String]) -> [StepGuess] {
        var all: [StepGuess] = []
        for ex in exchanges {
            guard let body = bodies[ex.id], let url = URL(string: ex.url) else { continue }
            if let m = ex.mimeType?.lowercased(),
               m.hasPrefix("image") || m.hasPrefix("font") || m.hasPrefix("video") || m.hasPrefix("audio")
                || m.contains("css") || m.contains("javascript") { continue }
            for role in [StepRole.search, .catalog, .meta, .streams] {
                guard let weight = roleBias(for: role, ex: ex, url: url, body: body) else { continue }
                var proposal = propose(role: role, body: body, url: url)
                // A show page often has no episode list the strict rules accept (numbered buttons, AJAX lists): retry loosely.
                if role == .meta, proposal?.list == nil,
                   let relaxed = propose(role: .meta, body: body, url: url, loose: true), relaxed.list != nil {
                    proposal = relaxed
                }
                guard let p = proposal else { continue }
                var guess = StepGuess(exchangeID: ex.id, role: role, proposal: p, score: p.score * weight)
                guess.episodesOnly = role == .meta && p.values.isEmpty
                all.append(guess)
            }
        }
        all.sort { $0.score > $1.score }

        // A page whose stream links lead to another recorded page (iframe → embed page) must outrank that
        // embed page, otherwise the addon would be pinned to one fixed embed URL instead of chaining.
        let byID = Dictionary(exchanges.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in all.indices where all[i].role == .streams {
            guard let hop = findHop(for: all[i], exchanges: byID, bodies: bodies),
                  let hopScore = all.first(where: { $0.role == .streams && $0.exchangeID == hop.exchange.id })?.score
            else { continue }
            all[i].score = max(all[i].score, hopScore + 1)
        }
        // A page that lists several servers outranks the same page seen with one server selected.
        for i in all.indices where all[i].role == .streams {
            guard let ex = byID[all[i].exchangeID], let b = bodies[ex.id], let u = URL(string: ex.url),
                  let sv = findServers(body: b, url: u) else { continue }
            all[i].servers = sv
            all[i].score += Double(sv.names.count) * 10
        }
        all.sort { $0.score > $1.score }

        // Helper: an earlier response whose token a later request reuses (CSRF, session, nonce…).
        if let h = guessHelper(exchanges: exchanges, bodies: bodies) { all.append(h) }
        return all
    }

    /// What an automatic scan would pick: one request per role (a request serves one role), Helper first.
    static func pickBest(_ ranked: [StepGuess]) -> [StepGuess] {
        var roles = Set<StepRole>(), used = Set<String>(), out: [StepGuess] = []
        for g in ranked where g.role != .helper && !g.episodesOnly && !roles.contains(g.role) && !used.contains(g.exchangeID) {
            roles.insert(g.role); used.insert(g.exchangeID); out.append(g)
        }
        // The show page has no episodes in its HTML: take the request that carries them (AJAX / JSON).
        if let meta = out.first(where: { $0.role == .meta }), meta.proposal.list == nil,
           let eps = ranked.first(where: { $0.episodesOnly && !used.contains($0.exchangeID) }) {
            out.append(eps)
        }
        if let h = ranked.first(where: { $0.role == .helper }) { out.append(h) }
        let order: [StepRole] = [.helper, .search, .catalog, .meta, .streams]
        return out.enumerated().sorted { a, b in
            let ra = order.firstIndex(of: a.element.role) ?? 9, rb = order.firstIndex(of: b.element.role) ?? 9
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map { $0.element }
    }

    /// Which recorded requests are the helper / search / catalog / meta / streams steps (one per role).
    static func guess(exchanges: [RecordedExchange], bodies: [String: String]) -> [StepGuess] {
        pickBest(rank(exchanges: exchanges, bodies: bodies))
    }

    /// Runs a proposal against a response (what the recipe would extract).
    static func extract(_ p: ScanProposal, body: String, url: URL) -> (values: [String: String], items: [[String: String]]) {
        let doc = ResponseDoc(ResolvedResponse(status: 200, url: url, headers: [:], body: Data(body.utf8)))
        var values: [String: String] = [:]
        for r in p.values {
            if let v = try? Extraction.value(of: r, in: .response(doc)), !v.isEmpty { values[r.name] = v }
        }
        var items: [[String: String]] = []
        if let list = p.list, let res = try? Extraction.items(ItemsRule(list: list, fields: p.fields), response: doc) {
            items = res.items
        }
        return (values, items)
    }

    // MARK: Request heuristics

    private static let searchKeys: Set<String> = ["q", "s", "query", "search", "keyword", "keywords", "term", "text", "k"]

    private static func roleBias(for role: StepRole, ex: RecordedExchange, url: URL, body: String) -> Double? {
        let path = url.path.lowercased()
        let depth = url.pathComponents.filter { $0 != "/" }.count
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let isSearch = q.contains { searchKeys.contains($0.name.lowercased()) } || path.contains("search") || path.contains("/ara")
        switch role {
        case .search:  return isSearch ? 1 : nil
        case .catalog: return isSearch ? nil : 1.0 / (1.0 + 0.6 * Double(depth))
        case .meta:    return (isSearch || depth == 0) ? nil : 1
        case .streams:
            let lower = body.lowercased()
            let hint = lower.contains("m3u8") || lower.contains("mp4") || lower.contains(".mpd") || lower.contains("<iframe")
                || lower.contains("\"sources\"") || lower.contains("<source") || lower.contains("data-embed")
            guard hint else { return nil }
            return ex.kind == "document" ? 1 : 1.5
        case .helper:  return nil
        }
    }

    // MARK: Helper (tokens that a LATER request reuses)

    fileprivate static func requestTexts(_ ex: RecordedExchange) -> [String] {
        let headers = ex.effectiveHeaders.filter { $0.key.lowercased() != "cookie" }.map(\.value)
        return [ex.url, ex.requestBody ?? ""] + headers
    }

    /// The earliest response that holds the most token-like values which a later request sends back.
    /// Only values that really appear in a later request are kept, so the chain is proven, not guessed.
    static func guessHelper(exchanges: [RecordedExchange], bodies: [String: String]) -> StepGuess? {
        let sorted = exchanges.sorted { $0.started < $1.started }
        var best: StepGuess?
        var examined = 0

        for (i, ex) in sorted.enumerated() where i < sorted.count - 1 {
            guard examined < 40, let body = bodies[ex.id], body.count < 1_500_000, let url = URL(string: ex.url) else { continue }
            if let m = ex.mimeType?.lowercased(),
               m.hasPrefix("image") || m.hasPrefix("font") || m.hasPrefix("video") || m.hasPrefix("audio")
                || m.contains("css") || m.contains("javascript") { continue }
            examined += 1

            let later = sorted[(i + 1)...].flatMap { requestTexts($0) }
            let doc = ResponseDoc(ResolvedResponse(status: 200, url: url, headers: [:], body: Data(body.utf8)))

            var rules: [ValueRule] = []
            var names = Set<String>()
            for suggestion in ExtractionSuggester.suggest(role: .helper, body: body, rendered: nil, url: url) {
                for rule in suggestion.values where names.insert(rule.name).inserted {
                    guard let v = try? Extraction.value(of: rule, in: .response(doc)), v.count >= 6 else { continue }
                    let encoded = v.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? v
                    if later.contains(where: { $0.contains(v) || $0.contains(encoded) }) { rules.append(rule) }
                }
            }
            guard !rules.isEmpty else { continue }

            var p = ScanProposal(role: .helper)
            p.values = rules
            p.score = Double(rules.count) * 10
            if best == nil || p.score > best!.score {
                best = StepGuess(exchangeID: ex.id, role: .helper, proposal: p, score: p.score)
            }
        }
        return best
    }

    // MARK: Multi-hop streams (page → embed page → media)

    struct Hop {
        var exchange: RecordedExchange
        var proposal: ScanProposal
    }

    /// The streams page lists embed / iframe links instead of media, and another RECORDED request is one of
    /// those links and does expose media (`<source>`, `.m3u8`, `.mp4`, JSON `sources`).
    static func findHop(for streams: StepGuess, exchanges: [String: RecordedExchange], bodies: [String: String]) -> Hop? {
        guard streams.role == .streams, let src = exchanges[streams.exchangeID],
              let srcURL = URL(string: src.url), let body = bodies[streams.exchangeID] else { return nil }
        let urls = extract(streams.proposal, body: body, url: srcURL).items.compactMap { $0["url"] }
        guard !urls.isEmpty else { return nil }

        // Already direct media? Then there is nothing to chain.
        let direct = urls.filter { u in
            let l = u.lowercased()
            return l.contains(".m3u8") || l.contains(".mp4") || l.contains(".mpd")
        }
        guard direct.count * 2 < urls.count else { return nil }

        func key(_ s: String) -> String? {
            let t = s.hasPrefix("//") ? (srcURL.scheme ?? "https") + ":" + s : s
            guard let u = URL(string: t, relativeTo: srcURL)?.absoluteURL,
                  var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return nil }
            c.fragment = nil
            c.scheme = c.scheme?.lowercased()
            c.host = c.host?.lowercased()
            if c.path.count > 1, c.path.hasSuffix("/") { c.path.removeLast() }
            return c.string
        }
        let wanted = Set(urls.compactMap(key))

        var best: Hop?
        var bestScore = 0.0
        for ex in exchanges.values.sorted(by: { $0.started < $1.started }) where ex.id != streams.exchangeID {
            guard let k = key(ex.url), wanted.contains(k), let b = bodies[ex.id], let u = URL(string: ex.url),
                  let p = propose(role: .streams, body: b, url: u), p.score > bestScore else { continue }
            best = Hop(exchange: ex, proposal: p)
            bestScore = p.score
        }
        return best
    }

    // MARK: Verification & scoring

    private static func accepts(_ p: ScanProposal, loose: Bool = false) -> Bool {
        let names = Set(p.fields.map(\.name))
        switch p.role {
        case .search, .catalog: return p.list != nil && names.contains("name") && (names.contains("id") || names.contains("url"))
        case .meta:             return p.values.contains { $0.name == "name" } || (loose && p.list != nil && !p.fields.isEmpty)
        case .streams:          return p.list != nil && names.contains("url")
        case .helper:           return false
        }
    }

    /// Drops rules that match nothing, marks id/url/name required when (almost) always present, scores.
    private static func verified(_ proposal: ScanProposal, body: String, url: URL) -> ScanProposal {
        var p = proposal
        let doc = ResponseDoc(ResolvedResponse(status: 200, url: url, headers: [:], body: Data(body.utf8)))

        p.values = p.values.filter { r in
            if let v = try? Extraction.value(of: r, in: .response(doc)) { return !v.isEmpty }
            return false
        }

        p.itemCount = 0
        if let list = p.list {
            let probe = ItemsRule(list: list, fields: p.fields.map { var r = $0; r.required = nil; return r })
            if let res = try? Extraction.items(probe, response: doc), !res.items.isEmpty {
                p.itemCount = res.items.count
                let n = Double(res.items.count)
                p.fields = p.fields.compactMap { f in
                    let fill = Double(res.items.filter { $0[f.name] != nil }.count) / n
                    guard fill > 0 else { return nil }
                    var r = f
                    if ["id", "url", "name"].contains(f.name), fill >= 0.9 { r.required = true }
                    return r
                }
            } else {
                p.list = nil
                p.fields = []
            }
        }

        let names = Set(p.fields.map(\.name))
        switch p.role {
        case .search, .catalog:
            p.score = p.itemCount < 2 ? 0 : Double(min(p.itemCount, 60)) * (1 + (names.contains("poster") ? 2 : 0) + (names.contains("year") ? 1 : 0))
        case .meta:
            p.score = Double(p.values.count) * 10 + Double(min(p.itemCount, 200)) * 2
        case .streams:
            p.score = Double(min(p.itemCount, 20)) * 5 + (names.contains("quality") ? 5 : 0)
        case .helper:
            p.score = 0
        }
        return p
    }

    // MARK: JSON

    private struct ArrayCandidate { var route: [JSONPathBuilder.Route]; var elements: [[String: Any]] }
    private struct Leaf { var route: [JSONPathBuilder.Route]; var key: String; var value: String; var depth: Int }

    static func looksLikeJSON(_ text: String) -> Bool {
        guard let first = text.drop(while: { $0.isWhitespace }).first, first == "{" || first == "[" else { return false }
        return JSONParse.parse(text) != nil
    }

    /// Arrays of objects reachable through objects only (so their path is a plain `$.a.b`).
    private static func arrays(in root: Any) -> [ArrayCandidate] {
        var out: [ArrayCandidate] = []
        func walk(_ node: Any, _ route: [JSONPathBuilder.Route], _ depth: Int) {
            guard depth < 8 else { return }
            if let d = node as? [String: Any] {
                for k in d.keys.sorted() { if let c = d[k] { walk(c, route + [.key(k)], depth + 1) } }
            } else if let a = node as? [Any] {
                let dicts = a.compactMap { $0 as? [String: Any] }
                if !dicts.isEmpty, dicts.count == a.count { out.append(ArrayCandidate(route: route, elements: dicts)) }
            }
        }
        walk(root, [], 0)
        return out
    }

    private static func leaves(in node: Any, route: [JSONPathBuilder.Route] = [], depth: Int = 0, maxDepth: Int = 3) -> [Leaf] {
        guard depth < maxDepth, let d = node as? [String: Any] else { return [] }
        var out: [Leaf] = []
        for k in d.keys.sorted() {
            guard let v = d[k] else { continue }
            if v is [String: Any] {
                out += leaves(in: v, route: route + [.key(k)], depth: depth + 1, maxDepth: maxDepth)
            } else if v is [Any] || v is NSNull {
                continue
            } else if let s = JSONValue.string(v), !s.isEmpty {
                out.append(Leaf(route: route + [.key(k)], key: k, value: s, depth: depth + 1))
            }
        }
        return out
    }

    private static func looksURLish(_ v: String) -> Bool {
        v.hasPrefix("http") || v.hasPrefix("/") || (v.contains("/") && v.contains("."))
    }

    private static let fieldOrder = ["id", "url", "name", "title", "poster", "background", "year", "releaseInfo",
                                     "description", "genres", "season", "episode", "quality"]

    private static func jsonFields(leaves: [Leaf], allowed: Set<String>, rename: [String: String] = [:],
                                   kind: ExtractorKind = .json, scope: String? = nil) -> [ValueRule] {
        var chosen: [String: (rule: ValueRule, depth: Int, exact: Bool)] = [:]
        for leaf in leaves {
            guard let name = FieldNaming.suggest(fromKey: leaf.key), allowed.contains(name) else { continue }
            let v = leaf.value
            switch name {
            case "url", "poster", "background": guard looksURLish(v) else { continue }
            case "year":                         guard v.range(of: #"(?:19|20)\d{2}"#, options: .regularExpression) != nil else { continue }
            case "season", "episode":            guard Int(v) != nil else { continue }
            default: break
            }
            var filters: [String]?
            switch name {
            case "url", "poster", "background": if !v.hasPrefix("http") { filters = ["absurl"] }
            case "id":                           if v.hasPrefix("/") { filters = ["absurl"] }
            case "year":                         filters = ["regex:((?:19|20)\\d{2})"]
            default: break
            }
            let exact = leaf.key.lowercased() == name
            if let cur = chosen[name] {
                let better = (exact && !cur.exact) || (exact == cur.exact && leaf.depth < cur.depth)
                if !better { continue }
            }
            let rule = ValueRule(name: rename[name] ?? name,
                                 from: Extractor(kind: kind, path: JSONPathBuilder.path(for: leaf.route), filters: filters, scope: scope))
            chosen[name] = (rule, leaf.depth, exact)
        }
        return chosen.values.map { $0.rule }.sorted {
            (fieldOrder.firstIndex(of: $0.name) ?? 99) < (fieldOrder.firstIndex(of: $1.name) ?? 99)
        }
    }

    private static func itemFields(role: StepRole, item: [String: Any]) -> [ValueRule] {
        let l = leaves(in: item)
        switch role {
        case .search, .catalog:
            var f = jsonFields(leaves: l, allowed: ["id", "name", "poster", "year", "url"])
            if f.contains(where: { $0.name == "id" }) { f.removeAll { $0.name == "url" } }
            return f
        case .meta:
            return jsonFields(leaves: l, allowed: ["season", "episode", "name", "url", "id"], rename: ["name": "title"])
        case .streams:
            return jsonFields(leaves: l, allowed: ["url", "quality", "name"])
        case .helper:
            return []
        }
    }

    private static func jsonProposals(role: StepRole, root: Any, kind: ExtractorKind, scope: String?, loose: Bool = false) -> [ScanProposal] {
        let cands = arrays(in: root).sorted { $0.elements.count > $1.elements.count }
        func listExtractor(_ c: ArrayCandidate) -> Extractor {
            Extractor(kind: kind, path: JSONPathBuilder.path(for: c.route), scope: scope)
        }

        if role == .meta {
            var p = ScanProposal(role: .meta)
            p.values = jsonMetaValues(root: root, kind: kind, scope: scope)
            for c in cands.prefix(6) {
                let f = itemFields(role: .meta, item: c.elements[0])
                let names = Set(f.map(\.name))
                guard names.contains("url") || names.contains("id"), names.contains("episode") || names.contains("season") || (names.contains("title") && !p.values.isEmpty) else { continue }
                p.list = listExtractor(c)
                p.fields = f
                break
            }
            return (p.values.isEmpty && !(loose && p.list != nil)) ? [] : [p]
        }

        return cands.prefix(6).map { c -> ScanProposal in
            var p = ScanProposal(role: role)
            p.list = listExtractor(c)
            p.fields = itemFields(role: role, item: c.elements[0])
            return p
        }
    }

    private static func jsonMetaValues(root: Any, kind: ExtractorKind, scope: String?) -> [ValueRule] {
        var dicts: [(route: [JSONPathBuilder.Route], dict: [String: Any])] = []
        func walk(_ n: Any, _ r: [JSONPathBuilder.Route], _ d: Int) {
            guard d <= 2, let dict = n as? [String: Any] else { return }
            dicts.append((r, dict))
            for k in dict.keys.sorted() { if let c = dict[k] { walk(c, r + [.key(k)], d + 1) } }
        }
        walk(root, [], 0)

        var best: [ValueRule] = []
        for (route, dict) in dicts {
            var rules = jsonFields(leaves: leaves(in: dict, route: route, depth: 0, maxDepth: 1),
                                   allowed: ["name", "poster", "background", "description", "year", "genres"],
                                   rename: ["year": "releaseInfo"], kind: kind, scope: scope)
            if !rules.contains(where: { $0.name == "genres" }) {
                for k in dict.keys.sorted() where FieldNaming.suggest(fromKey: k) == "genres" {
                    guard let arr = dict[k] as? [Any], !arr.isEmpty else { continue }
                    var path = JSONPathBuilder.path(for: route + [.key(k)])
                    if let first = arr.first as? [String: Any] {
                        guard let nk = ["name", "title", "label"].first(where: { first[$0] != nil }) else { continue }
                        path += "[*].\(nk)"
                    }
                    rules.append(ValueRule(name: "genres", from: Extractor(kind: kind, path: path, scope: scope), join: ","))
                    break
                }
            }
            if rules.contains(where: { $0.name == "name" }), rules.count > best.count { best = rules }
        }
        return best
    }

    /// JSON documents inside <script id=…> / <script type="…json">, with a selector that finds them again.
    private static func embeddedJSON(_ doc: HTMLDoc) -> [(scope: String, root: Any)] {
        var out: [(scope: String, root: Any)] = []
        var seen = Set<String>()
        for el in (try? doc.select("script")) ?? [] {
            let type = ((try? el.attr("type")) ?? "").lowercased()
            let id = el.id()
            let stableID = SelectorGenerator.isStableID(id)
            guard type.contains("json") || stableID else { continue }
            let text = HTMLReader.scriptText(el)
            guard text.count > 20, text.count < 2_000_000, let root = JSONParse.parse(text),
                  root is [String: Any] || root is [Any] else { continue }
            let scope = stableID ? "script#\(id)" : "script[type=\"\(type)\"]"
            if seen.insert(scope).inserted { out.append((scope: scope, root: root)) }
            if out.count >= 6 { break }
        }
        return out
    }

    // MARK: HTML

    private struct RepeatGroup { var items: [Element]; var prelim: Double }

    private static let skipTags: Set<String> = ["script", "style", "option", "br", "i", "span", "b", "em", "strong",
                                                "svg", "path", "source", "meta", "link", "td", "th"]

    private static let episodeRx = #"(?i)(episode|bölüm|bolum|sezon|season|\bs\d+\s*[ex]\d+|\bep\.?\s*\d+)"#

    private static func htmlProposals(role: StepRole, doc: HTMLDoc, loose: Bool = false) -> [ScanProposal] {
        switch role {
        case .search, .catalog:
            return groups(in: doc, minCount: role == .search ? 2 : 3).prefix(5).compactMap { g -> ScanProposal? in
                guard let list = listExtractor(for: g.items) else { return nil }
                var p = ScanProposal(role: role)
                p.list = list
                p.fields = catalogFields(item: g.items[0], items: g.items)
                return p
            }

        case .meta:
            var p = ScanProposal(role: .meta)
            p.values = htmlMetaValues(doc: doc)
            // Related / "latest episodes" blocks look exactly like an episode list but never mention THIS page's title.
            let titleTokens = BlockPicker.tokens(fromTitle: ExtractionSuggester.pageTitle(html: doc))
            func mentionsTitle(_ g: RepeatGroup) -> Bool {
                titleTokens.isEmpty || BlockPicker.relevance(g.items.prefix(40).map { ((try? $0.text()) ?? "") }, tokens: titleTokens) >= 0.2
            }
            var episodeGroups = groups(in: doc, minCount: 3).filter { episodeLike($0.items) && mentionsTitle($0) }
            // Numbered buttons ("1 2 3…"), lists in a sidebar / tab, links whose only evidence is the URL.
            if episodeGroups.isEmpty, loose { episodeGroups = looseEpisodeGroups(in: doc).filter(mentionsTitle) }
            if let g = episodeGroups.first {
                // Seasons are often one container each: merge the groups that look identical, but only when the
                // items say which season they belong to (else episode numbers would collide).
                let sig = signature(g.items[0])
                let siblings = episodeGroups.dropFirst().filter { signature($0.items[0]) == sig && $0.items[0].parent() !== g.items[0].parent() }
                var sample = Array(g.items.prefix(8))
                var fields = episodeFields(item: g.items[0], items: g.items)
                if !siblings.isEmpty {
                    let all = g.items + siblings.flatMap { $0.items }
                    let merged = episodeFields(item: g.items[0], items: all)
                    if merged.contains(where: { $0.name == "season" }) {
                        fields = merged
                        sample = Array(g.items.prefix(3)) + siblings.prefix(3).flatMap { Array($0.items.prefix(3)) }
                    }
                }
                if let list = listExtractor(for: sample) {
                    p.list = list
                    p.fields = fields
                }
            }
            return (p.values.isEmpty && !(loose && p.list != nil)) ? [] : [p]

        case .streams:
            var out: [ScanProposal] = []
            for (sel, attr) in streamSpecs {
                guard let els = try? doc.select(sel), let first = els.first else { continue }
                var p = ScanProposal(role: .streams)
                p.list = Extractor(kind: .css, path: sel, fingerprint: ElementFingerprint(first))
                p.fields = [ValueRule(name: "url", from: Extractor(kind: .css, path: "&", attr: attr))]
                if let q = qualityRule(for: first, urlAttr: attr) { p.fields.append(q) }
                out.append(p)
            }
            out += attributeStreams(in: doc)
            // VideoObject JSON-LD: contentUrl / embedUrl.
            for key in ["contentUrl", "embedUrl"] {
                var p = ScanProposal(role: .streams)
                p.list = Extractor(kind: .scriptJSON, path: "$..\(key)", scope: "script[type=\"application/ld+json\"]")
                p.fields = [ValueRule(name: "url", from: Extractor(kind: .json, path: "$"))]
                out.append(p)
            }
            return out

        case .helper:
            return []
        }
    }

    /// Links that point back to the same page with another query (`…/?serv=1` … `?serv=6`).
    static func findServers(body: String, url: URL) -> ServerList? {
        guard let doc = try? HTMLDoc(html: body, baseURL: url), let all = try? doc.select("body *") else { return nil }
        func key(_ u: URL) -> String {
            var p = u.path
            while p.count > 1, p.hasSuffix("/") { p.removeLast() }
            return "\(u.host?.lowercased() ?? "")\(p)"
        }
        let pageKey = key(url)
        let response = ResponseDoc(ResolvedResponse(status: 200, url: url, headers: [:], body: Data(body.utf8)))

        var best: ServerList?
        for parent in all.prefix(20_000) {
            var buckets: [String: [Element]] = [:]
            for kid in parent.children().array() where !skipTags.contains(kid.tagName()) {
                buckets[kid.tagName() + "." + SelectorGenerator.stableClasses(kid).sorted().joined(separator: "."), default: []].append(kid)
            }
            for (_, els) in buckets where (2...20).contains(els.count) {
                let urls = els.compactMap { el in primaryLink(el).flatMap { try? $0.absUrl("href") }.flatMap { URL(string: $0) } }
                guard urls.count == els.count, urls.allSatisfy({ key($0) == pageKey }),
                      Set(urls.map(\.absoluteString)).count == urls.count,
                      let list = listExtractor(for: els), let link = primaryLink(els[0]) else { continue }

                var fields = [cssRule("url", link, in: els[0], attr: "abs:href")]
                fields[0].required = true
                if let n = nameSource(in: els[0], link: link) { fields.append(cssRule("title", n.el, in: els[0], attr: n.attr)) }
                let rule = ItemsRule(list: list, fields: fields, unique: "url")
                guard let result = try? Extraction.items(rule, response: response),
                      result.items.count == els.count, result.items.count > (best?.names.count ?? 1) else { continue }
                best = ServerList(list: list, fields: fields,
                                  names: result.items.enumerated().map { $0.element["title"] ?? "Server \($0.offset + 1)" })
            }
        }
        return best
    }

    /// Several servers means several embed hosts: a CSS rule built for one of them won't fit the others,
    /// but a scan of the page source for media URLs does.
    static func universalHop(_ hop: Hop, body: String, url: URL) -> ScanProposal {
        guard var p = regexStreams(body: body), extract(p, body: body, url: url).items.count > 0 else { return hop.proposal }
        p.fields = p.fields.map { var r = $0; r.required = true; return r }
        p.itemCount = 1
        return p
    }

    /// Player buttons / tabs / <option>s: repeating siblings whose attribute (data-embed, data-id-url, value…)
    /// holds a different absolute URL each. One proposal per such group, so "6 players" = 6 items.
    static func attributeStreams(in doc: HTMLDoc) -> [ScanProposal] {
        guard let all = try? doc.select("body *") else { return [] }
        let skipAttrs: Set<String> = ["href", "src", "srcset", "class", "id", "style", "alt", "title", "rel", "target", "type", "name"]
        let imageExt = [".jpg", ".jpeg", ".png", ".webp", ".gif", ".avif", ".svg", ".css", ".js", ".ico"]
        var out: [ScanProposal] = []
        var seen = Set<String>()

        for parent in all.prefix(20_000) {
            var buckets: [String: [Element]] = [:]
            for kid in parent.children().array() where !["script", "style", "br", "img", "link", "meta"].contains(kid.tagName()) {
                buckets[kid.tagName() + "." + SelectorGenerator.stableClasses(kid).sorted().joined(separator: "."), default: []].append(kid)
            }
            for (_, els) in buckets where (2...40).contains(els.count) {
                let sample = Array(els.prefix(12))
                guard let first = sample.first, let names = first.getAttributes()?.asList().map({ $0.getKey() }) else { continue }
                for attr in names where !skipAttrs.contains(attr.lowercased()) {
                    let values = sample.map { ((try? $0.attr(attr)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
                    guard values.allSatisfy({ v in (v.hasPrefix("http") || v.hasPrefix("//")) && !imageExt.contains(where: { ext in v.lowercased().contains(ext) }) }),
                          Set(values).count * 10 >= values.count * 8,
                          let sel = SelectorGenerator.listSelector(for: els), sel.coversAll,
                          seen.insert(sel.selector + "@" + attr).inserted else { continue }
                    var p = ScanProposal(role: .streams)
                    p.list = Extractor(kind: .css, path: sel.selector, fingerprint: ElementFingerprint(first))
                    p.fields = [ValueRule(name: "url", from: Extractor(kind: .css, path: "&", attr: attr, filters: ["absurl"]))]
                    let labels = sample.map { text($0) }
                    if labels.allSatisfy({ (1...30).contains($0.count) }), Set(labels).count * 10 >= labels.count * 8 {
                        p.fields.append(ValueRule(name: "title", from: Extractor(kind: .css, path: "&")))
                    }
                    out.append(p)
                }
            }
        }
        return out
    }

    // Repeating siblings

    private static func groups(in doc: HTMLDoc, minCount: Int) -> [RepeatGroup] {
        guard let all = try? doc.select("body, body *") else { return [] }
        var out: [RepeatGroup] = []
        for parent in all {
            var buckets: [String: [Element]] = [:]
            for child in parent.children().array() {
                let tag = child.tagName()
                if skipTags.contains(tag) { continue }
                let sig = tag + "." + SelectorGenerator.stableClasses(child).sorted().joined(separator: ".")
                buckets[sig, default: []].append(child)
            }
            for (_, items) in buckets where items.count >= minCount {
                if inChrome(items[0]) { continue }
                let f = features(items)
                // Cards link to different pages of the same kind; a row of identical links is a menu or a pager.
                guard f.link >= 0.7, f.uniq >= 0.8, f.img > 0.3 || f.text > 0.7 else { continue }
                out.append(RepeatGroup(items: items, prelim: Double(min(items.count, 60)) * (1 + 2 * f.link + 2 * f.img + f.head) * (0.5 + 0.5 * f.shape)))
            }
        }
        return out.sorted { $0.prelim > $1.prelim }
    }

    private static func inChrome(_ el: Element, allowSidebar: Bool = false) -> Bool {
        var cur: Element? = el
        let tags = allowSidebar ? ["nav", "header", "footer"] : ["nav", "header", "footer", "aside"]
        var bad = ["menu", "navbar", "footer", "breadcrumb", "pagination", "pager", "page-numbers", "paging"]
        if !allowSidebar { bad.append("sidebar") }
        while let c = cur, c.tagName() != "body" {
            if tags.contains(c.tagName()) { return true }
            let tokens = (((try? c.className()) ?? "") + " " + c.id()).lowercased()
            if bad.contains(where: { tokens.contains($0) }) { return true }
            cur = c.parent()
        }
        return false
    }

    /// Relaxed episode-list finder. Still needs 3+ look-alike siblings that link to DIFFERENT pages of ONE shape,
    /// but accepts numeric buttons, sidebars, and rows whose only evidence is an "episode-12" style URL.
    private static func looseEpisodeGroups(in doc: HTMLDoc) -> [RepeatGroup] {
        guard let all = try? doc.select("body, body *") else { return [] }
        let skip: Set<String> = ["script", "style", "option", "br", "img", "svg", "path", "source", "meta", "link", "input", "td", "th"]
        var out: [RepeatGroup] = []
        for parent in all.prefix(20_000) {
            var buckets: [String: [Element]] = [:]
            for child in parent.children().array() where !skip.contains(child.tagName()) {
                buckets[signature(child), default: []].append(child)
            }
            for (_, items) in buckets where items.count >= 3 {
                if inChrome(items[0], allowSidebar: true) { continue }
                let f = features(items)
                guard f.link >= 0.8, f.uniq >= 0.9, f.shape >= 0.8 else { continue }
                let sample = Array(items.prefix(10))
                var wording = 0.0, numeric = 0.0, inURL = 0.0
                for el in sample {
                    let href = primaryLink(el).flatMap { try? $0.attr("href") } ?? ""
                    let t = text(el)
                    if EpisodePatterns.looksLikeEpisode(t + " " + href) { wording += 1 }
                    if (1...4).contains(t.count), t.allSatisfy({ $0.isNumber }) { numeric += 1 }
                    if href.range(of: EpisodePatterns.episodeInURL[0], options: .regularExpression) != nil { inURL += 1 }
                }
                let evidence = max(wording, numeric, inURL) / Double(sample.count)
                guard evidence >= 0.6 else { continue }
                out.append(RepeatGroup(items: items, prelim: Double(min(items.count, 200)) * (1 + evidence)))
            }
        }
        return out.sorted { $0.prelim > $1.prelim }
    }

    private static func features(_ items: [Element]) -> (link: Double, img: Double, head: Double, text: Double, uniq: Double, shape: Double) {
        let sample = Array(items.prefix(10))
        let n = Double(sample.count)
        var l = 0.0, i = 0.0, h = 0.0, t = 0.0
        var hrefs: [String] = []
        for el in sample {
            if let a = primaryLink(el) { l += 1; hrefs.append((try? a.attr("href")) ?? "") }
            if el.tagName() == "img" || (try? el.select("img"))?.array().isEmpty == false { i += 1 }
            if (try? el.select("h1,h2,h3,h4,h5,h6,[class*=title]"))?.array().isEmpty == false { h += 1 }
            if text(el).count >= 2 { t += 1 }
        }
        let uniq = hrefs.isEmpty ? 0 : Double(Set(hrefs).count) / Double(hrefs.count)
        var depths: [Int: Int] = [:]
        for href in hrefs { depths[href.split(separator: "/").count, default: 0] += 1 }
        let shape = hrefs.isEmpty ? 0 : Double(depths.values.max() ?? 0) / Double(hrefs.count)
        return (l / n, i / n, h / n, t / n, uniq, shape)
    }

    private static func signature(_ el: Element) -> String {
        el.tagName() + "." + SelectorGenerator.stableClasses(el).sorted().joined(separator: ".")
    }

    private static func listExtractor(for items: [Element]) -> Extractor? {
        guard let sel = SelectorGenerator.listSelector(for: Array(items.prefix(8))), sel.coversAll else { return nil }
        return Extractor(kind: .css, path: sel.selector, fingerprint: ElementFingerprint(items[0]))
    }

    private static func episodeLike(_ items: [Element]) -> Bool {
        let sample = Array(items.prefix(10))
        let hits = sample.filter { el in
            let href = primaryLink(el).flatMap { try? $0.attr("href") } ?? ""
            return EpisodePatterns.looksLikeEpisode(text(el) + " " + href)
        }
        return Double(hits.count) / Double(max(1, sample.count)) >= 0.6
    }

    // Item fields

    private static func text(_ e: Element) -> String {
        ((try? e.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func primaryLink(_ item: Element) -> Element? {
        func ok(_ e: Element) -> Bool {
            let h = ((try? e.attr("href")) ?? "").trimmingCharacters(in: .whitespaces)
            return !h.isEmpty && !h.hasPrefix("#") && !h.lowercased().hasPrefix("javascript")
        }
        if item.tagName() == "a", ok(item) { return item }
        return ((try? item.select("a[href]"))?.array() ?? []).first(where: ok)
    }

    private static func cssRule(_ name: String, _ el: Element, in item: Element,
                                attr: String? = nil, filters: [String]? = nil) -> ValueRule {
        ValueRule(name: name, from: Extractor(kind: .css, path: SelectorGenerator.relativeSelector(for: el, within: item),
                                              attr: attr, filters: filters, fingerprint: ElementFingerprint(el)))
    }

    private static func nameSource(in item: Element, link: Element?) -> (el: Element, attr: String?)? {
        func fits(_ e: Element) -> Bool { let t = text(e); return (2...150).contains(t.count) && !isGenericLabel(t) }
        for sel in ["h1", "h2", "h3", "h4", "h5", "h6", "[itemprop=name]", "[class*=title]", "[class*=name]"] {
            if let el = ((try? item.select(sel))?.array() ?? []).first(where: fits) { return (el, nil) }
        }
        if let a = link, let t = try? a.attr("title"), !t.isEmpty, !isGenericLabel(t) { return (a, "title") }
        if let img = ((try? item.select("img[alt]"))?.array() ?? []).first(where: { e in
            let alt = (try? e.attr("alt")) ?? ""
            return !alt.isEmpty && !isGenericLabel(alt)
        }) { return (img, "alt") }
        if let a = link, fits(a) { return (a, nil) }
        if fits(item) { return (item, nil) }
        return nil
    }

    /// Button / link wording that is never a title ("Watch", "Read more", a bare number…).
    static func isGenericLabel(_ raw: String) -> Bool {
        let t = raw.lowercased().trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet.punctuationCharacters))
        if t.isEmpty || t.allSatisfy({ $0.isNumber }) { return true }
        let generic: Set<String> = ["watch", "watch now", "play", "play now", "more", "read more", "details", "view", "view all", "see all",
                                    "click here", "next", "prev", "previous", "download", "hd", "new", "trailer", "izle", "şimdi izle",
                                    "detay", "devamı", "شاهد", "شاهد الآن", "مشاهدة", "المزيد", "تفاصيل", "جديد", "ver", "ver ahora", "voir", "смотреть"]
        return generic.contains(t)
    }

    private static func catalogFields(item: Element, items: [Element]) -> [ValueRule] {
        var rules: [ValueRule] = []
        let link = primaryLink(item)
        if let a = link { rules.append(cssRule("id", a, in: item, attr: "abs:href")) }
        if let n = nameSource(in: item, link: link) { rules.append(cssRule("name", n.el, in: item, attr: n.attr)) }
        if let poster = posterRule(in: item) { rules.append(poster) }
        let yearRx = #"^\(?(?:19|20)\d{2}\)?$"#
        if let y = ((try? item.select("*"))?.array() ?? []).first(where: { $0.ownText().trimmingCharacters(in: .whitespaces).range(of: yearRx, options: .regularExpression) != nil }) {
            rules.append(cssRule("year", y, in: item, filters: ["regex:((?:19|20)\\d{2})"]))
        } else if items.prefix(10).filter({ text($0).range(of: #"(?<!\d)(?:19|20)\d{2}(?!\d)"#, options: .regularExpression) != nil }).count * 2 >= min(items.count, 10) {
            // No element holds the year alone, but most cards mention one in their text.
            rules.append(ValueRule(name: "year", from: Extractor(kind: .css, path: "&", filters: ["regex:((?:19|20)\\d{2})"])))
        }
        return rules
    }

    /// The card's poster: the first real image (lazy-load attributes first, no icons / placeholders / data: URIs),
    /// else a CSS `background-image: url(...)`.
    static func posterRule(in item: Element) -> ValueRule? {
        let imgs = (item.tagName() == "img" ? [item] : []) + ((try? item.select("img"))?.array() ?? [])
        let junk = ["logo", "icon", "avatar", "flag", "sprite", "blank", "placeholder", "spacer", "pixel"]
        for img in imgs {
            let attr = SelectorGenerator.suggestedAttr(for: img) ?? "abs:src"
            let value = ((try? img.attr(attr.hasPrefix("abs:") ? String(attr.dropFirst(4)) : attr)) ?? "").lowercased()
            if value.isEmpty || value.hasPrefix("data:") || junk.contains(where: { value.contains($0) }) { continue }
            return cssRule("poster", img, in: item, attr: attr)
        }
        if let bg = ((try? item.select("[style*=background]"))?.array() ?? []).first(where: { ((try? $0.attr("style")) ?? "").contains("url(") }) {
            return cssRule("poster", bg, in: item, attr: "style", filters: ["regex:url\\(['\"]?([^'\")]+)['\"]?\\)", "absurl"])
        }
        return nil
    }

    static func episodeFields(item: Element, items: [Element]) -> [ValueRule] {
        var rules: [ValueRule] = []
        let link = primaryLink(item)
        if let a = link { rules.append(cssRule("url", a, in: item, attr: "abs:href")) }
        if let n = nameSource(in: item, link: link) { rules.append(cssRule("title", n.el, in: item, attr: n.attr)) }

        let texts = items.prefix(10).map { text($0) }
        if let rx = EpisodePatterns.bestRegex(EpisodePatterns.episodeNumber, over: texts, distinct: true) {
            rules.append(ValueRule(name: "episode", from: Extractor(kind: .css, path: "&", filters: ["regex:\(rx)"])))
        } else if let a = link {
            // The text has no number: try the link (".../episode-12/").
            let hrefs = items.prefix(10).map { primaryLink($0).flatMap { try? $0.attr("href") } ?? "" }
            if let rx = EpisodePatterns.bestRegex(EpisodePatterns.episodeInURL, over: hrefs, distinct: true) {
                rules.append(cssRule("episode", a, in: item, attr: "href", filters: ["regex:\(rx)"]))
            }
        }
        if let chain = EpisodePatterns.arabicSeasonFilters(over: texts) {
            rules.append(ValueRule(name: "season", from: Extractor(kind: .css, path: "&", filters: chain)))
        } else if let rx = EpisodePatterns.bestRegex(EpisodePatterns.seasonNumber, over: texts, distinct: false) {
            rules.append(ValueRule(name: "season", from: Extractor(kind: .css, path: "&", filters: ["regex:\(rx)"])))
        }
        return rules
    }

    // Single values (meta page)

    private static func htmlMetaValues(doc: HTMLDoc) -> [ValueRule] {
        var rules: [ValueRule] = []

        @discardableResult
        func add(_ name: String, _ sel: String, attr: String? = nil, filters: [String]? = nil,
                 join: String? = nil, minLen: Int = 1) -> Bool {
            guard let el = ((try? doc.select(sel)) ?? []).first,
                  let v = try? HTMLReader.read(el, attr: attr),
                  v.trimmingCharacters(in: .whitespacesAndNewlines).count >= minLen else { return false }
            rules.append(ValueRule(name: name, from: Extractor(kind: .css, path: sel, attr: attr, filters: filters,
                                                               fingerprint: ElementFingerprint(el)), join: join))
            return true
        }

        _ = add("name", "h1") || add("name", "meta[property=\"og:title\"]", attr: "content") || add("name", "title")
        _ = add("poster", "meta[property=\"og:image\"]", attr: "content")
            || add("poster", ".poster img", attr: "abs:src") || add("poster", "img[itemprop=image]", attr: "abs:src")

        var described = false
        for sel in ["[itemprop=description]", "[class*=synopsis]", "[class*=summary]", "[class*=plot]", "[class*=desc]"] where !described {
            described = add("description", sel, minLen: 40)
        }
        if !described { add("description", "meta[property=\"og:description\"]", attr: "content", minLen: 20) }

        for sel in ["a[href*=\"genre\"]", "a[rel=tag]", "a[href*=\"/category/\"]", "a[href*=\"/tur/\"]", "[class*=genre] a"] {
            if let els = try? doc.select(sel), (1...12).contains(els.count), let first = els.first {
                rules.append(ValueRule(name: "genres", from: Extractor(kind: .css, path: sel, fingerprint: ElementFingerprint(first)), join: ","))
                break
            }
        }

        for sel in ["[itemprop=datePublished]", "[class*=year]", "a[href*=\"/year/\"]", "a[href*=\"release\"]"] {
            if let el = ((try? doc.select(sel)) ?? []).first, text(el).range(of: #"(?:19|20)\d{2}"#, options: .regularExpression) != nil {
                add("releaseInfo", sel, filters: ["regex:((?:19|20)\\d{2})"])
                break
            }
        }
        return rules
    }
}

// MARK: - Editor integration

@MainActor
enum StepEditorHelper {

    /// Editor models built by a scan, per draft (the Playground panel reuses them).
    static var models: [UUID: RecipeEditorModel] = [:]

    struct Report {
        var found: [StepRole] = []
        var missing: [StepRole] = []
        var summary: String
        /// Offline check of each served role right after the scan.
        var verified: [StepRole: RoleReport.Status] = [:]
        /// Variables found by comparing two recordings.
        var variables: [String] = []
        /// The editor model the scan built; lets the UI open the Stremio-style preview right away.
        var model: RecipeEditorModel?
    }

    /// Everything the review screen needs: all candidates, plus what an automatic scan would pick.
    struct ScanPlan {
        var session: RecordingSession
        var exchanges: [String: RecordedExchange]
        var bodies: [String: String]
        var ranked: [StepGuess]
        var defaults: [StepGuess]

        func candidates(for role: StepRole) -> [StepGuess] { ranked.filter { $0.role == role && !$0.episodesOnly } }
        var episodeCandidates: [StepGuess] { ranked.filter { $0.episodesOnly } }

        /// The user marked this request as the show page (or its episode list): analyse it with relaxed rules and
        /// make it the top Meta candidate. nil = nothing recognisable in that response.
        mutating func mark(exchangeID id: String) -> StepGuess? {
            guard let ex = exchanges[id], let url = URL(string: ex.url), let body = bodies[id],
                  let p = SmartScan.propose(role: .meta, body: body, url: url, loose: true) else { return nil }
            var g = StepGuess(exchangeID: id, role: .meta, proposal: p, score: 1e9)
            g.episodesOnly = p.values.isEmpty
            ranked.removeAll { $0.role == .meta && $0.exchangeID == id }
            ranked.insert(g, at: 0)
            return g
        }

        /// "20 items · id, name, poster" + "e.g. Title", from running the rules for real.
        func preview(_ g: StepGuess) -> String {
            guard let ex = exchanges[g.exchangeID], let url = URL(string: ex.url), let body = bodies[g.exchangeID] else { return "" }
            let out = SmartScan.extract(g.proposal, body: body, url: url)
            var parts: [String] = []
            if g.proposal.list != nil { parts.append("\(out.items.count) items · " + g.proposal.fields.map(\.name).joined(separator: ", ")) }
            if !g.proposal.values.isEmpty {
                parts.append((g.proposal.list != nil ? "values: " : "") + g.proposal.values.map(\.name).joined(separator: ", "))
            }
            var text = parts.joined(separator: "\n")
            let sample = out.items.first.flatMap { $0["name"] ?? $0["title"] ?? $0["url"] ?? $0["id"] }
                ?? out.values["name"] ?? out.values.values.first
            if let sample, !sample.isEmpty { text += "\ne.g. " + String(sample.prefix(60)) }
            if g.role == .streams, let hop = SmartScan.findHop(for: g, exchanges: exchanges, bodies: bodies),
               let hb = bodies[hop.exchange.id], let hu = URL(string: hop.exchange.url) {
                let n = SmartScan.extract(hop.proposal, body: hb, url: hu).items.count
                text += "\n↳ then \(hu.host ?? "embed page"): \(n) media source(s)"
            }
            if g.role == .streams, let sv = g.servers {
                text += "\n⇢ \(sv.names.count) servers: " + sv.names.prefix(6).joined(separator: ", ")
            }
            return text
        }
    }

    // MARK: One step

    static func scanStep(model: RecipeEditorModel, stepID: String) async -> ScanProposal? {
        guard let step = model.step(stepID), step.role != .helper,
              let source = await model.pickerSource(for: stepID) else { return nil }
        let role = step.role, body = source.body, url = source.url
        return await Task.detached(priority: .userInitiated) {
            SmartScan.propose(role: role, body: body, url: url)
        }.value
    }

    static func apply(_ p: ScanProposal, to model: RecipeEditorModel, stepID: String) {
        if !p.values.isEmpty {
            for old in model.step(stepID)?.values ?? [] { model.removeValue(step: stepID, name: old.name) }
            for v in p.values { model.setValue(step: stepID, rule: v) }
        }
        if let list = p.list {
            model.clearItems(step: stepID)
            let names = Set(p.fields.map(\.name))
            let unique: String? = p.role == .meta ? nil : (names.contains("id") ? "id" : (names.contains("url") ? "url" : nil))
            model.setItemsList(step: stepID, list: list, unique: unique)
            for f in p.fields { model.setItemField(step: stepID, rule: f) }
        }
    }

    // MARK: Whole session

    /// Reads a recording and ranks every candidate request per role (no draft is created yet).
    static func analyze(session: RecordingSession, recorder: PlaygroundRecorder = .shared) async -> ScanPlan? {
        let candidates = session.exchanges.filter { $0.kind != "resource" && ($0.status ?? 200) < 400 && $0.bodyRef != nil }
        var loaded: [String: String] = [:]
        for ex in candidates {
            if let b = recorder.body(of: ex), !b.isEmpty, b.count < 3_000_000 { loaded[ex.id] = b }
        }
        let bodies = loaded
        let exchanges = candidates.filter { bodies[$0.id] != nil }

        let ranked = await Task.detached(priority: .userInitiated) {
            SmartScan.rank(exchanges: exchanges, bodies: bodies)
        }.value
        guard !ranked.isEmpty else { return nil }

        let byID = Dictionary(exchanges.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ScanPlan(session: session, exchanges: byID, bodies: bodies, ranked: ranked, defaults: SmartScan.pickBest(ranked))
    }

    /// Automatic scan: analyse, then build with the best candidate of every role.
    static func smartScan(session: RecordingSession, recorder: PlaygroundRecorder = .shared) async -> Report {
        guard let plan = await analyze(session: session, recorder: recorder) else {
            return Report(found: [], missing: [.search, .catalog, .meta, .streams],
                          summary: "No steps found. Browse the site (list, search, a title, an episode) while recording.")
        }
        return await build(plan: plan, choices: plan.defaults, recorder: recorder)
    }

    /// Pins the chosen candidates into a new draft, fills rules / variables / chaining,
    /// then replays every role offline and keeps today's output as the baseline.
    static func build(plan: ScanPlan, choices: [StepGuess], recorder: PlaygroundRecorder = .shared) async -> Report {
        let all: [StepRole] = [.search, .catalog, .meta, .streams]
        let order: [StepRole] = [.helper, .search, .catalog, .meta, .streams]
        var guesses = choices.sorted { (order.firstIndex(of: $0.role) ?? 9) < (order.firstIndex(of: $1.role) ?? 9) }

        // A Helper whose token no chosen request sends back would never run: leave it out.
        var skippedHelper = false
        if let h = guesses.first(where: { $0.role == .helper }), let hex = plan.exchanges[h.exchangeID],
           let hu = URL(string: hex.url), let hb = plan.bodies[h.exchangeID] {
            let tokens = SmartScan.extract(h.proposal, body: hb, url: hu).values.values
            let texts = guesses.filter { $0.role != .helper }.compactMap { plan.exchanges[$0.exchangeID] }
                .flatMap { SmartScan.requestTexts($0) }
            let used = tokens.contains { v in
                let enc = v.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? v
                return texts.contains { $0.contains(v) || $0.contains(enc) }
            }
            if !used { guesses.removeAll { $0.role == .helper }; skippedHelper = true }
        }
        guard !guesses.isEmpty else { return Report(found: [], missing: all, summary: "Nothing was selected.") }

        let byID = plan.exchanges, bodies = plan.bodies, session = plan.session
        let draft = recorder.newDraft(name: "Scan · " + session.name)

        // Multi-hop streams: the streams page becomes a Helper (its embed links feed the hop),
        // and the embed page becomes the Streams step. Step ids follow RecipeSkeleton's rule (role, role2…).
        let hop = guesses.first { $0.role == .streams }
            .flatMap { SmartScan.findHop(for: $0, exchanges: byID, bodies: bodies) }
        var stepIDs: [String: String] = [:]
        var counts: [StepRole: Int] = [:]
        func pin(_ role: StepRole, _ ex: RecordedExchange, key: String, title: String? = nil) {
            let n = counts[role, default: 0]
            counts[role] = n + 1
            stepIDs[key] = n == 0 ? role.rawValue : "\(role.rawValue)\(n + 1)"
            recorder.pin(exchange: ex, role: role, title: title)
        }
        for g in guesses {
            guard let ex = byID[g.exchangeID] else { continue }
            // Server switcher: one Helper lists the servers, the page step then runs once per server.
            if g.role == .streams, g.servers != nil { pin(.helper, ex, key: "servers", title: "Servers: " + ex.displayName) }
            pin(g.role == .streams && hop != nil ? .helper : g.role, ex, key: "\(g.role.rawValue)|\(g.exchangeID)")
        }
        if let hop { pin(.streams, hop.exchange, key: "hop", title: "Streams: " + hop.exchange.displayName) }
        func id(_ g: StepGuess) -> String { stepIDs["\(g.role.rawValue)|\(g.exchangeID)"] ?? g.role.rawValue }
        guard let pinned = recorder.drafts.first(where: { $0.id == draft.id }) else {
            return Report(found: [], missing: all, summary: "Couldn't create the draft")
        }

        let model = RecipeEditorModel(draft: pinned)
        for g in guesses { apply(g.proposal, to: model, stepID: id(g)) }
        let serverGuess = guesses.first { $0.role == .streams && $0.servers != nil }
        if let g = serverGuess, let sv = g.servers, let svID = stepIDs["servers"] {
            model.setItemsList(step: svID, list: sv.list, unique: "url")
            for f in sv.fields { model.setItemField(step: svID, rule: f) }
            let pageID = id(g)
            model.setRequest(step: pageID) { $0.url = "{{server.url}}" }
            model.setForEach(step: pageID, ForEachRule(source: "\(svID).items", alias: "server", limit: nil, match: nil))
            model.setDependsOn(step: pageID, [svID])
            model.setItemField(step: pageID, rule: ValueRule(name: "title", from: Extractor(kind: .template, path: "{{server.title?}}")))
        }
        if let hop, let hopID = stepIDs["hop"], let first = guesses.first(where: { $0.role == .streams }) {
            var hopProposal = hop.proposal
            if serverGuess != nil, let hb = bodies[hop.exchange.id], let hu = URL(string: hop.exchange.url) {
                hopProposal = SmartScan.universalHop(hop, body: hb, url: hu)
            }
            apply(hopProposal, to: model, stepID: hopID)
            if serverGuess != nil {
                model.setItemField(step: hopID, rule: ValueRule(name: "title", from: Extractor(kind: .template, path: "{{embed.title?}}")))
            }
            // Media hosts usually check the Referer: send the embed page the stream was found on.
            model.setItemField(step: hopID, rule: ValueRule(
                name: "header.Referer", from: Extractor(kind: .template, path: "{{embed.url?}}")))
            model.setRequest(step: hopID) { $0.url = "{{embed.url}}" }
            model.setForEach(step: hopID, ForEachRule(source: "\(id(first)).items", alias: "embed",
                                                       limit: max(6, serverGuess?.servers?.names.count ?? 0), match: nil))
            model.setDependsOn(step: hopID, [id(first)])
        }
        let variables = applyPairVariables(model: model, guesses: guesses, exchanges: byID, bodies: bodies, idOf: id)
        // With a server switcher the recorded page URL lives on the Servers helper (that is what gets chained).
        let streamsID = stepIDs["servers"] ?? guesses.first(where: { $0.role == .streams }).map(id) ?? "streams"
        let metaIDs = guesses.filter { $0.role == .meta }.map(id)
        let epGuess = guesses.first { $0.role == .meta && $0.proposal.list != nil }
        link(model: model, guesses: guesses, exchanges: byID, bodies: bodies, streamsID: streamsID,
             epStepID: epGuess.map(id) ?? "meta", extraMetaID: metaIDs.count > 1 ? metaIDs[1] : nil)

        // Stremio sends skip = items already shown; the Worker turns that into {{page}} with this page size.
        if let c = guesses.first(where: { $0.role == .catalog }), c.proposal.itemCount >= 5 {
            model.setPageSize(min(c.proposal.itemCount, 100))
        }

        model.renameRecipe(session.host ?? pinned.name)
        let hasEpisodes = guesses.contains { $0.role == .meta && $0.proposal.list != nil }
        model.setContentType(hasEpisodes ? "series" : "movie")
        if let first = guesses.compactMap({ byID[$0.exchangeID].flatMap { URL(string: $0.url) } }).first,
           let scheme = first.scheme, let host = first.host {
            model.setBaseURL("\(scheme)://\(host)" + (first.port.map { ":\($0)" } ?? ""))
        }

        // Verify: replay every role against the recordings; the editor opens with these previews warm.
        var found: [StepRole] = []
        for r in guesses.map(\.role) where !found.contains(r) { found.append(r) }
        for role in found where role != .helper { await model.runPreview(for: role) }
        let reports = await model.recordGolden()

        model.save()
        models[draft.id] = model

        var verified: [StepRole: RoleReport.Status] = [:]
        var lines: [String] = []
        for r in reports {
            verified[r.role] = r.status
            if r.status == .failed {
                lines.append("✗ \(r.role.title) · " + Diagnosis.describe(error: r.issues.first ?? "").title)
            } else {
                var bits: [String] = []
                if let snap = r.snapshot {
                    if !snap.valueKeys.isEmpty { bits.append("\(snap.valueKeys.count) values") }
                    if snap.itemCount > 0 { bits.append("\(snap.itemCount) items") }
                }
                lines.append("✓ \(r.role.title) · " + bits.joined(separator: " + "))
            }
        }

        let missing = all.filter { !found.contains($0) }
        var summary = "Found: " + found.map(\.title).joined(separator: ", ")
        if !missing.isEmpty { summary += "\nMissing: " + missing.map(\.title).joined(separator: ", ") }
        if hop != nil { summary += "\nStreams: 2 hops (page → embed page → media)" }
        if let n = guesses.first(where: { $0.servers != nil })?.servers?.names.count { summary += "\nServers: \(n) (one request per server)" }
        if skippedHelper { summary += "\nHelper skipped: none of the chosen requests sends its token" }
        if !variables.isEmpty { summary += "\nVariables: " + variables.map { "{{\($0)}}" }.joined(separator: ", ") }
        if !lines.isEmpty { summary += "\n\nChecked offline:\n" + lines.joined(separator: "\n") }
        return Report(found: found, missing: missing, summary: summary, verified: verified, variables: variables, model: model)
    }

    // MARK: Variables from two recordings

    private static let sharedVarNames: Set<String> = ["query", "page", "skip", "season", "episode"]

    /// For each picked request, look for ANOTHER recording of the same kind of request ("search a" vs
    /// "search b", "page 1" vs "page 2") and turn what differs into {{variables}}. Only names the addon
    /// can fill are used (ids are left to the chain logic), and the sibling must yield data with the same rules.
    private static func applyPairVariables(model: RecipeEditorModel, guesses: [StepGuess],
                                           exchanges: [String: RecordedExchange], bodies: [String: String],
                                           idOf: (StepGuess) -> String) -> [String] {
        var names: [String] = []
        let pool = exchanges.values.sorted { $0.started < $1.started }
        for g in guesses where g.role != .helper {
            guard let mine = exchanges[g.exchangeID] else { continue }
            var best: [VariableCandidate] = []
            for other in pool where other.id != mine.id && other.method == mine.method && other.kind == mine.kind {
                guard let body = bodies[other.id], let url = URL(string: other.url) else { continue }
                let found = VariableDetector.detect(mine, other)
                guard !found.isEmpty, found.count <= 3 else { continue }
                let usable = found.filter { sharedVarNames.contains($0.name) }
                guard usable.count > best.count else { continue }
                let out = SmartScan.extract(g.proposal, body: body, url: url)
                guard !out.items.isEmpty || !out.values.isEmpty else { continue }
                best = usable
            }
            if !best.isEmpty {
                model.applyVariables(step: idOf(g), chosen: best)
                names += best.map(\.name)
            }
        }
        return names
    }

    // MARK: Linking (recorded values → variables, steps → chain)

    private static let queryKeys: Set<String> = ["q", "s", "query", "search", "keyword", "keywords", "term", "text", "k"]
    private static let pageKeys: Set<String> = ["page", "p", "pg", "paged", "pagenum", "pagenumber", "page_number", "pageindex", "page_index",
                                                  "currentpage", "current_page", "pageno", "page_no"]
    private static let skipKeys: Set<String> = ["offset", "skip", "start"]

    private static func link(model: RecipeEditorModel, guesses: [StepGuess],
                             exchanges: [String: RecordedExchange], bodies: [String: String],
                             streamsID: String = "streams", epStepID: String = "meta", extraMetaID: String? = nil) {
        func guess(_ r: StepRole) -> StepGuess? { guesses.first { $0.role == r } }
        func items(_ g: StepGuess) -> [[String: String]] {
            guard let ex = exchanges[g.exchangeID], let url = URL(string: ex.url), let body = bodies[g.exchangeID] else { return [] }
            return SmartScan.extract(g.proposal, body: body, url: url).items
        }

        // search / catalog: query & page parameters
        templateQuery("search", model: model, allowQuery: true)
        templateQuery("catalog", model: model, allowQuery: false)
        templatePathPage("search", model: model)
        templatePathPage("catalog", model: model)

        // meta: the page of one catalog (or search) item  → {{id}}
        var sampleID: String?
        if let meta = model.step("meta"), let metaGuess = guess(.meta), exchanges[metaGuess.exchangeID] != nil {
            let pool = [guess(.catalog), guess(.search)].compactMap { $0 }.flatMap { items($0) }
            var match: String?
            for item in pool {
                for key in ["id", "url"] {
                    if let v = item[key], v.count >= 3, meta.request.url.contains(v), v.count > (match?.count ?? 0) { match = v }
                }
            }
            if let id = match {
                model.setRequest(step: "meta") { $0.url = $0.url.replacingOccurrences(of: id, with: "{{id}}") }
                model.samples["id"] = id
                sampleID = id
            } else if let first = pool.compactMap({ $0["id"] ?? $0["url"] }).first(where: { $0.hasPrefix("http") }),
                      sameShape(first, meta.request.url) {
                // The recorded page isn't one of the listed items, but catalog ids are page URLs on the same site:
                // every item's own page is the meta page.
                let recorded = meta.request.url
                model.setRequest(step: "meta") { $0.url = "{{id}}" }
                model.samples["id"] = recorded
                sampleID = recorded
            }
        }

        // second Meta request (the AJAX episode list): it needs the show's id as well
        if let extra = extraMetaID, let s = model.step(extra) {
            let pool = [guess(.catalog), guess(.search)].compactMap { $0 }.flatMap { items($0) }
            var match: String?
            for item in pool {
                for key in ["id", "url"] {
                    if let v = item[key], v.count >= 3, s.request.url.contains(v), v.count > (match?.count ?? 0) { match = v }
                }
            }
            if let id = match {
                model.setRequest(step: extra) { $0.url = $0.url.replacingOccurrences(of: id, with: "{{id}}") }
                if model.samples["id"] == nil { model.samples["id"] = id }
            }
        }

        // streams: an episode page of the meta step → {{ep.url}}, or the meta page itself → {{id}}
        if let streams = model.step(streamsID), model.step(epStepID) != nil,
           let metaGuess = guesses.first(where: { $0.role == .meta && $0.proposal.list != nil }) ?? guess(.meta) {
            let episodes = items(metaGuess)
            var match: [String: String]?
            for ep in episodes {
                if let u = ep["url"], u.count >= 3, streams.request.url.contains(u),
                   u.count > (match?["url"]?.count ?? 0) { match = ep }
            }
            if let ep = match, let u = ep["url"] {
                model.setRequest(step: streamsID) { $0.url = $0.url.replacingOccurrences(of: u, with: "{{ep.url}}") }
                model.setForEach(step: streamsID, ForEachRule(source: "\(epStepID).items", alias: "ep", limit: nil,
                                                              match: ["season": "{{season?}}", "episode": "{{episode?}}"]))
                model.setDependsOn(step: streamsID, [epStepID])
                if let s = ep["season"] { model.samples["season"] = s }
                if let e = ep["episode"] { model.samples["episode"] = e }
            } else if let id = sampleID, streams.request.url.contains(id) {
                model.setRequest(step: streamsID) { $0.url = $0.url.replacingOccurrences(of: id, with: "{{id}}") }
                model.setDependsOn(step: streamsID, [])
            } else if let ep = episodes.first(where: { e in
                guard let eid = e["id"], eid.count >= 3 else { return false }
                return streams.request.url.contains(eid)
            }), let eid = ep["id"] {
                // Episodes with their own id (JSON APIs): the streams request takes that id.
                model.setRequest(step: streamsID) { $0.url = $0.url.replacingOccurrences(of: eid, with: "{{id}}") }
                model.setDependsOn(step: streamsID, [])
            } else if let ep = episodes.first(where: { sameShape($0["url"] ?? "", streams.request.url) }) {
                // Recorded episode isn't in the list, but episode pages share the streams page's shape.
                model.setRequest(step: streamsID) { $0.url = "{{ep.url}}" }
                model.setForEach(step: streamsID, ForEachRule(source: "\(epStepID).items", alias: "ep", limit: nil,
                                                              match: ["season": "{{season?}}", "episode": "{{episode?}}"]))
                model.setDependsOn(step: streamsID, [epStepID])
                if let s = ep["season"] { model.samples["season"] = s }
                if let e = ep["episode"] { model.samples["episode"] = e }
            } else if episodes.isEmpty, let id = sampleID, sameShape(id, streams.request.url) {
                // Movie: the streams page is the item's own page.
                model.setRequest(step: streamsID) { $0.url = "{{id}}" }
                model.setDependsOn(step: streamsID, [])
            }
        }

        // helper: tokens that later requests send back → {{helper.name}} + depends on helper
        linkHelper(model: model, guesses: guesses, exchanges: exchanges, bodies: bodies)
    }

    private static func linkHelper(model: RecipeEditorModel, guesses: [StepGuess],
                                   exchanges: [String: RecordedExchange], bodies: [String: String]) {
        guard let g = guesses.first(where: { $0.role == .helper }), model.step("helper") != nil,
              let ex = exchanges[g.exchangeID], let url = URL(string: ex.url), let body = bodies[g.exchangeID] else { return }
        let values = SmartScan.extract(g.proposal, body: body, url: url).values

        func replaceAll(_ old: String, _ new: String, in spec: inout RequestSpec) {
            spec.url = spec.url.replacingOccurrences(of: old, with: new)
            spec.body = spec.body?.replacingOccurrences(of: old, with: new)
            spec.headers = spec.headers?.mapValues { $0.replacingOccurrences(of: old, with: new) }
            spec.query = spec.query?.mapValues { $0.replacingOccurrences(of: old, with: new) }
        }

        for step in model.recipe.steps where step.id != "helper" {
            var used = false
            for (name, value) in values.sorted(by: { $0.key < $1.key }) {
                let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
                var hit = false
                model.setRequest(step: step.id) { spec in
                    let before = spec
                    replaceAll(value, "{{helper.\(name)}}", in: &spec)
                    if encoded != value { replaceAll(encoded, "{{ helper.\(name) | urlencode }}", in: &spec) }
                    hit = spec != before
                }
                if hit { used = true }
            }
            if used {
                var deps = model.step(step.id)?.dependsOn ?? []
                if !deps.contains("helper") { deps.append("helper") }
                model.setDependsOn(step: step.id, deps)
            }
        }
    }

    /// Same host and same number of path segments: two pages of the same kind.
    private static func sameShape(_ a: String, _ b: String) -> Bool {
        guard let ua = URL(string: a), let ub = URL(string: b), let ha = ua.host, ha == ub.host else { return false }
        return ua.pathComponents.filter { $0 != "/" }.count == ub.pathComponents.filter { $0 != "/" }.count
    }

    /// `/page/2/` in the path → `/page/{{page}}/` (the recorded number stays as the preview sample).
    private static func templatePathPage(_ stepID: String, model: RecipeEditorModel) {
        guard let step = model.step(stepID), !step.request.url.contains("{{page"),
              !(step.request.query ?? [:]).values.contains(where: { $0.contains("{{page") }),
              let re = try? NSRegularExpression(pattern: #"(/(?:page|p|pg|paged)[/_-])(\d+)(?=/|$|\?|#|\.html?)"#, options: .caseInsensitive) else { return }
        let url = step.request.url as NSString
        guard let m = re.firstMatch(in: step.request.url, range: NSRange(location: 0, length: url.length)) else { return }
        let number = url.substring(with: m.range(at: 2))
        let templated = url.replacingCharacters(in: m.range(at: 2), with: "{{page}}")
        model.setRequest(step: stepID) { $0.url = templated }
        if model.samples["page"] == nil { model.samples["page"] = number }
    }

    private static func templateQuery(_ stepID: String, model: RecipeEditorModel, allowQuery: Bool) {
        guard let step = model.step(stepID), var comps = URLComponents(string: step.request.url) else { return }
        var keep: [URLQueryItem] = []
        var moved: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            let k = item.name.lowercased()
            var name: String?
            if allowQuery, queryKeys.contains(k) { name = "query" }
            else if pageKeys.contains(k) { name = "page" }
            else if skipKeys.contains(k) { name = "skip" }
            guard let n = name, let value = item.value, !value.isEmpty else { keep.append(item); continue }
            var template = "{{\(n)}}"
            var sample = value
            // ?pageIndex=0 / ?page=0 count from zero: shift Stremio's 1-based page (preview sample stays the recorded page).
            if n == "page", let v = Int(value), k.contains("index") || v == 0 {
                template = "{{ page | add:-1 }}"
                sample = String(v + 1)
            }
            moved[item.name] = template
            if model.samples[n] == nil { model.samples[n] = sample }
        }
        guard !moved.isEmpty else { return }
        comps.queryItems = keep.isEmpty ? nil : keep
        let newURL = comps.string ?? step.request.url
        model.setRequest(step: stepID) {
            var q = $0.query ?? [:]
            q.merge(moved) { _, new in new }
            $0.query = q
            $0.url = newURL
        }
    }
}
