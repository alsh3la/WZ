//
//  WebsiteFetchService.swift
//  Retrieval — the ONLY way Live Intelligence touches arbitrary URLs.
//
//  Every fetch: URLValidator (static + DNS) → robots.txt (pages and feeds) → per-host pacing →
//  timeout → redirect re-validation (max 5) → content-type allow-list → size cap → sanitising.
//  No cookies, no credentials, no JavaScript, no attempt to get past logins, paywalls or CAPTCHAs:
//  a 401/403/429 or a challenge page is reported, not retried around.
//

import Foundation

protocol PageFetching: Sendable {
    func fetchPage(_ url: URL) async throws -> WebsiteFetchService.Page
    func fetchRaw(_ url: URL, accept: String, respectRobots: Bool) async throws -> WebsiteFetchService.Raw
    func resolveRedirect(_ url: URL) async -> URL?
    /// robots.txt check for a page Grim is about to read (also used by the browser agent).
    func robotsPermit(_ url: URL) async -> Bool
}

extension PageFetching {
    func robotsPermit(_ url: URL) async -> Bool { true }
}

final class WebsiteFetchService: PageFetching, @unchecked Sendable {

    struct Limits: Sendable {
        var timeout: TimeInterval = 12
        var maxBytes = 1_500_000
        var maxRedirects = 5
        var maxTextChars = 8_000
    }

    struct Raw: Sendable {
        var data: Data
        var finalURL: URL
        var contentType: String
        var textEncoding: String.Encoding
        var lastModified: Date?
    }

    struct Page: Sendable, Equatable {
        var requestedURL: URL
        var finalURL: URL
        var title: String?
        var text: String
        var truncated: Bool
        var publishedAt: Date?
        var updatedAt: Date?
        var retrievedAt: Date
        var injectionSignals: [String]
    }

    enum FetchError: LocalizedError, Equatable {
        case invalidURL(String)
        case blockedByRobots
        case rateLimited
        case accessDenied(Int)
        case httpStatus(Int)
        case unsupportedContentType(String)
        case tooLarge
        case tooManyRedirects
        case network(String)

        var errorDescription: String? {
            switch self {
            case .invalidURL(let m):              return m
            case .blockedByRobots:                return "The site’s robots.txt asks automated tools not to read this page."
            case .rateLimited:                    return "Too many requests to this site; try again shortly."
            case .accessDenied(let c):            return "The site refused access (\(c)). Pages behind logins or bot checks aren’t read."
            case .httpStatus(let c):              return "The site answered with an error (\(c))."
            case .unsupportedContentType(let t):  return "Unsupported content type (\(t))."
            case .tooLarge:                       return "The page is too large to read."
            case .tooManyRedirects:               return "The link redirects too many times."
            case .network(let m):                 return "Network problem: \(m)"
            }
        }
    }

    static let userAgent = "Mozilla/5.0 (compatible; GrimBot/1.0; on-device assistant)"
    static let robotsToken = "grimbot"

    private let validator: URLValidator
    private let limits: Limits
    private let limiter: HostRateLimiter
    private let session: URLSession
    private let robots = RobotsCache()

    init(validator: URLValidator = URLValidator(), limits: Limits = Limits(), limiter: HostRateLimiter = .shared) {
        self.validator = validator
        self.limits = limits
        self.limiter = limiter
        let config = URLSessionConfiguration.ephemeral          // no cookies or cache shared with the browser
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = limits.timeout
        config.timeoutIntervalForResource = limits.timeout * 2
        config.httpMaximumConnectionsPerHost = 2
        config.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        self.session = URLSession(configuration: config)
    }

    // MARK: Pages

    func fetchPage(_ url: URL) async throws -> Page {
        let raw = try await fetchRaw(url, accept: "text/html,application/xhtml+xml,text/plain;q=0.8", respectRobots: true)
        let html = String(data: raw.data, encoding: raw.textEncoding) ?? String(decoding: raw.data, as: UTF8.self)
        let isHTML = raw.contentType.contains("html")
        let dates: (published: Date?, updated: Date?) = isHTML ? PublicationDateExtractor.extract(fromHTML: html) : (nil, nil)
        let sanitized = isHTML ? ContentSanitizer.sanitizeHTML(html, limit: limits.maxTextChars)
                               : ContentSanitizer.sanitizeText(html, limit: limits.maxTextChars)
        return Page(requestedURL: url, finalURL: raw.finalURL,
                    title: isHTML ? ContentSanitizer.htmlTitle(html) : nil,
                    text: sanitized.text, truncated: sanitized.truncated,
                    publishedAt: dates.published, updatedAt: dates.updated,
                    retrievedAt: Date(), injectionSignals: sanitized.injectionSignals)
    }

