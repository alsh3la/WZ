//
//  PluginManifest.swift
//  Grim
//
//  Created by rs on 22/10/2026.
//


//
//  PluginRuntime.swift
//  Grim
//
//  Nuvio-style provider repositories ("plugins"): a repo's manifest.json lists scrapers
//  (providers/xyz.js). Each scraper is a JavaScript file exporting
//      getStreams(tmdbId, mediaType, season, episode) -> Promise<[{ name, title, url, quality, headers }]>
//  and runs here inside JavaScriptCore with a small browser-like runtime (plugin-polyfills.js:
//  fetch over URLSession, URL, Buffer, cheerio, crypto-js, timers). Needs plugin-polyfills.js
//  in the app target (Copy Bundle Resources).
//
//  Plugin streams are never mixed into the normal source list: PlaybackEngine loads them on
//  demand (Player > Options > Sources > Plugins).
//

import Foundation
import JavaScriptCore

// MARK: - Models

struct PluginManifest: Decodable, Sendable {
    struct Scraper: Decodable, Sendable, Identifiable, Hashable {
        let id: String
        let name: String
        let description: String?
        let version: String?
        let filename: String
        let supportedTypes: [String]?
        let enabled: Bool?
        let disabledPlatforms: [String]?
        let logo: String?
    }

    let name: String?
    let version: String?
    /// One odd scraper entry can't discard the whole list.
    let providers: [Scraper]

    private enum CodingKeys: String, CodingKey { case name, version, scrapers }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        version = try? c.decodeIfPresent(String.self, forKey: .version)
        providers = try c.decode([Lossy<Scraper>].self, forKey: .scrapers).compactMap(\.value)
    }
}

/// One provider of one repo, with the user's on/off choice applied.
struct PluginScraperInfo: Identifiable, Hashable, Sendable {
    let repo: URL
    let scraper: PluginManifest.Scraper
    var enabled: Bool
    var id: String { "\(repo.absoluteString)|\(scraper.id)" }
    /// False for providers the repo marks as not working on iOS.
    var supported: Bool { !PluginHost.disabledOnIOS(scraper) }
}

enum PluginError: LocalizedError {
    case missingPolyfills

    var errorDescription: String? {
        switch self {
        case .missingPolyfills:
            return "plugin-polyfills.js is missing from the app. Add it to the target (Copy Bundle Resources)."
        }
    }
}

/// Why the plugin `fetch` bridge refused a request (reported to the script as `{ error }`).
enum PluginFetchError: LocalizedError {
    case tooLarge
    case blockedHost

    var errorDescription: String? {
        switch self {
        case .tooLarge: return "Response too large"
        case .blockedHost: return "Local network addresses are not allowed"
        }
    }
}

// MARK: - Host

