//
//  APIDataSourceService.swift
//  Retrieval — structured, keyless, free data sources (preferred over scraping whenever one fits).
//
//    • GitHub Releases API   software versions        api.github.com (60 req/h unauthenticated)
//    • Wikipedia REST API    reference / statistics   {lang}.wikipedia.org/w/rest.php + api/rest_v1
//    • Hacker News (Algolia) tech news                hn.algolia.com/api/v1
//    • ExchangeRate-API      currency rates           reuses GeminiCurrency (already in Grim)
//    • RSS / Atom            news, Apple & Swift news RSSFeedService
//    • Official docs pages   technical docs           DocumentationService + WebsiteFetchService
//
//  This is also the fallback search when Google Search grounding is unavailable (no key, quota
//  used up, model not on the free tier). It never claims to be a web search: provenance says
//  "Free sources: …" with the services that actually answered.
//
//  Robots: documented public JSON APIs are meant for programs, so robots.txt (written for
//  crawlers of HTML pages) is not consulted for them; it IS consulted for pages and feeds.
//

import Foundation

protocol FreeSourceSearching: Sendable {
    func search(_ assessment: FreshnessAssessment, question: String, config: IntelligenceConfig, now: Date) async -> FreeSourceResult
}

struct FreeSourceResult: Sendable {
    var sources: [RetrievedSource] = []
    /// Services that returned at least one usable item.
    var servicesUsed: [String] = []
    /// Human-readable problems ("BBC feed: network problem").
    var problems: [String] = []
}

final class APIDataSourceService: FreeSourceSearching, @unchecked Sendable {

    private let fetcher: PageFetching
    private let rss: RSSFeedService

    init(fetcher: PageFetching) {
        self.fetcher = fetcher
        self.rss = RSSFeedService(fetcher: fetcher)
    }

    /// Software → GitHub repository whose releases are the primary source of version numbers.
    static let releaseRepos: [(words: [String], repo: String, name: String)] = [
        (["swift"], "swiftlang/swift", "Swift"),
        (["swiftlint"], "realm/SwiftLint", "SwiftLint"),
        (["node", "nodejs", "node.js"], "nodejs/node", "Node.js"),
        (["kotlin"], "JetBrains/kotlin", "Kotlin"),
        (["python"], "python/cpython", "CPython"),
        (["rust"], "rust-lang/rust", "Rust"),
        (["go ", "golang"], "golang/go", "Go"),
        (["typescript"], "microsoft/TypeScript", "TypeScript"),
        (["react native"], "facebook/react-native", "React Native"),
        (["flutter"], "flutter/flutter", "Flutter"),
    ]

