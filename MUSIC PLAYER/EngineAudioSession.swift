//
//  EngineAudioSession.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  MediaEngineRuntime.swift
//  RS Infinity — Music Engine
//
//  Ported near-verbatim from Boppa's JSExecutionEngine + WebViewPlaybackEngine
//  so genuine community source scripts run unmodified:
//
//  Search sandbox: script calls `postResult({ items: [...] })` or
//  `postError("message")`. `fetch()`/`console`/`setTimeout` are available,
//  `fetch()` is restricted to the source's `allowedUrls`.
//
//  Playback: a hidden WKWebView loads the source's playback.url/html +
//  userScripts. Swift calls `window.boppaLoad(track)`, `window.boppaPlay()`,
//  `window.boppaPause()`, `window.boppaSeek(ms)`, `window.boppaStop()` — the
//  source's own userScripts are expected to define those, and the page's own
//  <audio>/<video> element is what actually produces sound — same as Boppa,
//  deliberately no second audio pipeline layered on top of it (see below).
//  The page reports back via `window.postEvent({ type: 'play'|'pause'|
//  'progress'|'duration'|'finish'|'error', ... })`.
//
//  A previous version of this file mirrored playback through a native
//  AVPlayer (silencing the WebView's own <audio> element and re-streaming
//  the sniffed URL through AVFoundation) to survive iOS suspending the
//  WebView's WebContent process on backgrounding. That mirror introduced its
//  own bugs — a startup silence gap (WebView muted immediately, AVPlayer not
//  yet buffered), a stream-URL dedup check with no load-token awareness that
//  could get stuck on stale audio, and a complete blind spot for sources
//  using MediaSource Extensions — without being the only source of "wrong
//  song"/"no sound" reports even after fixing those. Removed. Known
//  tradeoff: like Boppa itself, engine playback may not reliably survive the
//  app backgrounding, since that's a WebKit platform limitation, not
//  something fixable from app code. If background survival genuinely
//  matters later, that needs a purpose-built, source-specific approach, not
//  a blanket second pipeline.
//
//  Depends only on MediaEngineModels.swift.
//

import Foundation
import JavaScriptCore
import WebKit
import AVFoundation
import Combine
import os

private let engineLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "RSInfinity", category: "MediaEngine")

// MARK: - Audio session
//
// Playback runs through a hidden WKWebView, which still routes audio through
// the app's shared AVAudioSession. If nothing else in the app has activated
// a `.playback` category session yet — e.g. the person opened straight into
// the Sources tab and never touched Local playback, so RS Infinity's own
// EnhancedAudioService singleton was never lazily instantiated — the session
// sits at iOS's default `.soloAmbient`, which gets silenced by the mute
// switch and won't reliably play at all. Configuring it here makes engine
// playback work regardless of what else in the app has or hasn't run, and
// uses the same category/options as EnhancedAudioService.configureAudioSession()
// so the two don't fight each other when switching between Local and Sources.
/// One audio-session configuration for the whole app (browser pages + Engine). Previously the browser
/// used `.moviePlayback` and the Engine `.default`, and each re-applied its own mode on every foreground,
/// reconfiguring a live session mid-playback. Now both call this, and it only touches the session when
/// something actually differs.
enum AppAudioSession {
    /// True while the Engine's page is playing. WebKit plays page audio from its own process with its own
    /// session; a non-mixable `setActive(true)` from the app process while that is running makes the system
    /// interrupt it ("AudioSession::beginInterruption" in the WebContent log) and the page pauses.
    /// So nothing re-activates the app session during playback unless `force` (after a real interruption ended).
    nonisolated(unsafe) static var enginePlaying = false

    static func activate(force: Bool = false) {
        if enginePlaying && !force { return }
        let s = AVAudioSession.sharedInstance()
        // Already configured for playback (by the first launch / an earlier call): don't call
        // setActive(true) again. On foreground that re-activation is what makes the system
        // interrupt the WebContent process's own session, so the page pauses ("[Media] event: pause").
        if !force, s.category == .playback, s.mode == .moviePlayback { return }
        do {
            if s.category != .playback || s.mode != .moviePlayback {
                try s.setCategory(.playback, mode: .moviePlayback)
            }
            try s.setActive(true)
        } catch {
            engineLog.error("Audio session configuration failed: \(error.localizedDescription)")
        }
    }
}

private enum EngineAudioSession {
    static func activate() { AppAudioSession.activate() }
}

// MARK: - Isolated WebKit stack
//
// Everything in the Engine that uses WebKit (hidden playback page, `context`
// gathering pages, ad/captcha popups, cookie lookup for search scripts) builds
// its WKWebViewConfiguration here. It gets its OWN persistent WKWebsiteDataStore,
// so cookies, localStorage, IndexedDB and cache never mix with the browser's
// default store (or its incognito store), and nothing the browser injects
// (AdBlocker rules, UserScriptManager scripts, inspector) can reach it: those
// are attached per-WKUserContentController, and every Engine config gets a
// fresh one. The playback page, context pages and popups all share this one
// store so a login done in a popup is seen by the playback page.
enum EngineWebKit {
    /// Fixed id: the same on-disk store across launches (iOS 17+).
    private static let storeID = UUID(uuidString: "6E0D5E1A-3C2B-4F5A-9B7D-1A2B3C4D5E6F")!

    static let dataStore: WKWebsiteDataStore = {
        if #available(iOS 17.0, *) { return WKWebsiteDataStore(forIdentifier: storeID) }
        return WKWebsiteDataStore.nonPersistent()   // pre-17: isolated but not persisted
    }()

    static func makeConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.userContentController = WKUserContentController()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false
        config.allowsAirPlayForMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        return config
    }

    /// Wipes everything the Engine's pages stored (cookies, storage, cache).
    static func clearAll() async {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        await dataStore.removeData(ofTypes: types, modifiedSince: .distantPast)
    }
}

// MARK: - Errors

enum EngineRuntimeError: LocalizedError {
    case timeout
    case scriptError(String)
    case noSearchScript

    var errorDescription: String? {
        switch self {
        case .timeout: "The source took too long to respond."
        case .scriptError(let detail): detail
        case .noSearchScript: "This source doesn't support song search."
        }
    }
}

// MARK: - JS sandbox (mirrors Boppa's JSExecutionEngine)

@MainActor
final class EngineJSExecutionEngine {
    static let shared = EngineJSExecutionEngine()
    private static let timeoutSeconds: TimeInterval = 30
    private init() {}