actor PluginHost {
    static let shared = PluginHost()

    /// Returns the user's TMDB API key / read token. Set once at launch, e.g. in StreamingHub.init:
    /// `PluginHost.tmdbKeyProvider = { TMDBStore.shared.<your key property> }`
    @MainActor static var tmdbKeyProvider: () -> String? = { nil }

    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 25
        return URLSession(configuration: c)
    }()
    private let runner = PluginJSRunner()
    private var manifests: [URL: (at: Date, value: PluginManifest)] = [:]
    private var scripts: [String: (at: Date, text: String)] = [:]
    private var tmdbCache: [String: (id: String, type: String)] = [:]

    private static let polyfillSource: String? = {
        guard let url = Bundle.main.url(forResource: "plugin-polyfills", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    static func polyfillsAvailable() -> Bool { polyfillSource != nil }

    // MARK: Link handling

    /// Accepts a manifest link, a GitHub "blob" link, or a bare github.com/user/repo (main branch).
    static func normalizeRepo(_ text: String) throws -> URL {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = URLComponents(string: s.contains("://") ? s : "https://" + s),
           c.host?.lowercased() == "github.com" {
            let parts = c.path.split(separator: "/").map(String.init)
            if parts.count >= 5, parts[2] == "blob" {
                return try QrmziClient.normalize("https://raw.githubusercontent.com/\(parts[0])/\(parts[1])/\(parts[3...].joined(separator: "/"))")
            }
            if parts.count == 2 {
                return try QrmziClient.normalize("https://raw.githubusercontent.com/\(parts[0])/\(parts[1])/refs/heads/main/manifest.json")
            }
        }
        return try QrmziClient.normalize(s)
    }

    // MARK: Provider state (per-provider on/off, kept on this device)

    static func scraperState() -> [String: Bool] {
        GrimStore.shared.load([String: Bool].self, .pluginProviders) ?? [:]
    }

    static func stateKey(_ repo: URL, _ id: String) -> String { repo.absoluteString + "|" + id }

    static func setScraperEnabled(_ repo: URL, _ id: String, _ on: Bool) {
        var state = scraperState()
        state[stateKey(repo, id)] = on
        GrimStore.shared.save(state, .pluginProviders)
    }

    static func disabledOnIOS(_ s: PluginManifest.Scraper) -> Bool {
        (s.disabledPlatforms ?? []).contains { $0.lowercased() == "ios" }
    }

    static func eligible(_ s: PluginManifest.Scraper, repo: URL, mediaType: String, state: [String: Bool]) -> Bool {
        if disabledOnIOS(s) { return false }
        if let types = s.supportedTypes, !types.isEmpty, !types.contains(mediaType) { return false }
        return state[stateKey(repo, s.id)] ?? (s.enabled ?? true)
    }

    // MARK: Manifest and scripts

    func manifest(_ url: URL, refresh: Bool = false) async throws -> PluginManifest {
        if !refresh, let hit = manifests[url], Date().timeIntervalSince(hit.at) < 3600 { return hit.value }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw AddonError.http(http.statusCode) }
        let m = try JSONDecoder().decode(PluginManifest.self, from: data)
        manifests[url] = (Date(), m)
        return m
    }

    private func scriptText(repo: URL, scraper: PluginManifest.Scraper) async throws -> String {
        let key = "\(repo.absoluteString)|\(scraper.id)|\(scraper.version ?? "")"
        if let hit = scripts[key], Date().timeIntervalSince(hit.at) < 6 * 3600 { return hit.text }
        guard let url = URL(string: scraper.filename, relativeTo: repo)?.absoluteURL else { throw AddonError.badURL }
        let (data, resp) = try await session.data(from: url)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw AddonError.http(http.statusCode) }
        let text = String(decoding: data, as: UTF8.self)
        scripts[key] = (Date(), text)
        return text
    }

    // MARK: TMDB id (the scrapers work on TMDB ids; the app's titles carry IMDb ids)

    func tmdbTarget(for episode: Episode) async -> (id: String, type: String)? {
        let preferTV = ["series", "tv", "anime"].contains(episode.type.lowercased())
        let preferred = preferTV ? "tv" : "movie"
        let raw = episode.mediaID

        if raw.hasPrefix("tmdb:") {
            let parts = raw.split(separator: ":")
            return parts.count >= 2 ? (String(parts[1]), preferred) : nil
        }
        guard raw.hasPrefix("tt"), let imdb = raw.split(separator: ":").first.map(String.init) else { return nil }

        let cacheKey = imdb + "|" + preferred
        if let hit = tmdbCache[cacheKey] { return hit }
        guard let key = await MainActor.run(body: { PluginHost.tmdbKeyProvider() }), !key.isEmpty else { return nil }

        var comps = URLComponents(string: "https://api.themoviedb.org/3/find/\(imdb)")!
        var items = [URLQueryItem(name: "external_source", value: "imdb_id")]
        let isToken = key.count > 40   // v4 read token vs v3 key
        if !isToken { items.append(URLQueryItem(name: "api_key", value: key)) }
        comps.queryItems = items
        var req = URLRequest(url: comps.url!, timeoutInterval: 15)
        if isToken { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        guard let (data, _) = try? await session.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

        func first(_ k: String) -> Int? { (obj[k] as? [[String: Any]])?.first?["id"] as? Int }
        let order = preferTV ? [("tv_results", "tv"), ("movie_results", "movie")]
                             : [("movie_results", "movie"), ("tv_results", "tv")]
        for (k, type) in order {
            if let id = first(k) {
                let found = (String(id), type)
                tmdbCache[cacheKey] = found
                return found
            }
        }
        return nil
    }

    // MARK: Run one provider

    func streams(repo: URL, scraper: PluginManifest.Scraper, tmdbID: String, mediaType: String,
                 season: Int?, episode: Int?) async -> [StreamSource] {
        guard let polyfills = Self.polyfillSource,
              let script = try? await scriptText(repo: repo, scraper: scraper) else { return [] }
        let json = await runner.run(script: script, polyfills: polyfills, tmdbID: tmdbID,
                                    mediaType: mediaType, season: season, episode: episode, timeout: 30)
        return PluginStreamMapper.map(json, repo: repo, scraper: scraper)
    }
}

