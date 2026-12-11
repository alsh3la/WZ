//
//  BrowserSearchAgent.swift
//  Retrieval / Browser — the "brain's eyes": search the web with Grim's own browser engine,
//  open the best results, read them, and return dated, sanitized sources.
//
//    1. build a search query from the question
//    2. search (DuckDuckGo by default; Google / Bing in visible mode)
//    3. pick the top organic results (no ads, ≤2 per site, https, public hosts)
//    4. check robots.txt, then read each page (WKWebView; plain HTTP fetch as fallback)
//    5. sanitize, read stated publication dates, flag bot checks / logins / injection attempts
//
//  Everything read is untrusted data. Nothing here logs in, solves CAPTCHAs or works around
//  paywalls. When a page can't be read, its search snippet is kept and marked "snippet only".
//

import Foundation

protocol WebResearching: Sendable {
    func research(question: String, assessment: FreshnessAssessment, config: IntelligenceConfig, now: Date,
                  onStage: @escaping @Sendable (IntelligenceStage) -> Void) async -> WebResearchResult
}

struct WebResearchResult: Sendable {
    var sources: [RetrievedSource] = []
    var query: String = ""
    var engineUsed: WebSearchEngine?
    var visible = false
    var problems: [String] = []
    var searched: Bool { engineUsed != nil }
}

enum BrowsingVisibility: String, Codable, CaseIterable, Identifiable, Sendable {
    case background, visible
    var id: String { rawValue }
    var title: String { self == .visible ? "Show the browser while it reads" : "Read in the background" }
}

final class BrowserSearchAgent: WebResearching, @unchecked Sendable {

    private let fetcher: PageFetching
    private let validator = URLValidator()

    init(fetcher: PageFetching) { self.fetcher = fetcher }