    /// - Parameters:
    ///   - domain: when set, cookies for this host are looked up from the
    ///     shared WKWebsiteDataStore and passed in `params.cookies` — same as
    ///     Boppa passing the in-app browser's cookie jar to scripts that need
    ///     an authenticated session.
    func execute(
        script: String,
        params: [String: Any],
        domain: String? = nil,
        context: [String: String] = [:],
        allowedUrls: [String] = []
    ) async throws -> [String: Any] {
        var params = params
        if let domain {
            params["cookies"] = await Self.cookieHeader(forDomain: domain)
        }
        if !context.isEmpty {
            params["context"] = context
        }

        return try await withCheckedThrowingContinuation { continuation in
            let context = JSContext()!
            var hasCompleted = false

            context.exceptionHandler = { _, exception in
                engineLog.error("Engine JS exception: \(exception?.toString() ?? "unknown")")
            }

            let postResult: @convention(block) (JSValue) -> Void = { value in
                guard !hasCompleted else { return }
                hasCompleted = true
                let keyOrder = Self.extractKeyOrder(from: value, in: context)
                guard var dict = value.toDictionary() as? [String: Any] else {
                    continuation.resume(throwing: EngineRuntimeError.scriptError("postResult argument is not a valid dictionary"))
                    return
                }
                dict["__keyOrder"] = keyOrder
                continuation.resume(returning: dict)
            }
            let postError: @convention(block) (JSValue) -> Void = { value in
                guard !hasCompleted else { return }
                hasCompleted = true
                continuation.resume(throwing: EngineRuntimeError.scriptError(value.toString() ?? "Unknown script error"))
            }
            context.setObject(postResult, forKeyedSubscript: "__postResult" as NSString)
            context.setObject(postError, forKeyedSubscript: "__postError" as NSString)
            context.evaluateScript("function postResult(d){__postResult(d);} function postError(m){__postError(m);}")

            self.installConsole(in: context)
            self.installTimers(in: context)
            self.installFetch(in: context, allowedUrls: allowedUrls)

            if let data = try? JSONSerialization.data(withJSONObject: params),
               let json = String(data: data, encoding: .utf8) {
                context.evaluateScript("var params = \(json);")
            } else {
                context.evaluateScript("var params = {};")
            }

            let wrapped = """
            (async () => {
                try { \(script) } catch (e) { postError(e.message || String(e)); }
            })();
            """
            engineLog.info("Executing engine search script")
            context.evaluateScript(wrapped)

            Task {
                try? await Task.sleep(for: .seconds(Self.timeoutSeconds))
                guard !hasCompleted else { return }
                hasCompleted = true
                continuation.resume(throwing: EngineRuntimeError.timeout)
            }
        }
    }

    private func installConsole(in context: JSContext) {
        let log: @convention(block) (String) -> Void = { engineLog.debug("[Engine JS] \($0)") }
        let warn: @convention(block) (String) -> Void = { engineLog.warning("[Engine JS] \($0)") }
        let err: @convention(block) (String) -> Void = { engineLog.error("[Engine JS] \($0)") }
        context.setObject(log, forKeyedSubscript: "__cLog" as NSString)
        context.setObject(warn, forKeyedSubscript: "__cWarn" as NSString)
        context.setObject(err, forKeyedSubscript: "__cErr" as NSString)
        context.evaluateScript("""
        var console = {
            _fmt: function(a){ return Array.from(a).map(function(x){ return (x!==null&&typeof x==='object')?JSON.stringify(x):String(x); }).join(' '); },
            log: function(){ __cLog(console._fmt(arguments)); },
            info: function(){ __cLog(console._fmt(arguments)); },
            warn: function(){ __cWarn(console._fmt(arguments)); },
            error: function(){ __cErr(console._fmt(arguments)); },
        };
        """)
    }

    private func installTimers(in context: JSContext) {
        var nextId: Int32 = 1
        var timers: [Int32: Task<Void, Never>] = [:]
        let setTimeoutBlock: @convention(block) (JSValue, JSValue) -> JSValue = { callback, delayMs in
            let id = nextId; nextId += 1
            let seconds = max((delayMs.isUndefined ? 0 : delayMs.toDouble()) / 1000.0, 0)
            timers[id] = Task {
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                callback.call(withArguments: [])
            }
            return JSValue(int32: id, in: context)
        }
        let clearTimeoutBlock: @convention(block) (JSValue) -> Void = { idValue in
            timers[idValue.toInt32()]?.cancel()
            timers.removeValue(forKey: idValue.toInt32())
        }
        context.setObject(setTimeoutBlock, forKeyedSubscript: "setTimeout" as NSString)
        context.setObject(clearTimeoutBlock, forKeyedSubscript: "clearTimeout" as NSString)
    }

    private func installFetch(in context: JSContext, allowedUrls: [String]) {
        let fetchBlock: @convention(block) (String, JSValue?) -> JSValue = { urlString, options in
            Self.promise(in: context) { resolve, reject in
                guard let url = URL(string: urlString), url.scheme == "http" || url.scheme == "https" else {
                    reject.call(withArguments: ["Invalid URL: \(urlString)"])
                    return
                }
                guard Self.isAllowed(url, allowedUrls: allowedUrls) else {
                    reject.call(withArguments: ["Blocked: \(urlString) is not in this source's allowedUrls"])
                    return
                }
                var request = URLRequest(url: url)
                if let options, !options.isUndefined, !options.isNull {
                    if let m = options.forProperty("method"), !m.isUndefined { request.httpMethod = m.toString() }
                    if let h = options.forProperty("headers"), !h.isUndefined, let hd = h.toDictionary() as? [String: String] {
                        for (k, v) in hd { request.setValue(v, forHTTPHeaderField: k) }
                    }
                    if let b = options.forProperty("body"), !b.isUndefined { request.httpBody = b.toString()?.data(using: .utf8) }
                }
                Task {
                    do {
                        let (data, response) = try await URLSession.shared.data(for: request)
                        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        resolve.call(withArguments: [Self.responseObject(in: context, data: data, status: status)])
                    } catch {
                        reject.call(withArguments: [error.localizedDescription])
                    }
                }
            }
        }
        context.setObject(fetchBlock, forKeyedSubscript: "fetch" as NSString)
    }

    private static func isAllowed(_ url: URL, allowedUrls: [String]) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return allowedUrls.contains { entry in
            let allowedHost = (URL(string: entry)?.host ?? entry).lowercased()
            return host == allowedHost || host.hasSuffix(".\(allowedHost)")
        }
    }

    private static func responseObject(in context: JSContext, data: Data, status: Int) -> JSValue {
        let obj = JSValue(newObjectIn: context)!
        obj.setObject(status, forKeyedSubscript: "status" as NSString)
        obj.setObject(status >= 200 && status < 300, forKeyedSubscript: "ok" as NSString)
        let jsonBlock: @convention(block) () -> JSValue = {
            promise(in: context) { resolve, reject in
                if let parsed = try? JSONSerialization.jsonObject(with: data), let v = JSValue(object: parsed, in: context) {
                    resolve.call(withArguments: [v])
                } else {
                    reject.call(withArguments: ["Failed to parse JSON"])
                }
            }
        }
        let textBlock: @convention(block) () -> JSValue = {
            promise(in: context) { resolve, _ in resolve.call(withArguments: [String(data: data, encoding: .utf8) ?? ""]) }
        }
        obj.setObject(jsonBlock, forKeyedSubscript: "json" as NSString)
        obj.setObject(textBlock, forKeyedSubscript: "text" as NSString)
        return obj
    }

    private static func promise(in context: JSContext, executor: @escaping (JSValue, JSValue) -> Void) -> JSValue {
        let ctor = context.objectForKeyedSubscript("Promise")!
        let block: @convention(block) (JSValue, JSValue) -> Void = { resolve, reject in executor(resolve, reject) }
        return ctor.construct(withArguments: [unsafeBitCast(block, to: AnyObject.self)])
    }

    private static func extractKeyOrder(from value: JSValue, in context: JSContext) -> [String] {
        guard let keys = context.objectForKeyedSubscript("Object")?.invokeMethod("keys", withArguments: [value]),
              let arr = keys.toArray() as? [String] else { return [] }
        return arr
    }

    /// Best-effort cookie lookup from the shared WebKit cookie store, so
    /// scripts that need an authenticated session (e.g. reusing a login the
    /// person made in RS Infinity's browser tab) can read `params.cookies`.
    private static func cookieHeader(forDomain domain: String) async -> String {
        await withCheckedContinuation { continuation in
            EngineWebKit.dataStore.httpCookieStore.getAllCookies { cookies in
                let host = URL(string: "https://\(domain)")?.host ?? domain
                let relevant = cookies.filter { host == $0.domain || host.hasSuffix($0.domain) || $0.domain.hasSuffix(host) }
                continuation.resume(returning: relevant.map { "\($0.name)=\($0.value)" }.joined(separator: "; "))
            }
        }
    }
}