// MARK: - Result mapping

enum PluginStreamMapper {
    /// Nuvio stream objects -> StreamSource. The provider's name is the "server"; its title / quality / size
    /// become the detail text (which is also where the quality tag is parsed from).
    static func map(_ json: String, repo: URL, scraper: PluginManifest.Scraper) -> [StreamSource] {
        guard let data = json.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        let addonID = repo.absoluteString + "#" + scraper.id
        var out: [StreamSource] = []

        for d in list {
            guard let urlString = d["url"] as? String, !urlString.isEmpty else { continue }

            var headers: [String: String] = [:]
            if let h = d["headers"] as? [String: Any] {
                for (k, v) in h {
                    if let s = v as? String { headers[k] = s } else if let n = v as? NSNumber { headers[k] = n.stringValue }
                }
            }

            var quality = (d["quality"] as? String) ?? (d["quality"] as? NSNumber)?.stringValue
            if let q = quality, !q.isEmpty, q.allSatisfy(\.isNumber) { quality = q + "p" }
            let detail = [d["title"] as? String, quality, d["size"] as? String]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")

            var subs: [StreamDTO.Sub] = []
            if let raw = d["subtitles"] as? [[String: Any]] {
                for s in raw {
                    subs.append(StreamDTO.Sub(url: s["url"] as? String, lang: (s["lang"] ?? s["language"]) as? String))
                }
            }

            let dto = StreamDTO(
                name: scraper.name, title: nil, description: detail.isEmpty ? nil : detail,
                url: urlString, externalUrl: nil, ytId: nil, infoHash: nil,
                subtitles: subs.isEmpty ? nil : subs,
                behaviorHints: StreamDTO.Hints(proxyHeaders: StreamDTO.Hints.Proxy(request: headers.isEmpty ? nil : headers))
            )
            guard var source = StreamSource.make(from: dto, addonID: addonID, addonName: scraper.name, base: repo) else { continue }
            source.isPlugin = true
            out.append(source)
        }
        return out
    }
}

// MARK: - JavaScriptCore runner

/// Runs one scraper in a fresh JSContext on its OWN serial queue, so a script that never yields
/// (endless loop, runaway regex) can only block itself: the timeout is armed off that queue and
/// always returns "[]" on time. The only native services JS gets are fetch (URLSession, size-capped,
/// public hosts only), timers and console.
final class PluginJSRunner: @unchecked Sendable {
    /// Largest single response handed to a script, and the most one run may download in total.
    static let maxResponseBytes = 8 * 1024 * 1024
    static let maxRunBytes = 24 * 1024 * 1024

    private final class Run: @unchecked Sendable {
        /// Every JS touch for this run happens here.
        let queue = DispatchQueue(label: "grim.plugin.js.run", qos: .userInitiated)
        let delegate = PluginFetchDelegate()
        let session: URLSession
        /// Touched on `queue` only.
        var context: JSContext?

        private let lock = NSLock()
        private var continuation: CheckedContinuation<String, Never>?
        private var bytesUsed = 0

        init(_ continuation: CheckedContinuation<String, Never>) {
            self.continuation = continuation
            let c = URLSessionConfiguration.ephemeral
            c.timeoutIntervalForRequest = 25
            session = URLSession(configuration: c, delegate: delegate, delegateQueue: nil)
            delegate.reserve = { [weak self] n in self?.reserve(n) ?? false }
        }

        var isFinished: Bool {
            lock.lock(); defer { lock.unlock() }
            return continuation == nil
        }

        /// Safe from any thread; only the first call wins. Called by `__done`, a setup failure, or the watchdog.
        func finish(_ json: String?) {
            lock.lock()
            let c = continuation
            continuation = nil
            if c != nil { session.invalidateAndCancel() }   // under the lock: no task can be created after this
            lock.unlock()
            guard let c else { return }
            // Released on its own queue: after the script returns (if a stuck one ever does).
            // Breaks the context <-> block <-> run cycle.
            queue.async { self.context = nil }
            c.resume(returning: json ?? "[]")
        }