    // MARK: Raw (feeds, JSON APIs)

    func fetchRaw(_ url: URL, accept: String, respectRobots: Bool) async throws -> Raw {
        switch await validator.validateResolving(url) {
        case .failure(let r): throw FetchError.invalidURL(r.errorDescription ?? "Blocked URL")
        case .success: break
        }
        guard let host = url.host else { throw FetchError.invalidURL("No host") }
        if respectRobots, !(await robotsAllow(url)) { throw FetchError.blockedByRobots }
        do { try await limiter.acquire(host: host) } catch { throw FetchError.rateLimited }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: limits.timeout)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false

        let guardDelegate = RedirectGuard(validator: validator, maxRedirects: limits.maxRedirects)
        let started: (URLSession.AsyncBytes, URLResponse)
        do {
            started = try await session.bytes(for: request, delegate: guardDelegate)
        } catch {
            if guardDelegate.rejected { throw FetchError.tooManyRedirects }
            if error is CancellationError { throw error }
            throw FetchError.network((error as? URLError)?.localizedDescription ?? error.localizedDescription)
        }
        let (bytes, response) = started
        guard let http = response as? HTTPURLResponse else { throw FetchError.network("no HTTP response") }
        // A redirect hop that failed validation (or one too many) ends as an unfollowed 3xx.
        if guardDelegate.rejected { throw FetchError.tooManyRedirects }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403, 407, 451: throw FetchError.accessDenied(http.statusCode)
        case 429: throw FetchError.rateLimited
        default:  throw FetchError.httpStatus(http.statusCode)
        }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let allowed = ["text/html", "application/xhtml+xml", "text/plain", "application/json", "application/rss+xml",
                       "application/atom+xml", "application/xml", "text/xml", "application/feed+json"]
        guard contentType.isEmpty || allowed.contains(where: { contentType.contains($0) }) else {
            throw FetchError.unsupportedContentType(contentType)
        }
        if http.expectedContentLength > Int64(limits.maxBytes) { throw FetchError.tooLarge }

        var data = Data()
        data.reserveCapacity(min(Int(max(http.expectedContentLength, 0)), limits.maxBytes))
        for try await byte in bytes {
            data.append(byte)
            if data.count > limits.maxBytes { throw FetchError.tooLarge }
        }

        var encoding = String.Encoding.utf8
        if let name = http.textEncodingName {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId {
                encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
            }
        }
        let lastModified = http.value(forHTTPHeaderField: "Last-Modified").flatMap(PublicationDateExtractor.parseHTTPDate)
        return Raw(data: data, finalURL: http.url ?? url, contentType: contentType, textEncoding: encoding, lastModified: lastModified)
    }

    // MARK: Redirect resolution (Google grounding links)

    /// Reads the Location of a redirect without following it, e.g. a vertexaisearch.cloud.google.com
    /// grounding link → the publisher URL. Returns nil when there is no valid redirect.
    func resolveRedirect(_ url: URL) async -> URL? {
        guard validator.isAllowed(url), let host = url.host else { return nil }
        try? await limiter.acquire(host: host)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "GET"
        let stopper = RedirectGuard(validator: validator, maxRedirects: 0)
        guard let result = try? await session.data(for: request, delegate: stopper),
              let location = stopper.lastRefusedLocation ?? (result.1 as? HTTPURLResponse)?.url,
              location != url, validator.isAllowed(location) else { return nil }
        return location
    }

    // MARK: robots.txt

    func robotsPermit(_ url: URL) async -> Bool { await robotsAllow(url) }

    private func robotsAllow(_ url: URL) async -> Bool {
        guard let host = url.host?.lowercased(), let scheme = url.scheme else { return false }
        if let cached = await robots.rules(for: host) { return cached.allows(path: Self.pathAndQuery(url)) }
        var rules = RobotsRules.allowAll
        if let robotsURL = URL(string: "\(scheme)://\(host)/robots.txt") {
            do {
                let raw = try await fetchRaw(robotsURL, accept: "text/plain", respectRobots: false)
                rules = RobotsRules.parse(String(decoding: raw.data.prefix(500_000), as: UTF8.self), agent: Self.robotsToken)
            } catch FetchError.httpStatus(let code) where (400..<500).contains(code) {
                rules = .allowAll                     // RFC 9309: 4xx → no restrictions
            } catch FetchError.accessDenied {
                rules = .allowAll                     // 401/403 on robots.txt is also "unavailable" (4xx)
            } catch FetchError.unsupportedContentType {
                rules = .allowAll
            } catch {
                rules = .disallowAll                  // 5xx / unreachable → assume complete disallow
            }
        }
        await robots.set(rules, for: host)
        return rules.allows(path: Self.pathAndQuery(url))
    }

    static func pathAndQuery(_ url: URL) -> String {
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = comps?.percentEncodedPath.isEmpty == false ? comps!.percentEncodedPath : "/"
        if let q = comps?.percentEncodedQuery { return path + "?" + q }
        return path
    }
}