// MARK: - Artwork loader (self-contained — see file header: zero dependencies
// on the rest of RS Infinity. If you already have a shared ImageLoader with
// its own disk cache, swap the two calls in MusicEngineViewControllers.swift's
// cells for it instead; this exists only so artwork works out of the box.)

@MainActor
final class EngineArtworkLoader {
    static let shared = EngineArtworkLoader()
    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private init() { self.cache.countLimit = 500 }

    func cachedImage(for urlString: String) -> UIImage? {
        self.cache.object(forKey: urlString as NSString)
    }

    /// Fetches (and memory-caches) an image, deduping concurrent requests for
    /// the same URL — e.g. a fast scroll re-requesting the same row's
    /// artwork before the first request lands. Callers must check their own
    /// "is this still what I'm showing" state before applying the result,
    /// since cells reuse faster than a network request resolves.
    func load(_ urlString: String) async -> UIImage? {
        if let cached = self.cache.object(forKey: urlString as NSString) { return cached }
        if let existing = self.inFlight[urlString] { return await existing.value }

        let task = Task<UIImage?, Never> {
            guard let url = URL(string: urlString),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data)
            else { return nil }
            return image
        }
        self.inFlight[urlString] = task
        let result = await task.value
        self.inFlight.removeValue(forKey: urlString)
        if let result { self.cache.setObject(result, forKey: urlString as NSString) }
        return result
    }
}

// MARK: - Search runner (mirrors Boppa's SearchService, songs only for now)

@MainActor
final class MediaEngineSearchRunner {
    static let shared = MediaEngineSearchRunner()
    private init() {}

    func search(query: String, in source: EngineSourceConfig) async throws -> [EngineTrack] {
        guard let script = source.data.search?.songs, !script.isEmpty else {
            throw EngineRuntimeError.noSearchScript
        }
        let raw = try await EngineJSExecutionEngine.shared.execute(
            script: script,
            params: ["query": query],
            domain: source.url,
            context: MediaEngineStore.shared.contextValues(id: source.id),
            allowedUrls: source.effectiveAllowedUrls
        )
        return EngineSearchTrackResponse(raw).items.map { $0.toEngineTrack(mediaSourceId: source.id) }
    }

    func searchAlbums(query: String, in source: EngineSourceConfig) async throws -> [EngineTracklist] {
        guard let script = source.data.search?.albums, !script.isEmpty else {
            throw EngineRuntimeError.noSearchScript
        }
        let raw = try await EngineJSExecutionEngine.shared.execute(
            script: script,
            params: ["query": query],
            domain: source.url,
            context: MediaEngineStore.shared.contextValues(id: source.id),
            allowedUrls: source.effectiveAllowedUrls
        )
        return EngineSearchTracklistResponse(raw).items.map { $0.toEngineTracklist(mediaSourceId: source.id, type: .album) }
    }

    func searchPlaylists(query: String, in source: EngineSourceConfig) async throws -> [EngineTracklist] {
        guard let script = source.data.search?.playlists, !script.isEmpty else {
            throw EngineRuntimeError.noSearchScript
        }
        let raw = try await EngineJSExecutionEngine.shared.execute(
            script: script,
            params: ["query": query],
            domain: source.url,
            context: MediaEngineStore.shared.contextValues(id: source.id),
            allowedUrls: source.effectiveAllowedUrls
        )
        return EngineSearchTracklistResponse(raw).items.map { $0.toEngineTracklist(mediaSourceId: source.id, type: .playlist) }
    }
}

// MARK: - List/Get runner (mirrors Boppa's TracklistFetchService, album/playlist only —
// RS Infinity has no artist-detail screen yet so artistSongs/artistVideos/
// artistAlbums/artistPlaylists/trackRadio aren't wired here)

@MainActor
final class MediaEngineListRunner {
    static let shared = MediaEngineListRunner()
    private init() {}

    struct Page {
        let tracks: [EngineTrack]
        let continuation: [String: Any]?
    }

    /// Fetches one page of tracks for an album/playlist via `list.album` /
    /// `list.playlist`. Pass the previous page's `continuation` back as
    /// `previousResult` to fetch the next page — same convention Boppa uses
    /// for every paginated script.
    func fetchPage(tracklist: EngineTracklist, previousResult: [String: Any]? = nil) async throws -> Page {
        guard let source = MediaEngineStore.shared.source(id: tracklist.mediaSourceId) else {
            return Page(tracks: [], continuation: nil)
        }
        let script: String?
        switch tracklist.tracklistType {
        case .album: script = source.data.list?.album
        case .playlist: script = source.data.list?.playlist
        }
        guard let script, !script.isEmpty else {
            throw EngineRuntimeError.scriptError("This source doesn't support browsing \(tracklist.tracklistType.rawValue)s.")
        }

        var params: [String: Any] = ["id": tracklist.mediaId]
        if let previousResult { params["previousResult"] = previousResult }

        let raw = try await EngineJSExecutionEngine.shared.execute(
            script: script,
            params: params,
            domain: source.url,
            context: MediaEngineStore.shared.contextValues(id: source.id),
            allowedUrls: source.effectiveAllowedUrls
        )
        let response = EngineListTrackResponse(raw)
        return Page(
            tracks: response.items.map { $0.toEngineTrack(mediaSourceId: source.id) },
            continuation: response.continuation
        )
    }

    /// Fetches full metadata for an album/playlist via `get.album` /
    /// `get.playlist` — fills in whatever the search result left thin (year,
    /// full track count, hi-res art). Returns `nil` if the source doesn't
    /// declare that get script; callers should just keep what search gave them.
    func fetchMetadata(tracklist: EngineTracklist) async throws -> (any EngineTracklistMetadata)? {
        guard let source = MediaEngineStore.shared.source(id: tracklist.mediaSourceId) else { return nil }
        let script: String?
        switch tracklist.tracklistType {
        case .album: script = source.data.get?.album
        case .playlist: script = source.data.get?.playlist
        }
        guard let script, !script.isEmpty else { return nil }

        let raw = try await EngineJSExecutionEngine.shared.execute(
            script: script,
            params: ["id": tracklist.mediaId],
            domain: source.url,
            context: MediaEngineStore.shared.contextValues(id: source.id),
            allowedUrls: source.effectiveAllowedUrls
        )
        return EngineGetTracklistResponse(raw)
    }
}