        /// Creates and starts a request unless the run is over (an invalidated session must not get new tasks).
        func start(_ request: URLRequest, done: @escaping PluginFetchDelegate.Done) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard continuation != nil else { return false }
            let task = session.dataTask(with: request)
            delegate.register(task, done: done)
            task.resume()
            return true
        }

        /// Run-wide download budget.
        private func reserve(_ n: Int) -> Bool {
            lock.lock(); defer { lock.unlock() }
            bytesUsed += n
            return bytesUsed <= PluginJSRunner.maxRunBytes
        }
    }

    private static let loader = """
    (function(){
      var module = { exports: {} };
      var fn = new Function('module', 'exports', 'require', 'global', __src);
      fn(module, module.exports, __require, globalThis);
      globalThis.__scraper = module.exports.getStreams || globalThis.getStreams;
    })();
    """

    /// Returns the scraper's result as a JSON array string ("[]" on any failure or timeout).
    func run(script: String, polyfills: String, tmdbID: String, mediaType: String,
             season: Int?, episode: Int?, timeout: TimeInterval) async -> String {
        await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            let state = Run(cont)
            // Watchdog OFF the JS queue: fires even if the script never gives the queue back.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { state.finish(nil) }
            state.queue.async {
                Self.start(state, script: script, polyfills: polyfills, tmdbID: tmdbID,
                           mediaType: mediaType, season: season, episode: episode)
            }
        }
    }

    /// Runs on `state.queue`.
    private static func start(_ state: Run, script: String, polyfills: String, tmdbID: String,
                              mediaType: String, season: Int?, episode: Int?) {
        guard !state.isFinished, let ctx = JSContext() else { state.finish(nil); return }
        state.context = ctx
        let queue = state.queue

        ctx.exceptionHandler = { _, exception in
            #if DEBUG
            print("[plugin] JS exception: \(exception?.toString() ?? "?")")
            #endif
        }

        let log: @convention(block) (String, String) -> Void = { level, message in
            #if DEBUG
            print("[plugin.\(level)] \(message)")
            #endif
        }
        ctx.setObject(log, forKeyedSubscript: "__nativeLog" as NSString)

        let timer: @convention(block) (JSValue, Double) -> Void = { callback, ms in
            queue.asyncAfter(deadline: .now() + max(ms, 0) / 1000) {
                if !state.isFinished { callback.call(withArguments: []) }
            }
        }
        ctx.setObject(timer, forKeyedSubscript: "__nativeTimer" as NSString)

        let fetch: @convention(block) (String, String, JSValue) -> Void = { urlString, optionsJSON, callback in
            func reply(_ object: [String: Any]) {
                guard let data = try? JSONSerialization.data(withJSONObject: object),
                      let text = String(data: data, encoding: .utf8) else { return }
                queue.async { if !state.isFinished { callback.call(withArguments: [text]) } }
            }
            guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else {
                reply(["error": "Invalid URL"]); return
            }
            if Self.isBlockedHost(host) { reply(["error": PluginFetchError.blockedHost.localizedDescription]); return }

            var request = URLRequest(url: url, timeoutInterval: 25)
            if let options = (try? JSONSerialization.jsonObject(with: Data(optionsJSON.utf8))) as? [String: Any] {
                let method = (options["method"] as? String) ?? "GET"
                request.httpMethod = method
                let skipped: Set<String> = ["accept-encoding", "connection", "host", "content-length"]
                if let headers = options["headers"] as? [String: Any] {
                    for (k, v) in headers where !skipped.contains(k.lowercased()) {
                        request.setValue("\(v)", forHTTPHeaderField: k)
                    }
                }
                if let body = options["body"] as? String, method != "GET", method != "HEAD" {
                    request.httpBody = body.data(using: .utf8)
                }
            }
            let started = state.start(request) { result in
                switch result {
                case .failure(let error):
                    reply(["error": error.localizedDescription])
                case .success(let (body, http)):
                    var headers: [String: String] = [:]
                    for (k, v) in http.allHeaderFields { if let k = k as? String { headers[k.lowercased()] = "\(v)" } }
                    let type = headers["content-type"] ?? ""
                    var out: [String: Any] = [
                        "status": http.statusCode,
                        "statusText": HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
                        "url": http.url?.absoluteString ?? urlString,
                        "headers": headers,
                        "text": String(decoding: body, as: UTF8.self),
                    ]
                    let texty = ["text", "json", "xml", "javascript", "mpegurl"].contains { type.contains($0) }
                    if !texty { out["base64"] = body.base64EncodedString() }
                    reply(out)
                }
            }
            if !started { reply(["error": "Cancelled"]) }
        }
        ctx.setObject(fetch, forKeyedSubscript: "__nativeFetch" as NSString)

        let done: @convention(block) (String?, String?) -> Void = { json, _ in state.finish(json) }
        ctx.setObject(done, forKeyedSubscript: "__done" as NSString)

        ctx.evaluateScript(polyfills)
        ctx.setObject(script, forKeyedSubscript: "__src" as NSString)
        ctx.evaluateScript(Self.loader)

        guard !state.isFinished,
              let runFn = ctx.objectForKeyedSubscript("__run"), !runFn.isUndefined,
              let doneFn = ctx.objectForKeyedSubscript("__done") else { state.finish(nil); return }
        runFn.call(withArguments: [
            tmdbID, mediaType,
            season.map { $0 as Any } ?? NSNull(),
            episode.map { $0 as Any } ?? NSNull(),
            doneFn,
        ])
    }

    // MARK: Host filter

    /// Loopback, private, link-local and CGNAT addresses, plus localhost / .local names. Scripts are
    /// third-party code: they must not reach the user's router, NAS or other LAN devices.
    /// (Names that resolve to a private address via DNS are not caught here.)
    static func isBlockedHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local")
            || host.hasSuffix(".internal") || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa") { return true }

        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            return isPrivateV4(withUnsafeBytes(of: &v4) { Array($0) })   // network byte order: [a, b, c, d]
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            let b = withUnsafeBytes(of: &v6) { Array($0) }
            if b.allSatisfy({ $0 == 0 }) { return true }                                   // ::
            if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }             // ::1
            if b[0] & 0xfe == 0xfc { return true }                                         // fc00::/7
            if b[0] == 0xfe && b[1] & 0xc0 == 0x80 { return true }                         // fe80::/10
            if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {       // ::ffff:a.b.c.d
                return isPrivateV4(Array(b[12..<16]))
            }
        }
        return false
    }

    private static func isPrivateV4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        switch (b[0], b[1]) {
        case (0, _), (10, _), (127, _): return true
        case (169, 254), (192, 168): return true
        case (172, 16...31): return true
        case (100, 64...127): return true   // carrier-grade NAT
        default: return false
        }
    }
}