// MARK: - Redirect guard

/// Re-validates every redirect hop and caps the number of hops.
final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let validator: URLValidator
    private let maxRedirects: Int
    private let lock = NSLock()
    private var count = 0
    private var _rejected = false
    private var _lastRefused: URL?

    init(validator: URLValidator, maxRedirects: Int) {
        self.validator = validator
        self.maxRedirects = maxRedirects
    }

    var rejected: Bool { lock.lock(); defer { lock.unlock() }; return _rejected }
    var lastRefusedLocation: URL? { lock.lock(); defer { lock.unlock() }; return _lastRefused }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        lock.lock()
        count += 1
        let tooMany = count > maxRedirects
        let next = request.url
        let ok = next.map { validator.isAllowed($0) } ?? false
        if tooMany || !ok {
            _lastRefused = ok ? next : nil
            // With maxRedirects == 0 the caller only wants the Location; that is not an error.
            if !ok || maxRedirects > 0 { _rejected = true }
        }
        lock.unlock()
        completionHandler(tooMany || !ok ? nil : request)
    }
}

// MARK: - robots.txt

struct RobotsRules: Sendable, Equatable {
    struct Rule: Sendable, Equatable { var allow: Bool; var pattern: String }
    var rules: [Rule]

    static let allowAll = RobotsRules(rules: [])
    static let disallowAll = RobotsRules(rules: [Rule(allow: false, pattern: "/")])

    /// RFC 9309 parsing: the group for our product token if present, otherwise `*`.
    static func parse(_ text: String, agent: String) -> RobotsRules {
        var groups: [(agents: [String], rules: [Rule])] = []
        var currentAgents: [String] = []
        var currentRules: [Rule] = []
        var lastWasAgent = false

        func flush() {
            if !currentAgents.isEmpty { groups.append((currentAgents, currentRules)) }
            currentAgents = []; currentRules = []
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            guard let colon = line.firstIndex(of: ":") else { continue }
            let field = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch field {
            case "user-agent":
                if !lastWasAgent { flush() }
                currentAgents.append(value.lowercased())
                lastWasAgent = true
            case "allow", "disallow":
                lastWasAgent = false
                guard !currentAgents.isEmpty else { continue }
                if field == "disallow" && value.isEmpty { continue }      // empty Disallow = allow all
                currentRules.append(Rule(allow: field == "allow", pattern: value))
            default:
                lastWasAgent = false
            }
        }
        flush()

        let token = agent.lowercased()
        let specific = groups.filter { $0.agents.contains { $0 != "*" && token.hasPrefix($0) } }
        let chosen = specific.isEmpty ? groups.filter { $0.agents.contains("*") } : specific
        return RobotsRules(rules: chosen.flatMap(\.rules))
    }