    func research(question: String, assessment: FreshnessAssessment, config: IntelligenceConfig, now: Date,
                  onStage: @escaping @Sendable (IntelligenceStage) -> Void) async -> WebResearchResult {
        var result = WebResearchResult()
        let visible = config.browsingVisibility == .visible
        result.visible = visible
        result.query = Self.query(for: question, category: assessment.category, now: now)

        // Google and Bing disallow automated reading of /search in robots.txt: visible mode only.
        var engine = config.searchEngine
        if !visible && !engine.allowsBackgroundReading {
            result.problems.append("\(engine.title) results can only be read with the browser visible (its robots.txt blocks automated access), so DuckDuckGo was used.")
            engine = .duckDuckGo
        }

        let session = await BrowserResearchSession.shared
        await session.begin(visible: visible)
        defer { Task { @MainActor in session.end() } }

        // 1–2. Search.
        onStage(.searching)
        var hits: [WebSearchHit] = []
        do {
            hits = try await search(result.query, engine: engine, visible: visible, session: session)
            result.engineUsed = engine
        } catch {
            result.problems.append("\(engine.title): \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            // A visible Google/Bing search that hit a consent page or CAPTCHA falls back to DuckDuckGo.
            if engine != .duckDuckGo {
                do {
                    hits = try await search(result.query, engine: .duckDuckGo, visible: visible, session: session)
                    result.engineUsed = .duckDuckGo
                } catch {
                    result.problems.append("DuckDuckGo: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
                }
            }
        }
        guard !hits.isEmpty else {
            if result.engineUsed != nil { result.problems.append("The search returned no usable results.") }
            return result
        }
        if Task.isCancelled { return result }

        // 3–5. Read the top results.
        onStage(.readingSources)
        var sources: [RetrievedSource] = []
        let toRead = hits.prefix(max(1, config.pagesToRead))
        for (rank, hit) in toRead.enumerated() {
            if Task.isCancelled { break }
            sources.append(await readHit(hit, rank: rank, total: hits.count, visible: visible, session: session, now: now))
        }
        // Remaining hits contribute their snippets only (clearly marked), for breadth.
        for (offset, hit) in hits.dropFirst(toRead.count).prefix(3).enumerated() where !hit.snippet.isEmpty {
            sources.append(Self.snippetSource(hit, rank: toRead.count + offset, total: hits.count, now: now, reason: nil))
        }
        result.sources = sources
        return result
    }

    // MARK: Search

    private func search(_ query: String, engine: WebSearchEngine, visible: Bool, session: BrowserResearchSession) async throws -> [WebSearchHit] {
        guard let url = engine.searchURL(for: query, visible: visible) else { return [] }
        if visible {
            try await session.load(url, status: "Searching \(engine.title) for “\(query)”")
            let final = await session.webView.url
            if SearchResultDecoder.looksLikeConsentWall(final) { throw BrowserResearchError.consentRequired(engine.title) }
            let title = await session.webView.title ?? ""
            let raw = await session.evaluate(engine.extractionScript) ?? "[]"
            let items = Self.decodeHits(raw)
            if items.isEmpty, SearchResultDecoder.looksLikeHumanCheck(title: title, text: "", url: final) {
                throw BrowserResearchError.humanCheck(engine.title)
            }
            return SearchResultDecoder.clean(items, engine: engine)
        }
        // Background: DuckDuckGo's HTML endpoint over plain HTTPS (robots.txt: Allow /).
        let raw = try await fetcher.fetchRaw(url, accept: "text/html", respectRobots: true)
        let html = String(decoding: raw.data, as: UTF8.self)
        let items = SearchResultDecoder.parseDuckDuckGoHTML(html)
        if items.isEmpty, SearchResultDecoder.looksLikeHumanCheck(title: ContentSanitizer.htmlTitle(html) ?? "", text: html, url: raw.finalURL) {
            throw BrowserResearchError.humanCheck("DuckDuckGo")
        }
        return SearchResultDecoder.clean(items, engine: engine)
    }

    static func decodeHits(_ json: String) -> [(title: String, href: String, snippet: String)] {
        struct H: Decodable { var title: String?; var href: String?; var snippet: String? }
        guard let data = json.data(using: .utf8), let list = try? JSONDecoder().decode([H].self, from: data) else { return [] }
        return list.compactMap { h in
            guard let href = h.href, let title = h.title else { return nil }
            return (title: title, href: href, snippet: h.snippet ?? "")
        }
    }

    // MARK: Reading

    private func readHit(_ hit: WebSearchHit, rank: Int, total: Int, visible: Bool,
                         session: BrowserResearchSession, now: Date) async -> RetrievedSource {
        guard await fetcher.robotsPermit(hit.url) else {
            var s = Self.snippetSource(hit, rank: rank, total: total, now: now, reason: "robots.txt asks tools not to read this page")
            s.flag(.blockedByRobots)
            return s
        }
        do {
            let page = try await session.read(hit.url, status: "Reading \(hit.url.host ?? "page") (\(rank + 1))")
            return Self.source(from: page, hit: hit, rank: rank, total: total, now: now)
        } catch let e as BrowserResearchError {
            if case .humanCheck = e {
                var s = Self.snippetSource(hit, rank: rank, total: total, now: now, reason: e.errorDescription)
                s.flag(.humanCheckRequired)
                return s
            }
            // WebKit failed (timeout, blocked sub-resource…): try a plain fetch before giving up.
            if let page = try? await fetcher.fetchPage(hit.url) {
                var s = LiveIntelligenceEngine.source(from: page, origin: .browserPage)
                s.relevance = Self.rankScore(rank, total)
                if s.title.isEmpty { s.title = hit.title }
                return s
            }
            var s = Self.snippetSource(hit, rank: rank, total: total, now: now, reason: e.errorDescription)
            s.flag(.fetchFailed)
            return s
        } catch {
            var s = Self.snippetSource(hit, rank: rank, total: total, now: now, reason: error.localizedDescription)
            s.flag(.fetchFailed)
            return s
        }
    }

    static func source(from page: BrowserReadPage, hit: WebSearchHit, rank: Int, total: Int, now: Date) -> RetrievedSource {
        let clean = ContentSanitizer.sanitizeText(page.text, limit: 3_000)
        let host = (page.finalURL.host ?? hit.url.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
        let title = ContentSanitizer.sanitizeText(page.title.isEmpty ? hit.title : page.title, limit: 200).text
        var s = RetrievedSource(id: "", url: page.finalURL, title: title.isEmpty ? host : title, domain: host,
                                publishedAt: page.published.flatMap(PublicationDateExtractor.parseDate),
                                updatedAt: page.modified.flatMap(PublicationDateExtractor.parseDate),
                                retrievedAt: now,
                                excerpt: clean.text.isEmpty ? hit.snippet : clean.text,
                                origin: .browserPage, relevance: rankScore(rank, total))
        if s.publishedAt == nil { s.flag(.missingPublicationDate) }
        if clean.truncated { s.flag(.contentTruncated) }
        if !clean.injectionSignals.isEmpty || ContentSanitizer.containsInjection(hit.snippet) { s.flag(.suspectedPromptInjection) }
        if page.loginWall { s.flag(.loginRequired) }
        return s
    }

    static func snippetSource(_ hit: WebSearchHit, rank: Int, total: Int, now: Date, reason: String?) -> RetrievedSource {
        let host = (hit.url.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
        var s = RetrievedSource(id: "", url: hit.url, title: hit.title, domain: host, retrievedAt: now,
                                excerpt: hit.snippet.isEmpty ? hit.title : "Search snippet: " + hit.snippet,
                                origin: .webSearch, relevance: rankScore(rank, total) * 0.6)
        s.flag(.snippetOnly)
        s.flag(.missingPublicationDate)
        if ContentSanitizer.containsInjection(hit.snippet) { s.flag(.suspectedPromptInjection) }
        _ = reason
        return s
    }

    static func rankScore(_ rank: Int, _ total: Int) -> Double { max(0.1, 1 - Double(rank) / Double(max(total, 1) + 1)) }

    // MARK: Query

    /// Removes chat filler; adds the year for "latest / this week" questions so results skew recent.
    static func query(for question: String, category: InformationCategory, now: Date) -> String {
        var q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let fillers = ["can you tell me", "could you tell me", "please tell me", "i want to know", "do you know",
                       "can you find", "search for", "search the web for", "look up", "please", "hey grim", "grim,"]
        for f in fillers {
            if let r = q.range(of: f, options: [.caseInsensitive, .anchored]) { q.removeSubrange(r) }
        }
        q = q.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",:?!.؟")))
        q = String(q.prefix(140))
        let year = Calendar(identifier: .gregorian).component(.year, from: now)
        let wantsRecent = [.breakingNews, .softwareVersions, .prices].contains(category)
            || ["latest", "this week", "today", "new", "newest", "current"].contains { q.lowercased().contains($0) }
        if wantsRecent, !q.contains(String(year)) { q += " \(year)" }
        return q
    }
}