// MARK: - Fetch delegate (size cap + redirect filter)

/// Collects each response with a hard size cap (checked against Content-Length first, then while
/// streaming), and refuses redirects to local addresses. One per run.
final class PluginFetchDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    typealias Done = (Result<(Data, HTTPURLResponse), Error>) -> Void

    private final class Pending {
        var data = Data()
        var failure: Error?
        let done: Done
        init(done: @escaping Done) { self.done = done }
    }

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
    /// Run-wide byte budget; set by the owner. Called OUTSIDE this delegate's lock.
    var reserve: (Int) -> Bool = { _ in true }

    func register(_ task: URLSessionTask, done: @escaping Done) {
        lock.lock(); defer { lock.unlock() }
        pending[task.taskIdentifier] = Pending(done: done)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if response.expectedContentLength > Int64(PluginJSRunner.maxResponseBytes) {
            lock.lock(); pending[dataTask.taskIdentifier]?.failure = PluginFetchError.tooLarge; lock.unlock()
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let withinBudget = reserve(data.count)
        var over = false
        lock.lock()
        if let p = pending[dataTask.taskIdentifier], p.failure == nil {
            p.data.append(data)
            if !withinBudget || p.data.count > PluginJSRunner.maxResponseBytes {
                p.failure = PluginFetchError.tooLarge
                p.data = Data()
                over = true
            }
        }
        lock.unlock()
        if over { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let host = request.url?.host ?? ""
        let scheme = request.url?.scheme?.lowercased() ?? ""
        if host.isEmpty || PluginJSRunner.isBlockedHost(host) || (scheme != "http" && scheme != "https") {
            lock.lock(); pending[task.taskIdentifier]?.failure = PluginFetchError.blockedHost; lock.unlock()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let p = pending.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let p else { return }
        if let failure = p.failure { p.done(.failure(failure)); return }
        if let error { p.done(.failure(error)); return }
        guard let http = task.response as? HTTPURLResponse else { p.done(.failure(URLError(.badServerResponse))); return }
        p.done(.success((p.data, http)))
    }
}