    /// Longest matching pattern wins; Allow wins a tie.
    func allows(path: String) -> Bool {
        var best: Rule?
        for rule in rules where Self.matches(pattern: rule.pattern, path: path) {
            if let b = best {
                if rule.pattern.count > b.pattern.count || (rule.pattern.count == b.pattern.count && rule.allow) { best = rule }
            } else {
                best = rule
            }
        }
        return best?.allow ?? true
    }

    static func matches(pattern: String, path: String) -> Bool {
        guard !pattern.isEmpty else { return false }
        var p = pattern
        let anchored = p.hasSuffix("$")
        if anchored { p.removeLast() }
        let pieces = p.components(separatedBy: "*")
        var index = path.startIndex
        for (i, piece) in pieces.enumerated() {
            if piece.isEmpty { continue }
            if i == 0 {
                guard path[index...].hasPrefix(piece) else { return false }
                index = path.index(index, offsetBy: piece.count)
            } else {
                guard let r = path.range(of: piece, range: index..<path.endIndex) else { return false }
                index = r.upperBound
            }
        }
        if anchored {
            if pieces.last?.isEmpty == true { return true }          // pattern ended with "*$"
            return index == path.endIndex
        }
        return true
    }
}

actor RobotsCache {
    private var store: [String: (rules: RobotsRules, at: Date)] = [:]
    func rules(for host: String) -> RobotsRules? {
        guard let e = store[host], Date().timeIntervalSince(e.at) < 86_400 else { return nil }
        return e.rules
    }
    func set(_ rules: RobotsRules, for host: String) { store[host] = (rules, Date()) }
}

// MARK: - Publication dates

/// Reads dates the PUBLISHER states. Retrieval time is never used as a publication date.
enum PublicationDateExtractor {

    static func extract(fromHTML html: String) -> (published: Date?, updated: Date?) {
        let head = String(html.prefix(400_000))
        let publishedKeys = ["article:published_time", "og:published_time", "datePublished", "date", "dc.date",
                             "dc.date.issued", "dcterms.created", "pubdate", "publish-date", "sailthru.date", "parsely-pub-date"]
        let updatedKeys = ["article:modified_time", "og:updated_time", "dateModified", "last-modified", "dcterms.modified"]
        let published = metaDate(in: head, keys: publishedKeys) ?? jsonLDDate(in: head, key: "datePublished") ?? timeTagDate(in: head)
        let updated = metaDate(in: head, keys: updatedKeys) ?? jsonLDDate(in: head, key: "dateModified")
        return (published, updated)
    }

    private static func metaDate(in html: String, keys: [String]) -> Date? {
        for key in keys {
            let k = NSRegularExpression.escapedPattern(for: key)
            let patterns = [
                #"<meta[^>]+(?:property|name|itemprop)\s*=\s*["']"# + k + #"["'][^>]*content\s*=\s*["']([^"']+)["']"#,
                #"<meta[^>]+content\s*=\s*["']([^"']+)["'][^>]*(?:property|name|itemprop)\s*=\s*["']"# + k + #"["']"#,
            ]
            for p in patterns {
                if let s = firstGroup(p, in: html), let d = parseDate(s) { return d }
            }
        }
        return nil
    }

    private static func jsonLDDate(in html: String, key: String) -> Date? {
        firstGroup(#""\#(key)"\s*:\s*"([^"]+)""#, in: html).flatMap(parseDate)
    }

    private static func timeTagDate(in html: String) -> Date? {
        firstGroup(#"<time[^>]+(?:pubdate|itemprop\s*=\s*["']datePublished["'])[^>]*datetime\s*=\s*["']([^"']+)["']"#, in: html)
            .flatMap(parseDate)
    }

    private static func firstGroup(_ pattern: String, in s: String) -> String? {
        guard let r = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let range = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[range]).trimmingCharacters(in: .whitespaces)
    }

    static func parseDate(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let iso = ISO8601DateFormatter()
        for opts: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime], [.withFullDate]] {
            iso.formatOptions = opts
            if let d = iso.date(from: t) { return d }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd",
                       "EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z", "MMMM d, yyyy"] {
            f.dateFormat = format
            if let d = f.date(from: t) { return d }
        }
        return nil
    }

    static func parseHTTPDate(_ s: String) -> Date? { parseDate(s) }
}