// MARK: - Context provider (mirrors Boppa's MediaSourceContextProvider)
//
// Some sources declare a `context` block: a page to load periodically whose
// userScripts scrape something (an auth token, session id, signed cookie...)
// and report it back via `window.boppaSetContextValues(...)`. Every other
// script call for that source then receives those values as `params.context`.
// Without this running, `params.context` is simply absent — scripts that
// depend on it typically just return an empty item list rather than erroring,
// which is why a source can work perfectly in Boppa and show "no results"
// here if this piece is missing.

@MainActor
final class MediaEngineContextProvider: NSObject {
    static let shared = MediaEngineContextProvider()
    private static let messageHandlerName = "engineContextCapture"
    private static let refreshTimeoutSeconds: TimeInterval = 60

    private var refreshTimers: [String: Timer] = [:]
    private var isProcessing = false
    private var pendingWork: [(sourceId: String, url: URL, scripts: [EngineScript], customUserAgent: String?)] = []
    private var activeWebView: WKWebView?
    private var timeoutTask: Task<Void, Never>?
    private var currentSourceId: String?
    private var currentContextURL: String?
    private var pendingContextURLs: [String: Set<String>] = [:]
    private var gatheredContinuations: [String: CheckedContinuation<Void, Error>] = [:]
    private var didStartMonitoring = false

    override private init() { super.init() }

    /// Call once (e.g. when the Music/Sources screen first loads) to start
    /// gathering context for every installed source and keep it refreshed on
    /// each entry's `intervalSeconds`.
    func startMonitoring() {
        guard !self.didStartMonitoring else { return }
        self.didStartMonitoring = true
        self.refreshFromStore()

        for name: Notification.Name in [.engineSourceAdded, .engineSourceRemoved, .engineSourceToggled] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshFromStore() }
            }
        }
    }

    /// Awaits the first successful context gather for a source, so callers
    /// (e.g. right after adding a source) can hold off searching until
    /// `params.context` will actually be populated. Returns immediately if
    /// the source has no `context` block or has already gathered once.
    func waitForFirstContextGather(sourceId: String) async throws {
        guard !MediaEngineStore.shared.isContextGathered(id: sourceId) else { return }
        try await withCheckedThrowingContinuation { continuation in
            self.gatheredContinuations[sourceId] = continuation
        }
    }

    func cancelWaiting(sourceId: String) {
        if let continuation = self.gatheredContinuations.removeValue(forKey: sourceId) {
            continuation.resume(throwing: CancellationError())
        }
    }

    private func refreshFromStore() {
        self.timeoutTask?.cancel()
        self.timeoutTask = nil
        for (_, timer) in self.refreshTimers { timer.invalidate() }
        self.refreshTimers.removeAll()
        self.pendingWork.removeAll()
        self.pendingContextURLs.removeAll()
        self.tearDownWebView()
        self.isProcessing = false

        for config in MediaEngineStore.shared.enabledSources {
            guard let entries = config.context, !entries.isEmpty else { continue }
            self.pendingContextURLs[config.id] = Set(entries.map(\.url))

            for entry in entries {
                guard let url = URL(string: entry.url) else { continue }
                self.enqueueRefresh(sourceId: config.id, url: url, scripts: entry.userScripts, customUserAgent: entry.customUserAgent)

                let interval = max(TimeInterval(entry.intervalSeconds), 30)
                let timerKey = "\(config.id)|\(entry.url)"
                self.refreshTimers[timerKey] = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        self?.enqueueRefresh(sourceId: config.id, url: url, scripts: entry.userScripts, customUserAgent: entry.customUserAgent)
                    }
                }
            }
        }
    }

    private func enqueueRefresh(sourceId: String, url: URL, scripts: [EngineScript], customUserAgent: String?) {
        self.pendingWork.append((sourceId: sourceId, url: url, scripts: scripts, customUserAgent: customUserAgent))
        self.processNextIfIdle()
    }

    private func processNextIfIdle() {
        guard !self.isProcessing, let item = self.pendingWork.first else { return }
        self.pendingWork.removeFirst()
        self.isProcessing = true
        self.currentSourceId = item.sourceId
        self.currentContextURL = item.url.absoluteString
        self.loadRefreshURL(url: item.url, scripts: item.scripts, customUserAgent: item.customUserAgent)
    }

    private func completeCurrentWork() {
        self.timeoutTask?.cancel()
        self.timeoutTask = nil
        self.tearDownWebView()
        self.isProcessing = false
        self.currentSourceId = nil
        self.currentContextURL = nil
        self.processNextIfIdle()
    }

    private func loadRefreshURL(url: URL, scripts: [EngineScript], customUserAgent: String?) {
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: self.contractScript(), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        for script in scripts {
            controller.addUserScript(WKUserScript(source: script.content, injectionTime: script.injectionTime.wkTime, forMainFrameOnly: false))
        }
        controller.add(self, name: Self.messageHandlerName)

        let config = EngineWebKit.makeConfiguration()
        config.userContentController = controller
        let webView = WKWebView(frame: .zero, configuration: config)
        if let customUserAgent { webView.customUserAgent = customUserAgent }

        self.activeWebView = webView
        self.startTimeout()
        webView.load(URLRequest(url: url))
    }

    private func startTimeout() {
        let sourceId = self.currentSourceId
        self.timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.refreshTimeoutSeconds))
            guard !Task.isCancelled else { return }
            engineLog.warning("Context gather timed out for '\(sourceId ?? "unknown")'")
            // Without this, a source whose context page never calls
            // boppaContextDone/boppaContextFailed (hung page, broken script)
            // would leave any waitForFirstContextGather(sourceId:) caller
            // suspended forever — completeCurrentWork() alone only unblocks
            // the *next* refresh, not callers already waiting on this one.
            if let sourceId {
                self.pendingContextURLs.removeValue(forKey: sourceId)
                if let continuation = self.gatheredContinuations.removeValue(forKey: sourceId) {
                    continuation.resume(throwing: EngineRuntimeError.timeout)
                }
            }
            self.completeCurrentWork()
        }
    }

    private func contractScript() -> String {
        """
        (function() {
            window.boppaContextDone = function() {
                window.webkit.messageHandlers.\(Self.messageHandlerName).postMessage({ type: 'contextDone' });
            };
            window.boppaSetContextValues = function(values) {
                window.webkit.messageHandlers.\(Self.messageHandlerName).postMessage({ type: 'contextValues', values: values });
            };
            window.boppaContextFailed = function(message) {
                window.webkit.messageHandlers.\(Self.messageHandlerName).postMessage({ type: 'contextFailed', message: message });
            };
            window.boppaPopup = function(id) {
                window.webkit.messageHandlers.\(Self.messageHandlerName).postMessage({ type: 'popup', id: id });
            };
        })();
        """
    }

    private func tearDownWebView() {
        self.activeWebView?.stopLoading()
        self.activeWebView?.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageHandlerName)
        self.activeWebView = nil
    }

    private func handlePopupRequest(id: String) {
        guard let sourceId = self.currentSourceId,
              let popupConfig = MediaEngineStore.shared.source(id: sourceId)?.popup?[id] else { return }
        self.timeoutTask?.cancel()
        self.timeoutTask = nil
        EnginePopupPresenter.present(config: popupConfig, onDismiss: { [weak self] in
            self?.activeWebView?.reload()
            self?.startTimeout()
        })
    }

    private func handleContextDone() {
        if let sourceId = self.currentSourceId, let url = self.currentContextURL {
            self.pendingContextURLs[sourceId]?.remove(url)
            if self.pendingContextURLs[sourceId]?.isEmpty == true {
                self.pendingContextURLs.removeValue(forKey: sourceId)
                let wasFirst = MediaEngineStore.shared.markContextGathered(id: sourceId)
                if wasFirst, let continuation = self.gatheredContinuations.removeValue(forKey: sourceId) {
                    continuation.resume(returning: ())
                }
            }
        }
        self.completeCurrentWork()
    }

    private func handleContextFailed(message: String?) {
        engineLog.error("Context gather failed for '\(self.currentSourceId ?? "unknown")': \(message ?? "no message")")
        if let sourceId = self.currentSourceId {
            self.pendingContextURLs.removeValue(forKey: sourceId)
            if let continuation = self.gatheredContinuations.removeValue(forKey: sourceId) {
                continuation.resume(throwing: EngineRuntimeError.scriptError(message ?? "Failed to gather context."))
            }
        }
        self.completeCurrentWork()
    }

    private func handleContextValues(_ values: [String: Any]) {
        guard let sourceId = self.currentSourceId else { return }
        MediaEngineStore.shared.mergeContextValues(id: sourceId, newValues: values)
    }
}

