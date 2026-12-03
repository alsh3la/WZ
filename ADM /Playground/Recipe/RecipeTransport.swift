//
//  RecipeTransport.swift
//  Addon Playground — Stage 2 (tasks 2.3, 2.7)
//
//  How a resolved request reaches a server:
//    • LiveTransport     URLSession, per-recipe cookie jar, manual redirects
//    • FixtureTransport  replays recorded responses (HAR or Playground drafts) — no network
//

import Foundation

// MARK: - Request / response

struct ResolvedRequest: Sendable {
    var method: String
    var url: URL
    var headers: [String: String]
    var body: Data?
    var timeout: TimeInterval
}

struct ResolvedResponse: Sendable {
    var status: Int
    var url: URL
    /// Lower-cased names.
    var headers: [String: String]
    var body: Data

    var text: String {
        if let ct = headers["content-type"], let r = ct.lowercased().range(of: "charset=") {
            var name = String(ct.lowercased()[r.upperBound...])
            name = name.components(separatedBy: ";").first?.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) ?? name
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId {
                let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if let s = String(data: body, encoding: enc) { return s }
            }
        }
        return String(data: body, encoding: .utf8) ?? String(data: body, encoding: .isoLatin1) ?? ""
    }
}

protocol RecipeTransport: Sendable {
    func send(_ request: ResolvedRequest) async throws -> ResolvedResponse
}

// MARK: - Cookie jar

actor CookieJar {
    private var cookies: [HTTPCookie] = []

    init(seed: [CookieSnapshot] = []) {
        cookies = seed.compactMap { s in
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: s.name, .value: s.value, .domain: s.domain,
                .path: s.path.isEmpty ? "/" : s.path
            ]
            if s.isSecure { props[.secure] = "TRUE" }
            if let e = s.expires { props[.expires] = e }
            return HTTPCookie(properties: props)
        }
    }

    func header(for url: URL) -> String? {
        let host = url.host?.lowercased() ?? ""
        let path = url.path.isEmpty ? "/" : url.path
        let secure = url.scheme == "https"
        let now = Date()
        let matching = cookies.filter { c in
            var domain = c.domain.lowercased()
            let isDomainCookie = domain.hasPrefix(".")
            if isDomainCookie { domain.removeFirst() }
            let domainOK = isDomainCookie ? (host == domain || host.hasSuffix("." + domain)) : host == domain
            let cp = c.path.isEmpty ? "/" : c.path
            let prefix = cp.hasSuffix("/") ? cp : cp + "/"
            let pathOK = path == cp || path.hasPrefix(prefix)
            return domainOK && pathOK && (c.expiresDate.map { $0 > now } ?? true) && (!c.isSecure || secure)
        }
        .sorted { $0.path.count > $1.path.count }
        guard !matching.isEmpty else { return nil }
        return matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    func store(from response: HTTPURLResponse, url: URL) {
        var fields: [String: String] = [:]
        for (k, v) in response.allHeaderFields {
            if let k = k as? String, let v = v as? String { fields[k] = v }
        }
        for c in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
            cookies.removeAll { $0.name == c.name && $0.domain == c.domain && $0.path == c.path }
            if c.expiresDate.map({ $0 > Date() }) ?? true { cookies.append(c) }
        }
    }
}

// MARK: - Live transport

final class LiveTransport: RecipeTransport, @unchecked Sendable {

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)   // we follow redirects ourselves so every hop's cookies are kept
        }
    }

    private let session: URLSession
    private let jar: CookieJar
    private let maxRedirects = 10

    init(seedCookies: [CookieSnapshot] = []) {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: c)
        jar = CookieJar(seed: seedCookies)
    }

    /// One session per transport: release it with the transport (it was never invalidated).
    deinit { session.finishTasksAndInvalidate() }

    func send(_ request: ResolvedRequest) async throws -> ResolvedResponse {
        var req = request
        var hops = 0
        while true {
            var ur = URLRequest(url: req.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: req.timeout)
            ur.httpMethod = req.method
            ur.httpShouldHandleCookies = false
            ur.httpBody = req.body
            for (k, v) in req.headers { ur.setValue(v, forHTTPHeaderField: k) }
            if !req.headers.keys.contains(where: { $0.lowercased() == "cookie" }),
               let cookie = await jar.header(for: req.url) {
                ur.setValue(cookie, forHTTPHeaderField: "Cookie")
            }

            let (data, response) = try await session.data(for: ur, delegate: NoRedirect())
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            await jar.store(from: http, url: req.url)

            var headers: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                if let k = k as? String, let v = v as? String { headers[k.lowercased()] = v }
            }

            if (300...399).contains(http.statusCode), http.statusCode != 304,
               let location = headers["location"],
               let next = URL(string: location, relativeTo: req.url)?.absoluteURL,
               hops < maxRedirects {
                hops += 1
                if [301, 302, 303].contains(http.statusCode), !["GET", "HEAD"].contains(req.method) {
                    req.method = "GET"
                    req.body = nil
                    req.headers = req.headers.filter { !["content-type", "content-length"].contains($0.key.lowercased()) }
                }
                if next.host?.lowercased() != req.url.host?.lowercased() {
                    // Another host: never forward credentials meant for the first one (cookies come from the jar).
                    let secret: Set<String> = ["cookie", "authorization", "proxy-authorization"]
                    req.headers = req.headers.filter { !secret.contains($0.key.lowercased()) }
                }
                req.url = next
                continue
            }
            return ResolvedResponse(status: http.statusCode, url: req.url, headers: headers, body: data)
        }
    }
}