    func search(_ a: FreshnessAssessment, question: String, config: IntelligenceConfig, now: Date) async -> FreeSourceResult {
        var result = FreeSourceResult()
        let q = question.lowercased()

        await withTaskGroup(of: (String, Result<[RetrievedSource], Error>).self) { group in
            switch a.category {
            case .softwareVersions:
                if let repo = Self.releaseRepos.first(where: { $0.words.contains { q.contains($0) } }) {
                    group.addTask { ("GitHub releases", await Self.capture { try await self.githubReleases(repo: repo.repo, name: repo.name, now: now) }) }
                }
                group.addTask { ("RSS", await Self.capture { try await self.feeds(for: a, config: config, now: now) }) }
            case .technicalDocs:
                group.addTask { ("RSS", await Self.capture { try await self.feeds(for: a, config: config, now: now) }) }
                group.addTask { ("Official docs", await Self.capture { try await self.officialDocs(question: question, now: now) }) }
            case .breakingNews:
                group.addTask { ("RSS", await Self.capture { try await self.feeds(for: a, config: config, now: now) }) }
                if Self.isTech(q) {
                    group.addTask { ("Hacker News", await Self.capture { try await self.hackerNews(a.keywords, now: now) }) }
                }
            case .prices:
                break   // No free, reliable product-price API exists; reported as a limitation below.
            case .statistics, .generalReference, .websiteInfo:
                group.addTask { ("Wikipedia", await Self.capture { try await self.wikipedia(a.keywords, language: config.wikipediaLanguage, now: now) }) }
            case .conversational, .weather, .localTime:
                break   // handled by DirectTools
            }
            for await (service, outcome) in group {
                switch outcome {
                case .success(let items) where !items.isEmpty:
                    result.sources += items
                    if !result.servicesUsed.contains(service) { result.servicesUsed.append(service) }
                case .success:
                    continue
                case .failure(let error):
                    result.problems.append("\(service): \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
                }
            }
        }
        if a.category == .prices {
            result.problems.append("No free source can check current product prices.")
        }
        return result
    }

    private static func capture(_ body: () async throws -> [RetrievedSource]) async -> Result<[RetrievedSource], Error> {
        do { return .success(try await body()) } catch { return .failure(error) }
    }

    private static func isTech(_ q: String) -> Bool {
        ["swift", "ios", "apple", "xcode", "api", "software", "app", "ai", "google", "github", "programming", "developer", "tech"]
            .contains { q.contains($0) }
    }

    // MARK: GitHub releases

    private struct GitHubRelease: Decodable {
        var name: String?
        var tag_name: String
        var html_url: String
        var published_at: String?
        var prerelease: Bool
        var draft: Bool
        var body: String?
    }

    func githubReleases(repo: String, name: String, now: Date) async throws -> [RetrievedSource] {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=8") else { return [] }
        let raw = try await fetcher.fetchRaw(url, accept: "application/vnd.github+json", respectRobots: false)
        let releases = try JSONDecoder().decode([GitHubRelease].self, from: raw.data)
        let stable = releases.filter { !$0.draft && !$0.prerelease }.prefix(3)
        return stable.compactMap { r in
            guard let link = URL(string: r.html_url) else { return nil }
            let notes = ContentSanitizer.sanitizeText(r.body ?? "", limit: 600)
            var s = RetrievedSource(id: "", url: link, title: "\(name) release \(r.name ?? r.tag_name)",
                                    domain: "github.com/\(repo.lowercased())",
                                    publishedAt: r.published_at.flatMap(PublicationDateExtractor.parseDate),
                                    retrievedAt: now,
                                    excerpt: "Tag \(r.tag_name). " + notes.text,
                                    origin: .githubReleases, authority: .official)
            if s.publishedAt == nil { s.flag(.missingPublicationDate) }
            if !notes.injectionSignals.isEmpty { s.flag(.suspectedPromptInjection) }
            return s
        }
    }

    // MARK: RSS

    func feeds(for a: FreshnessAssessment, config: IntelligenceConfig, now: Date) async throws -> [RetrievedSource] {
        let feeds = config.rssFeeds.filter { $0.topics.contains(a.category) }
        guard !feeds.isEmpty else { return [] }
        var items: [(RSSFeedService.Feed, RSSFeedService.Item)] = []
        var lastError: Error?
        for feed in feeds.prefix(4) {
            do { items += try await rss.items(from: feed).map { (feed, $0) } } catch { lastError = error }
        }
        if items.isEmpty, let lastError { throw lastError }
        let cutoff: Date? = a.category == .breakingNews ? now.addingTimeInterval(-2 * 86_400) : nil
        // "What happened today?" has no topical keywords: show the newest headlines.
        let keywords = a.keywords.filter { !["today", "news", "happened", "latest", "headlines", "current"].contains($0) }
        let chosen = RSSFeedService.filter(items.map(\.1), keywords: keywords, newerThan: cutoff, limit: 6)
        return chosen.compactMap { item in
            guard let link = item.link, let feed = items.first(where: { $0.1 == item })?.0 else { return nil }
            var s = RetrievedSource(id: "", url: link, title: item.title,
                                    domain: (link.host ?? feed.url.host ?? "").replacingOccurrences(of: "www.", with: ""),
                                    publishedAt: item.published, updatedAt: item.updated, retrievedAt: now,
                                    excerpt: item.summary.isEmpty ? item.title : item.summary,
                                    origin: .rssFeed, authority: feed.authority)
            if item.published == nil { s.flag(.missingPublicationDate) }
            return s
        }
    }

    // MARK: Official documentation pages

    func officialDocs(question: String, now: Date) async throws -> [RetrievedSource] {
        var out: [RetrievedSource] = []
        for url in DocumentationService.officialPages(for: question).prefix(2) {
            guard let page = try? await fetcher.fetchPage(url) else { continue }
            var s = RetrievedSource(id: "", url: page.finalURL, title: page.title ?? url.host ?? url.absoluteString,
                                    domain: (page.finalURL.host ?? "").replacingOccurrences(of: "www.", with: ""),
                                    publishedAt: page.publishedAt, updatedAt: page.updatedAt, retrievedAt: page.retrievedAt,
                                    excerpt: String(page.text.prefix(1_500)), origin: .officialDocumentation, authority: .official)
            if page.publishedAt == nil { s.flag(.missingPublicationDate) }
            if page.truncated { s.flag(.contentTruncated) }
            if !page.injectionSignals.isEmpty { s.flag(.suspectedPromptInjection) }
            out.append(s)
        }
        return out
    }

    // MARK: Wikipedia

    private struct WikiSearch: Decodable {
        struct Page: Decodable { var key: String; var title: String; var description: String? }
        var pages: [Page]
    }
    private struct WikiSummary: Decodable {
        var title: String
        var extract: String?
        var timestamp: String?
        struct URLs: Decodable { struct Desktop: Decodable { var page: String? }; var desktop: Desktop? }
        var content_urls: URLs?
    }

    func wikipedia(_ keywords: [String], language: String, now: Date) async throws -> [RetrievedSource] {
        let query = keywords.prefix(8).joined(separator: " ")
        guard !query.isEmpty else { return [] }
        let lang = language.filter { $0.isLetter }.prefix(3)
        var comps = URLComponents(string: "https://\(lang).wikipedia.org/w/rest.php/v1/search/page")!
        comps.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "2")]
        guard let searchURL = comps.url else { return [] }
        let found = try JSONDecoder().decode(WikiSearch.self,
                                             from: try await fetcher.fetchRaw(searchURL, accept: "application/json", respectRobots: false).data)
        var out: [RetrievedSource] = []
        for page in found.pages.prefix(2) {
            let encoded = page.key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? page.key
            guard let summaryURL = URL(string: "https://\(lang).wikipedia.org/api/rest_v1/page/summary/\(encoded)"),
                  let raw = try? await fetcher.fetchRaw(summaryURL, accept: "application/json", respectRobots: false),
                  let summary = try? JSONDecoder().decode(WikiSummary.self, from: raw.data) else { continue }
            let link = summary.content_urls?.desktop?.page.flatMap(URL.init(string:))
                ?? URL(string: "https://\(lang).wikipedia.org/wiki/\(encoded)")!
            let text = ContentSanitizer.sanitizeText(summary.extract ?? page.description ?? "", limit: 1_500)
            guard !text.text.isEmpty else { continue }
            var s = RetrievedSource(id: "", url: link, title: "\(summary.title) – Wikipedia", domain: "\(lang).wikipedia.org",
                                    publishedAt: nil,
                                    // Wikipedia's timestamp is the last edit, so it is an update date, not publication.
                                    updatedAt: summary.timestamp.flatMap(PublicationDateExtractor.parseDate),
                                    retrievedAt: now, excerpt: text.text, origin: .wikipedia, authority: .reputable)
            s.flag(.missingPublicationDate)
            if !text.injectionSignals.isEmpty { s.flag(.suspectedPromptInjection) }
            out.append(s)
        }
        return out
    }

    // MARK: Hacker News

    private struct HNResponse: Decodable {
        struct Hit: Decodable { var title: String?; var url: String?; var created_at: String?; var objectID: String; var points: Int? }
        var hits: [Hit]
    }

    func hackerNews(_ keywords: [String], now: Date) async throws -> [RetrievedSource] {
        let since = Int(now.addingTimeInterval(-3 * 86_400).timeIntervalSince1970)
        var comps = URLComponents(string: "https://hn.algolia.com/api/v1/search")!
        comps.queryItems = [URLQueryItem(name: "query", value: keywords.prefix(6).joined(separator: " ")),
                            URLQueryItem(name: "tags", value: "story"),
                            URLQueryItem(name: "numericFilters", value: "created_at_i>\(since)"),
                            URLQueryItem(name: "hitsPerPage", value: "5")]
        guard let url = comps.url else { return [] }
        let decoded = try JSONDecoder().decode(HNResponse.self,
                                               from: try await fetcher.fetchRaw(url, accept: "application/json", respectRobots: false).data)
        return decoded.hits.compactMap { hit in
            guard let title = hit.title, let link = URL(string: hit.url ?? "https://news.ycombinator.com/item?id=\(hit.objectID)") else { return nil }
            let clean = ContentSanitizer.sanitizeText(title, limit: 300).text
            return RetrievedSource(id: "", url: link, title: clean,
                                   domain: (link.host ?? "news.ycombinator.com").replacingOccurrences(of: "www.", with: ""),
                                   publishedAt: hit.created_at.flatMap(PublicationDateExtractor.parseDate),
                                   retrievedAt: now,
                                   excerpt: "Hacker News story: \(clean)" + (hit.points.map { " (\($0) points)" } ?? ""),
                                   origin: .hackerNews, authority: .community)
        }
    }

    // MARK: Currency (reuses GeminiCurrency)

    /// "How much is 100 USD in BHD right now?" → a structured, dated rate. Nil when no pair is found.
    static func currencySource(for question: String, now: Date) async -> RetrievedSource? {
        let codes = question.uppercased().components(separatedBy: CharacterSet.letters.inverted)
            .filter { $0.count == 3 && GeminiCurrency.isCode($0) }
        guard codes.count >= 2 else { return nil }
        let amount = question.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
            .compactMap(Double.init).first(where: { $0 > 0 }) ?? 1
        guard let quote = try? await GeminiCurrency.convert(GeminiCurrency.Request(amount: amount, from: codes[0], to: codes[1])),
              let url = URL(string: "https://www.exchangerate-api.com/") else { return nil }
        var s = RetrievedSource(id: "", url: url, title: "Exchange rate \(codes[0]) → \(codes[1])", domain: "exchangerate-api.com",
                                publishedAt: quote.updated, retrievedAt: now,
                                excerpt: quote.formatted.replacingOccurrences(of: "**", with: ""),
                                origin: .currencyAPI, authority: .primary)
        if quote.updated == nil { s.flag(.missingPublicationDate) }
        return s
    }
}