extension MediaEngineContextProvider: WKScriptMessageHandler {
    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.messageHandlerName, let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        Task { @MainActor in
            switch type {
            case "contextDone": self.handleContextDone()
            case "contextValues":
                if let values = body["values"] as? [String: Any] { self.handleContextValues(values) }
            case "contextFailed": self.handleContextFailed(message: body["message"] as? String)
            case "popup": self.handlePopupRequest(id: body["id"] as? String ?? "")
            default: break
            }
        }
    }
}

// MARK: - Published player state (separate from any local-file playback
// state RS Infinity already has — Local and Engine are different subsystems
// that happen to both feed a mini player)

@MainActor
final class EnginePlayerState: ObservableObject {
    static let shared = EnginePlayerState()
    @Published var isPlaying = false
    @Published var currentTrack: EngineTrack?
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var errorMessage: String?

    var progressFraction: Double {
        guard self.duration > 0 else { return 0 }
        return self.currentTime / self.duration
    }

    private init() {}
}

// MARK: - Playback engine (mirrors Boppa's WebViewPlaybackEngine)

@MainActor
final class MediaEnginePlaybackEngine: NSObject {
    static let messageHandlerName = "enginePlayerCallback"
    private static let autoplayWarmupInterval: TimeInterval = 1

    private let webView: WKWebView
    private let source: EngineSourceConfig
    private var isReady = false
    private var pendingTrack: EngineTrack?
    private var domReadyAt: Date?
    private var currentLoadToken: String?
    private let state = EnginePlayerState.shared
    // Cancellable handle for the autoplay-warmup deferral below — without
    // this, a tap landing right at the tail end of the warmup window could
    // schedule a deferred performLoad that fires *after* a later tap's
    // immediate performLoad, silently overwriting the newer (correct) track
    // with the stale one a moment later. Every call to load(track:) now
    // cancels whatever deferral is still in flight before deciding what to
    // do next, so at most one performLoad can ever be pending.
    private var warmupTask: Task<Void, Never>?