// MARK: - Fixture transport

struct FixtureEntry: Sendable {
    var method: String
    var url: String
    var status: Int
    var headers: [String: String]
    var body: Data
    var requestBody: String?

    init(method: String = "GET", url: String, status: Int = 200,
         headers: [String: String] = [:], body: String, requestBody: String? = nil) {
        self.method = method.uppercased(); self.url = url; self.status = status
        self.headers = headers; self.body = Data(body.utf8); self.requestBody = requestBody
    }

    init(method: String, url: String, status: Int, headers: [String: String], data: Data, requestBody: String?) {
        self.method = method.uppercased(); self.url = url; self.status = status
        self.headers = headers; self.body = data; self.requestBody = requestBody
    }
}

/// Serves recorded responses. A request matches by method + URL; query parameters are
/// compared as a sorted set, and volatile ones (`_`, `t`, `ts`, `cb`, …) are ignored.
final class FixtureTransport: RecipeTransport, @unchecked Sendable {

    let entries: [FixtureEntry]
    let ignoredQueryKeys: Set<String>
    private let lock = NSLock()
    private var served: [String] = []

    init(entries: [FixtureEntry],
         ignoredQueryKeys: Set<String> = ["_", "t", "ts", "timestamp", "nonce", "cb", "rnd"]) {
        self.entries = entries
        self.ignoredQueryKeys = ignoredQueryKeys
    }

    /// "METHOD url" of every request served, in order (for assertions in tests).
    var requestLog: [String] { lock.lock(); defer { lock.unlock() }; return served }

    func send(_ request: ResolvedRequest) async throws -> ResolvedResponse {
        let key = canonical(request.url)
        let candidates = entries.filter { $0.method == request.method.uppercased() && canonical(URL(string: $0.url)) == key }
        var hit = candidates.first
        if candidates.count > 1, let body = request.body.flatMap({ String(data: $0, encoding: .utf8) }) {
            hit = candidates.first { $0.requestBody == body } ?? hit
        }
        guard let entry = hit else {
            throw RecipeError.fixtureMiss(method: request.method, url: request.url.absoluteString)
        }
        lock.lock(); served.append("\(request.method) \(request.url.absoluteString)"); lock.unlock()
        var headers: [String: String] = [:]
        for (k, v) in entry.headers { headers[k.lowercased()] = v }
        return ResolvedResponse(status: entry.status, url: request.url, headers: headers, body: entry.body)
    }

    private func canonical(_ url: URL?) -> String {
        guard let url, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "" }
        c.fragment = nil
        c.scheme = c.scheme?.lowercased()
        c.host = c.host?.lowercased()
        if c.path.isEmpty { c.path = "/" }
        let items = (c.queryItems ?? [])
            .filter { !ignoredQueryKeys.contains($0.name) }
            .sorted { ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "") }
        c.queryItems = items.isEmpty ? nil : items
        return c.string ?? ""
    }

    // MARK: HAR

    /// Loads a HAR 1.2 file (as exported by the inspector or any browser).
    static func fromHAR(_ data: Data) throws -> FixtureTransport {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let log = root["log"] as? [String: Any],
              let raw = log["entries"] as? [[String: Any]] else {
            throw RecipeError.badFixture("not a HAR file")
        }
        func headers(_ any: Any?) -> [String: String] {
            var out: [String: String] = [:]
            for h in (any as? [[String: Any]]) ?? [] {
                if let n = h["name"] as? String, let v = h["value"] as? String { out[n] = v }
            }
            return out
        }
        var entries: [FixtureEntry] = []
        for e in raw {
            guard let req = e["request"] as? [String: Any], let res = e["response"] as? [String: Any],
                  let url = req["url"] as? String else { continue }
            let content = res["content"] as? [String: Any]
            var body = Data((content?["text"] as? String ?? "").utf8)
            if (content?["encoding"] as? String) == "base64",
               let decoded = Data(base64Encoded: content?["text"] as? String ?? "") { body = decoded }
            entries.append(FixtureEntry(
                method: (req["method"] as? String) ?? "GET", url: url,
                status: (res["status"] as? Int) ?? 200, headers: headers(res["headers"]),
                data: body, requestBody: (req["postData"] as? [String: Any])?["text"] as? String))
        }
        return FixtureTransport(entries: entries)
    }
}

// MARK: - Recordings first, live on a miss

/// Preview transport: replays a recording when there is one; a request nobody recorded
/// (another title's page, page 2, an episode you never opened) goes out for real.
final class FallbackTransport: RecipeTransport, @unchecked Sendable {
    let primary: RecipeTransport
    let fallback: RecipeTransport

    init(primary: RecipeTransport, fallback: RecipeTransport) {
        self.primary = primary
        self.fallback = fallback
    }

    func send(_ request: ResolvedRequest) async throws -> ResolvedResponse {
        do {
            return try await primary.send(request)
        } catch let error as RecipeError {
            if case .fixtureMiss = error { return try await fallback.send(request) }
            throw error
        }
    }
}

// MARK: - Bridge from Stage 1 (drafts → fixtures)

@MainActor
extension FixtureTransport {
    /// Every pinned step's recorded response becomes a fixture.
    static func from(draft: RecipeDraft, recorder: PlaygroundRecorder = .shared) -> FixtureTransport {
        FixtureTransport(entries: draft.steps.map { step in
            let ex = step.exchange
            return FixtureEntry(method: ex.method, url: ex.url, status: ex.status ?? 200,
                                headers: ex.responseHeaders, body: recorder.body(of: ex) ?? "",
                                requestBody: ex.requestBody)
        })
    }
}
