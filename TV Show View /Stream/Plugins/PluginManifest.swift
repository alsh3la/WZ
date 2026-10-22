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

    private static let scraperStateKey = "qrmzi.plugins.scrapers.v1"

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
        UserDefaults.standard.dictionary(forKey: scraperStateKey) as? [String: Bool] ?? [:]
    }

    static func stateKey(_ repo: URL, _ id: String) -> String { repo.absoluteString + "|" + id }

    static func setScraperEnabled(_ repo: URL, _ id: String, _ on: Bool) {
        var state = scraperState()
        state[stateKey(repo, id)] = on
        UserDefaults.standard.set(state, forKey: scraperStateKey)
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

/// Runs one scraper in a fresh JSContext. Every JS touch happens on one serial queue; the only
/// native services JS gets are fetch (URLSession), timers and console.
final class PluginJSRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "grim.plugin.js", qos: .userInitiated)

    private final class Run: @unchecked Sendable {
        var context: JSContext?
        var finished = false
        var tasks: [URLSessionDataTask] = []
        let session: URLSession
        init() {
            let c = URLSessionConfiguration.ephemeral
            c.timeoutIntervalForRequest = 25
            session = URLSession(configuration: c)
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
            queue.async { [queue] in
                let state = Run()
                guard let ctx = JSContext() else { cont.resume(returning: "[]"); return }
                state.context = ctx

                func finish(_ json: String?) {
                    guard !state.finished else { return }
                    state.finished = true
                    state.tasks.forEach { $0.cancel() }
                    state.session.invalidateAndCancel()
                    state.context = nil   // breaks the context <-> block cycle
                    cont.resume(returning: json ?? "[]")
                }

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
                        if !state.finished { callback.call(withArguments: []) }
                    }
                }
                ctx.setObject(timer, forKeyedSubscript: "__nativeTimer" as NSString)

                let fetch: @convention(block) (String, String, JSValue) -> Void = { urlString, optionsJSON, callback in
                    func reply(_ object: [String: Any]) {
                        guard let data = try? JSONSerialization.data(withJSONObject: object),
                              let text = String(data: data, encoding: .utf8) else { return }
                        queue.async { if !state.finished { callback.call(withArguments: [text]) } }
                    }
                    guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(),
                          scheme == "http" || scheme == "https" else {
                        reply(["error": "Invalid URL"]); return
                    }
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
                    let task = state.session.dataTask(with: request) { data, response, error in
                        if let error { reply(["error": error.localizedDescription]); return }
                        guard let http = response as? HTTPURLResponse else { reply(["error": "No response"]); return }
                        let body = data ?? Data()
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
                    state.tasks.append(task)
                    task.resume()
                }
                ctx.setObject(fetch, forKeyedSubscript: "__nativeFetch" as NSString)

                let done: @convention(block) (String?, String?) -> Void = { json, _ in finish(json) }
                ctx.setObject(done, forKeyedSubscript: "__done" as NSString)

                ctx.evaluateScript(polyfills)
                ctx.setObject(script, forKeyedSubscript: "__src" as NSString)
                ctx.evaluateScript(Self.loader)

                guard let runFn = ctx.objectForKeyedSubscript("__run"), !runFn.isUndefined,
                      let doneFn = ctx.objectForKeyedSubscript("__done") else { finish(nil); return }
                runFn.call(withArguments: [
                    tmdbID, mediaType,
                    season.map { $0 as Any } ?? NSNull(),
                    episode.map { $0 as Any } ?? NSNull(),
                    doneFn,
                ])

                queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
            }
        }
    }
}