    init(source: EngineSourceConfig) {
        self.source = source
        EngineAudioSession.activate()

        let config = EngineWebKit.makeConfiguration()
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(
            source: """
            (function() {
                window.postEvent = function(obj) {
                    window.webkit.messageHandlers.\(Self.messageHandlerName).postMessage(obj);
                };
                window.boppaPopup = function(id) {
                    window.webkit.messageHandlers.\(Self.messageHandlerName).postMessage({ type: 'popup', id: id });
                };
            })();
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        // Must be added before any source userScript so postEvent/boppaPopup
        // exist by the time those scripts run.
        for script in source.playback.userScripts {
            controller.addUserScript(WKUserScript(source: script.content, injectionTime: script.injectionTime.wkTime, forMainFrameOnly: false))
        }
        config.userContentController = controller
        config.allowsInlineMediaPlayback = true
        // NOT [] — see autoplayWarmupInterval below. Boppa's real WebViewFactory
        // sets .all deliberately: a JS call dispatched via evaluateJavaScript
        // from native code is treated by WebKit as a synthetic user gesture,
        // but only once the page has been idle-ready for a moment (the warmup
        // window this engine already waits out before calling boppaPlay()).
        // An empty policy looks more permissive but takes a different internal
        // WebKit autoplay path that isn't guaranteed to actually unmute the
        // page's <audio>/<video> element — symptom: loads, reports "playing",
        // stays silent.
        config.mediaTypesRequiringUserActionForPlayback = []

        // Without this, WebKit treats a hidden/off-screen WKWebView as
        // "inactive" and throttles its JS timers + media engine shortly
        // after load — the page's boppaPlay() call succeeds and reports
        // postEvent({ type: 'play' }) right away, but playback then silently
        // stops actually producing audio a moment later ("says playing,
        // still silent"). Boppa's own WebViewFactory sets this for exactly
        // this reason.
        if #available(iOS 17.0, *) {
            let preferences = WKPreferences()
            preferences.inactiveSchedulingPolicy = .none
            config.preferences = preferences
        }

        // A near-zero frame (previously 1×1) can compound the same
        // throttling/occlusion behavior — WebKit's own visibility heuristics
        // can treat a vanishingly small view as effectively invisible
        // independent of `isHidden`. Boppa sizes its playback webview to the
        // real screen bounds and hides it via `isHidden` instead.
        self.webView = WKWebView(frame: UIScreen.main.bounds, configuration: config)
        self.webView.alpha = 0.01
        self.webView.isUserInteractionEnabled = false
        if let ua = source.playback.customUserAgent { self.webView.customUserAgent = ua }
        // Lets you attach Safari's Web Inspector (Develop menu, device
        // connected to a Mac) to this exact hidden webview — its console,
        // network tab, and DOM are otherwise completely invisible. Given how
        // much of "wrong song"/"no sound" depends on what a specific
        // source's page script actually does with its <audio>/<video>
        // element, this is the fastest way to see the real behavior instead
        // of guessing at it from Swift-side logs alone.
        if #available(iOS 16.4, *) {
            self.webView.isInspectable = true
        }

        super.init()
        controller.add(self, name: Self.messageHandlerName)
        self.webView.navigationDelegate = self

        if let urlString = source.playback.url, let url = URL(string: urlString) {
            self.webView.load(URLRequest(url: url))
        } else if let html = source.playback.html {
            self.webView.loadHTMLString(html, baseURL: URL(string: "https://\(source.url)"))
        }

        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene, let window = scene.windows.first {
            window.insertSubview(self.webView, at: 0)
        }
        engineLog.info("MediaEnginePlaybackEngine created for '\(source.name)'")
    }

    func load(track: EngineTrack) {
        self.warmupTask?.cancel()
        guard self.isReady else {
            self.pendingTrack = track
            return
        }
        let remaining = self.domReadyAt.map { Self.autoplayWarmupInterval - Date().timeIntervalSince($0) } ?? 0
        guard remaining > 0 else {
            self.pendingTrack = nil
            self.performLoad(track: track)
            return
        }
        self.pendingTrack = track
        self.warmupTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            guard let self, let pending = self.pendingTrack else { return }
            self.pendingTrack = nil
            self.performLoad(track: pending)
        }
    }

    private func performLoad(track: EngineTrack) {
        let token = UUID().uuidString
        self.currentLoadToken = token
        self.state.errorMessage = nil
        self.state.currentTrack = track
        EngineAudioSession.activate()
        self.scheduleAutoplayKick(token: token)

        guard let escaped = self.serialize(track: track, loadToken: token) else { return }
        self.webView.evaluateJavaScript("""
        (function() {
            try {
                var trackData = JSON.parse('\(escaped)');
                if (window.boppaLoad) {
                    window.boppaLoad(trackData);
                } else {
                    console.error('boppaLoad not available');
                }
            } catch (e) { console.error('Error loading track:', e); }
        })();
        """)
    }

    /// If the source's boppaLoad doesn't start playback by itself, nudge it once.
    private var kickTask: Task<Void, Never>?
    private func scheduleAutoplayKick(token: String) {
        self.kickTask?.cancel()
        self.kickTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, let self,
                  self.currentLoadToken == token, !self.state.isPlaying else { return }
            EngineAudioSession.activate()
            self.playIfPaused()
        }
    }

    private func serialize(track: EngineTrack, loadToken: String) -> String? {
        let metadata = track.metadata.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let context = MediaEngineStore.shared.contextValues(id: self.source.id)
        let payload: [String: Any] = [
            "id": track.mediaId,
            "title": track.title,
            "subtitle": track.subtitle as Any,
            "duration": track.duration as Any,
            "lowResArtworkUrl": track.lowResArtworkUrl as Any,
            "highResArtworkUrl": track.highResArtworkUrl as Any,
            "url": track.url as Any,
            "metadata": metadata,
            "context": context,
            "loadToken": loadToken,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload), let json = String(data: data, encoding: .utf8) else { return nil }
        return json
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }

    func play() {
        self.webView.evaluateJavaScript("if (window.boppaPlay) window.boppaPlay();")
    }

    /// Re-issues boppaPlay() ONLY if the page's media isn't already playing. Many source scripts implement
    /// boppaPlay as a click on the page's play button, i.e. a toggle: calling it on a page that is already
    /// playing (as the foreground / background recovery paths used to) pauses it.
    func playIfPaused() {
        self.webView.evaluateJavaScript("""
        (function(){
          var ms = [].slice.call(document.querySelectorAll('audio,video'));
          var playing = ms.some(function(m){ return !m.paused && !m.ended; });
          if (!playing && window.boppaPlay) window.boppaPlay();
        })();
        """)
    }
    func pause() {
        self.webView.evaluateJavaScript("if (window.boppaPause) window.boppaPause();")
    }

    /// Counterpart of `playIfPaused()`: only pauses a page that is actually playing.
    func pauseIfPlaying() {
        self.webView.evaluateJavaScript("""
        (function(){
          var ms = [].slice.call(document.querySelectorAll('audio,video'));
          var playing = ms.some(function(m){ return !m.paused && !m.ended; });
          if (playing && window.boppaPause) window.boppaPause();
        })();
        """)
    }
    func seek(to seconds: Double) {
        self.webView.evaluateJavaScript("if (window.boppaSeek) window.boppaSeek(\(Int(seconds * 1000)));")
    }
    func stop() {
        self.pendingTrack = nil
        self.webView.evaluateJavaScript("if (window.boppaStop) window.boppaStop();")
        self.state.isPlaying = false
        self.state.currentTrack = nil
        self.state.currentTime = 0
        self.state.duration = 0
    }

    func tearDown() {
        self.warmupTask?.cancel()
        self.kickTask?.cancel()
        self.webView.stopLoading()
        self.webView.configuration.userContentController.removeAllScriptMessageHandlers()
        self.webView.removeFromSuperview()
    }

    /// iOS can kill the hidden page's WebContent process while the app is backgrounded; the track then
    /// silently stops. Reload the playback page and start the current track again.
    fileprivate func recoverFromProcessTermination() {
        engineLog.warning("Playback web content process terminated; reloading")
        self.pendingTrack = self.state.currentTrack
        self.reloadPlayback()
    }

    private func reloadPlayback() {
        self.isReady = false
        if let url = self.source.playback.url {
            self.webView.load(URLRequest(url: URL(string: url)!))
        } else if let html = self.source.playback.html {
            self.webView.loadHTMLString(html, baseURL: URL(string: "https://\(self.source.url)"))
        }
    }

    private func handle(_ dict: [String: Any]) {
        guard let type = dict["type"] as? String else { return }
        if type != "progress" {
            // progress fires multiple times a second — everything else is
            // worth seeing in full when diagnosing "wrong song"/"no sound"
            // reports, since this is the only visibility into what a given
            // source's script is actually reporting back.
            engineLog.debug("[\(self.source.name, privacy: .public)] event: \(String(describing: dict), privacy: .public)")
        }

        if type == "popup" {
            let id = dict["id"] as? String ?? ""
            guard let popupConfig = self.source.popup?[id] else { return }
            // stop() clears state.currentTrack (and pendingTrack) as part of
            // resetting playback state for the ad — capture the track that
            // was actually interrupted first, so it can be resumed once the
            // ad is dismissed instead of being silently lost. Without this,
            // reloadPlayback() below brings the page back to its bare
            // default state with nothing telling it what to play, and
            // whatever the page does on its own (e.g. an ad-supported
            // source's own default/trending track) is what's audible next —
            // looking like a random, unrelated song started playing.
            let trackToResume = self.state.currentTrack
            self.stop()
            EnginePopupPresenter.present(config: popupConfig, onDismiss: { [weak self] in
                self?.pendingTrack = trackToResume
                self?.reloadPlayback()
            })
            return
        }
        // Boppa sources may also emit these transport commands (e.g. from a
        // hardware/media-key handler embedded in the page); RS Infinity's
        // engine registry owns cross-track navigation, so forward there.
        if type == "previoustrackCommand" || type == "nexttrackCommand" {
            NotificationCenter.default.post(name: type == "previoustrackCommand" ? .engineRequestPrevious : .engineRequestNext, object: nil)
            return
        }

        if let token = dict["loadToken"] as? String, token != self.currentLoadToken { return }

        switch type {
        case "play":
            self.state.isPlaying = true
            engineLog.debug("play — AVAudioSession category=\(AVAudioSession.sharedInstance().category.rawValue, privacy: .public) otherAudioPlaying=\(AVAudioSession.sharedInstance().isOtherAudioPlaying) outputVolume=\(AVAudioSession.sharedInstance().outputVolume)")
        case "pause":
            self.state.isPlaying = false
            NotificationCenter.default.post(name: .enginePagePaused, object: nil)
        case "progress":
            self.state.currentTime = Self.number(dict["currentTime"])
            self.state.duration = Self.number(dict["duration"])
        case "duration":
            self.state.duration = Self.number(dict["value"])
        case "finish":
            self.state.isPlaying = false
            NotificationCenter.default.post(name: .engineRequestNext, object: nil)
        case "error":
            self.state.errorMessage = dict["message"] as? String ?? "Playback error"
        default:
            break
        }
    }

    private static func number(_ any: Any?) -> Double {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String { return Double(s) ?? 0 }
        return 0
    }
}

extension Notification.Name {
    static let engineRequestNext = Notification.Name("EngineRequestNext")
    static let engineRequestPrevious = Notification.Name("EngineRequestPrevious")
    /// The Engine's page reported 'pause' (by the person, by the page, or by the system interrupting WebKit).
    static let enginePagePaused = Notification.Name("EnginePagePaused")
}

extension MediaEnginePlaybackEngine: WKScriptMessageHandler {
    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.messageHandlerName, let dict = message.body as? [String: Any] else { return }
        Task { @MainActor in self.handle(dict) }
    }
}

extension MediaEnginePlaybackEngine: WKNavigationDelegate {
    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor in self.recoverFromProcessTermination() }
    }
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.isReady = true
            self.domReadyAt = Date()
            if let pending = self.pendingTrack {
                self.pendingTrack = nil
                self.load(track: pending)
            }
        }
    }
    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.isReady = true; self.domReadyAt = Date() }
    }
}

// MARK: - Registry (one engine per active source)

@MainActor
final class MediaEnginePlaybackRegistry {
    static let shared = MediaEnginePlaybackRegistry()
    private var engines: [String: MediaEnginePlaybackEngine] = [:]
    private var activeSourceId: String?

    // Unlike a native AVPlayer, engine audio comes from a hidden WKWebView's
    // own media pipeline, which iOS does not reconcile automatically. Two
    // gaps this closes:
    //  1. Returning from background: WebKit can silently drop playback
    //     while the app was suspended even though nothing tells Swift that
    //     happened — EnginePlayerState.isPlaying and the Now Playing widget
    //     keep reporting "playing" while it's actually gone silent.
    //  2. Audio interruptions (calls, Siri, alarms, another app taking the
    //     session): the engine never observed these at all before, so the
    //     session could get stolen and never handed back.
    // Both are fixed the same way: remember whether we were actually
    // playing, and on the way back re-arm the audio session and re-issue
    // play() so the WKWebView's audio and the reported state agree again.
    private var wasPlayingBeforeInterruption = false

    // The current play-through queue and the index of whatever's playing
    // within it. Set whenever play(track:queue:) is called with a queue —
    // e.g. a tracklist's full track list, or search results' track rows —
    // so a natural-finish or hardware/media-key skip has something to
    // advance through.
    private var queue: [EngineTrack] = []
    private var queueIndex: Int = -1

    // Set to whatever track play(track:queue:) was most recently asked to
    // start, and cleared the moment EnginePlayerState actually confirms
    // isPlaying (i.e. the WebView's own 'play' postEvent landed). If the
    // app backgrounds before that confirmation ever arrives — very possible
    // since starting playback depends on WKWebView JS actually running,
    // which iOS is free to suspend the instant the app backgrounds (see the
    // "Native audio mirror — WHY THIS EXISTS" note at the top of this file)
    // — the track sits fully "loaded" (duration known) but never actually
    // starts, and nothing previously retried it. handleForeground() below
    // uses this to detect and recover from exactly that stuck state.
    private var pendingConfirmTrack: EngineTrack?
    private var playingConfirmationCancellable: AnyCancellable?
    private var suspendCancellable: AnyCancellable?
    private var errorCancellable: AnyCancellable?
    private var wantsPlaying = false

    private init() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleForeground() }
        }
        NotificationCenter.default.addObserver(
            forName: .enginePagePaused, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handlePagePaused() }
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            Task { @MainActor in self?.handleInterruption(note) }
        }
        NotificationCenter.default.addObserver(
            forName: .engineRequestNext, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.next() }
        }
        NotificationCenter.default.addObserver(
            forName: .engineRequestPrevious, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.previous() }
        }
        // Browser userscripts / background-media handling are off ONLY while a source is actually
        // playing. Short grace period so track-to-track changes don't flap it.
        // The media source is "on" from the moment the person starts it until THEY pause it, the queue ends
        // or it errors. A pause the system makes (app switch, background) does NOT turn it off, otherwise
        // the browser would wake up and take the audio session while the source is only briefly paused.
        self.suspendCancellable = EnginePlayerState.shared.$isPlaying
            .removeDuplicates()
            .sink { [weak self] playing in
                // "Playing" for the session guard means the person WANTS playback, not just that the page
                // is currently playing: WebKit reports 'pause' when the app backgrounds, and treating
                // that as "not playing" let handleForeground() re-activate the session and pause it again.
                AppAudioSession.enginePlaying = playing || (self?.wantsPlaying ?? false)
                if playing { self?.setWantsPlaying(true) }
            }
        self.errorCancellable = EnginePlayerState.shared.$errorMessage
            .sink { [weak self] message in if message != nil { self?.setWantsPlaying(false) } }
        // WebKit pauses the hidden page when the app backgrounds: if the person still wants playback, re-issue play().
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resumeInBackgroundIfWanted() }
        }
        self.playingConfirmationCancellable = EnginePlayerState.shared.$isPlaying
            .sink { [weak self] isPlaying in
                if isPlaying { self?.pendingConfirmTrack = nil }
            }
    }

    /// Media source on => no browser userscripts and no browser background media (and the reverse).
    private func setWantsPlaying(_ on: Bool) {
        self.wantsPlaying = on
        AppAudioSession.enginePlaying = on || EnginePlayerState.shared.isPlaying
        
    }

    private func resumeInBackgroundIfWanted() {
        self.lastLifecycleChange = Date()
        guard self.wantsPlaying, let engine = self.activeEngine() else { return }
        EngineAudioSession.activate()
        for delay in [0.25, 1.0, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.wantsPlaying,
                      UIApplication.shared.applicationState == .background,
                      !EnginePlayerState.shared.isPlaying else { return }
                engine.playIfPaused()
            }
        }
    }

    

    private func activeEngine() -> MediaEnginePlaybackEngine? {
        guard let id = self.activeSourceId else { return nil }
        return self.engines[id]
    }

    // WebKit interrupts the page's own audio session when the app is suspended and again when it returns
    // ("AudioSession::beginInterruption but session is already interrupted!"), and the resulting 'pause'
    // lands AFTER willEnterForeground, undoing any resume issued there. So a pause that arrives shortly
    // after a background/foreground change, while the person still wants playback, is retried.
    private var lastLifecycleChange = Date.distantPast
    private var resumeGeneration = 0

    private func handlePagePaused() {
        guard self.wantsPlaying, Date().timeIntervalSince(self.lastLifecycleChange) < 8 else { return }
        self.scheduleResumeRetries()
    }

    private func scheduleResumeRetries() {
        self.resumeGeneration += 1
        let generation = self.resumeGeneration
        for delay in [0.4, 1.2, 2.5, 4.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, generation == self.resumeGeneration, self.wantsPlaying,
                      !EnginePlayerState.shared.isPlaying, let engine = self.activeEngine() else { return }
                AppAudioSession.activate(force: true)   // the page is paused, so re-activating can't interrupt it
                engine.playIfPaused()
            }
        }
    }

    private func handleForeground() {
        guard let engine = self.activeEngine() else { return }
        self.lastLifecycleChange = Date()
        if self.wantsPlaying { self.scheduleResumeRetries() }
        EngineAudioSession.activate()
        // Only force a resume if we still believe we should be playing —
        // if the person paused before backgrounding, foregrounding
        // shouldn't start audio back up on its own.
        if EnginePlayerState.shared.isPlaying {
            engine.playIfPaused()      // was engine.play(): a toggle-style boppaPlay paused a playing page here
        } else if let stuck = self.pendingConfirmTrack {
            // Was asked to play but never got a confirmed 'play' before
            // backgrounding — the WebView's JS likely never got to run.
            // Now that we're foreground and it can, retry the load.
            engine.load(track: stuck)
        } else if self.wantsPlaying {
            // The system paused it while we were away; the person never did.
            engine.playIfPaused()
        }
    }

    private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue),
              let engine = self.activeEngine() else { return }

        let reason = (info[AVAudioSessionInterruptionReasonKey] as? UInt).map { String($0) } ?? "n/a"
        let kind = type == .began ? "began" : "ended"
        let other = AVAudioSession.sharedInstance().isOtherAudioPlaying
        engineLog.info("Audio interruption \(kind, privacy: .public) reason=\(reason, privacy: .public) otherAudio=\(other)")

        switch type {
        case .began:
            // WebKit pauses the page itself. Don't send boppaPause too: toggle-style scripts would un-pause it.
            self.wasPlayingBeforeInterruption = EnginePlayerState.shared.isPlaying || self.wantsPlaying
        case .ended:
            let shouldResume = (info[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            if shouldResume && self.wasPlayingBeforeInterruption {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    AppAudioSession.activate(force: true)
                    engine.playIfPaused()
                }
            }
        @unknown default:
            break
        }
    }

    func play(track: EngineTrack, queue: [EngineTrack]? = nil) {
        if let queue, let idx = queue.firstIndex(of: track) {
            self.queue = queue
            self.queueIndex = idx
        } else {
            self.queue = [track]
            self.queueIndex = 0
        }

        guard let source = MediaEngineStore.shared.source(id: track.mediaSourceId) else { return }
        MusicPlayerEngine.shared.pause()
        self.setWantsPlaying(true)

        if self.activeSourceId != track.mediaSourceId {
            if let previousId = self.activeSourceId {
                self.engines[previousId]?.tearDown()
                self.engines.removeValue(forKey: previousId)
            }
            self.engines[source.id] = MediaEnginePlaybackEngine(source: source)
            self.activeSourceId = source.id
        }
        // Mark this as the track we're waiting to hear a confirmed 'play'
        // for. If the app backgrounds before that confirmation lands, the
        // WebView's JS may never get to run boppaPlay(), and playback will
        // sit stuck at 0:00 with EnginePlayerState.isPlaying still false.
        // handleForeground() checks this on the way back to detect and
        // retry exactly that case — it's cleared automatically once
        // isPlaying actually flips to true (see playingConfirmationCancellable).
        self.pendingConfirmTrack = track

        // load(track:) alone — it chains boppaPlay() itself once the real
        // track data has landed (see performLoad). Don't also call `.play()`
        // here: load() can defer while the webview finishes navigating, and
        // a `.play()` fired in that window would hit boppaPlay() before any
        // track was loaded.
        self.engines[source.id]?.load(track: track)
        CarLink.shared.playing(.source(track))
    }

    /// Advances to the next track in the current queue, if there is one.
    /// No-ops at the end of the queue rather than looping or stopping.
    func next() {
        guard !self.queue.isEmpty else { return }
        let newIndex = self.queueIndex + 1
        guard newIndex < self.queue.count else {
            self.setWantsPlaying(false)   // queue finished
            return
        }
        self.play(track: self.queue[newIndex], queue: self.queue)
    }

    /// Steps back to the previous track in the current queue, if there is one.
    func previous() {
        guard !self.queue.isEmpty else { return }
        let newIndex = self.queueIndex - 1
        guard newIndex >= 0 else { return }
        self.play(track: self.queue[newIndex], queue: self.queue)
    }

    func togglePlayPause() {
        guard let id = self.activeSourceId, let engine = self.engines[id] else { return }
        if EnginePlayerState.shared.isPlaying {
            self.setWantsPlaying(false)      // the person paused it
            engine.pauseIfPlaying()
        } else {
            self.setWantsPlaying(true)
            engine.playIfPaused()
        }
    }

    func seek(to seconds: Double) {
        guard let id = self.activeSourceId else { return }
        self.engines[id]?.seek(to: seconds)
        EnginePlayerState.shared.currentTime = seconds   // don't jump back until the page reports in
    }

    func stop() {
        guard let id = self.activeSourceId else { return }
        self.engines[id]?.stop()        // clears EnginePlayerState (hides the mini player)
        self.engines[id]?.tearDown()
        self.engines.removeValue(forKey: id)
        self.activeSourceId = nil
        EnginePlayerState.shared.errorMessage = nil
        self.queue = []
        self.queueIndex = -1
        self.setWantsPlaying(false)
    }
}

// MARK: - Minimal popup presenter (Boppa sources sometimes need a visible
// WKWebView for e.g. a captcha or an ad interstitial before playback continues)

enum EnginePopupPresenter {
    static func present(config: EnginePopupConfig, onDismiss: @escaping () -> Void) {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let root = scene.windows.first?.rootViewController else {
            onDismiss()
            return
        }
        let popupVC = EnginePopupViewController(config: config, onDismiss: onDismiss)
        let nav = UINavigationController(rootViewController: popupVC)
        root.present(nav, animated: true)
    }
}

private final class EnginePopupViewController: UIViewController {
    private let config: EnginePopupConfig
    private let onDismiss: () -> Void
    private lazy var webView: WKWebView = {
        let controller = WKUserContentController()
        for script in self.config.userScripts {
            controller.addUserScript(WKUserScript(source: script.content, injectionTime: script.injectionTime.wkTime, forMainFrameOnly: false))
        }
        let cfg = EngineWebKit.makeConfiguration()
        cfg.userContentController = controller
        // Without these, WKWebView requires an explicit user tap before any
        // video can start. Ad players commonly autoplay and only start
        // their own "Skip in Ns" countdown once that autoplay begins — if
        // it never gets permission to play, the ad (and its skip control)
        // can sit indefinitely with nothing visibly happening. The main
        // playback webview already sets these; this popup webview never did.
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let wv = WKWebView(frame: .zero, configuration: cfg)
        if let ua = self.config.customUserAgent { wv.customUserAgent = ua }
        return wv
    }()

    init(config: EnginePopupConfig, onDismiss: @escaping () -> Void) {
        self.config = config
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = self.config.title
        view.backgroundColor = .black
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(self.dismissTapped))
        self.webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self.webView)
        NSLayoutConstraint.activate([
            self.webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            self.webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        if let url = URL(string: self.config.url) { self.webView.load(URLRequest(url: url)) }
    }

    @objc private func dismissTapped() {
        self.presentingViewController?.dismiss(animated: true) { self.onDismiss() }
    }
}
