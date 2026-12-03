//
//  PlaygroundRecorder.swift
//  Addon Playground — Stage 1 (tasks 1.2 – 1.7)
//
//  Listens to `WebInspector` (multicast network observer), keeps its OWN copy
//  of every exchange so the inspector's 500-entry cap and its log reset on
//  navigation no longer lose data, and enriches each exchange with what the
//  injected JS cannot see:
//
//      • User-Agent / Accept-Language   (navigator, once per session)
//      • Cookie header incl. HttpOnly   (WKHTTPCookieStore)
//      • Referer / Origin               (derived from page URL + request URL)
//      • Document HTML                  (URLSession replay with the same cookies + UA,
//                                        plus the rendered outerHTML snapshot)
//
//  Pinned requests become steps of a `RecipeDraft`, persisted by `PlaygroundStore`.
//

import UIKit
import WebKit

@MainActor
final class PlaygroundRecorder: ObservableObject {

    static let shared = PlaygroundRecorder()

    // MARK: Options

    /// Also record images / CSS / scripts (off: only fetch, XHR and documents).
    @Published var includeAssets = false
    /// Replay each top-level document with URLSession so the HTML a scraper will receive is stored.
    /// This sends ONE extra GET per page load while recording.
    @Published var refetchDocuments = true
    let maxExchanges = 5_000

    // MARK: State

    @Published private(set) var isRecording = false
    @Published private(set) var session: RecordingSession?
    @Published private(set) var sessions: [RecordingSession] = []
    @Published private(set) var drafts: [RecipeDraft] = []
    @Published private(set) var activeDraftID: UUID?
    @Published private(set) var capReached = false

    var activeDraft: RecipeDraft? { drafts.first { $0.id == activeDraftID } }
    var canRecord: Bool { inspector?.webView != nil }
    /// The browser tab's inspector (used by "Pick in the browser").
    var liveInspector: WebInspector? { inspector }
    /// Recording is refused in private tabs: it writes cookies and tokens to disk.
    var isPrivateTab: Bool { inspector?.webView?.configuration.websiteDataStore.isPersistent == false }

    // MARK: Private

    private let store = PlaygroundStore.shared
    private weak var inspector: WebInspector?
    private var observerToken: UUID?
    private var index: [String: Int] = [:]          // exchange id → position in session.exchanges
    private var inflight: Set<String> = []
    private var saveTask: Task<Void, Never>?
    private var identityCache: (ua: String, lang: String)?
    private var cookieCache: (date: Date, cookies: [HTTPCookie])?
    private static let activeDraftKey = "playground.activeDraft"

    private init() {
        sessions = store.loadSessions()
        drafts = store.loadDrafts()
        if let raw = UserDefaults.standard.string(forKey: Self.activeDraftKey),
           let id = UUID(uuidString: raw), drafts.contains(where: { $0.id == id }) {
            activeDraftID = id
        } else {
            activeDraftID = drafts.first?.id
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.flush() }
        }
    }

    // MARK: Attach

    /// Call whenever the browser (re)creates its `WebInspector`. Safe to call repeatedly.
    func attach(to inspector: WebInspector) {
        if self.inspector === inspector { return }
        if let old = self.inspector, let token = observerToken { old.removeNetworkObserver(token) }
        self.inspector = inspector
        identityCache = nil
        observerToken = inspector.observeNetwork { [weak self] event in self?.handle(event) }
    }

    // MARK: Recording

    @discardableResult
    func startRecording(name: String? = nil) async -> Bool {
        guard !isRecording, let inspector, let wv = inspector.webView, !isPrivateTab else { return false }
        identityCache = nil
        let identity = await identity(for: wv)

        var s = RecordingSession(name: name ?? Self.defaultName(for: inspector.pageURL))
        s.userAgent = identity.ua
        s.acceptLanguage = identity.lang
        session = s
        sessions.insert(s, at: 0)
        index = [:]
        inflight = []
        capReached = false
        isRecording = true

        // Whatever the current page already requested belongs to the recording too.
        for entry in inspector.network { ingest(entry) }
        store.save(s)
        return true
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        session?.ended = Date()
        saveTask?.cancel()
        commitSession()
    }

    func deleteSession(_ id: UUID) {
        if session?.id == id { if isRecording { stopRecording() }; session = nil; index = [:] }
        sessions.removeAll { $0.id == id }
        store.deleteSession(id)
    }

    func flush() {
        saveTask?.cancel()
        commitSession()
        store.flush()
    }

    // MARK: Import

    /// Adds an imported draft (new id) and makes it the active one.
    func importDraft(_ d: RecipeDraft) {
        drafts.insert(d, at: 0)
        store.save(d)
        setActiveDraft(d.id)
    }

    /// Adds an imported recording (new id).
    func importSession(_ s: RecordingSession) {
        sessions.insert(s, at: 0)
        store.save(s)
    }

    // MARK: Network events

    private func handle(_ event: WebInspector.NetworkEvent) {
        guard isRecording else { return }
        // The inspector follows the browser into a private tab (same inspector, new web view).
        // Recording there would write private cookies and tokens to disk: stop instead.
        if isPrivateTab {
            stopRecording()
            return
        }
        switch event {
        case .added(let entry):   ingest(entry)
        case .updated(let entry): finalize(entry)
        case .cleared:            break   // the session keeps its own copy — that is the point
        }
    }

    private func ingest(_ entry: NetworkEntry) {
        guard isRecording, session != nil, index[entry.id] == nil else { return }
        if entry.kind == .resource && !includeAssets { return }
        guard session!.exchanges.count < maxExchanges else { capReached = true; return }

        var ex = RecordedExchange(id: entry.id, kind: entry.kind.rawValue, method: entry.method,
                                  url: entry.url, started: entry.started)
        ex.pageURL = inspector?.pageURL?.absoluteString
        ex.initiator = entry.initiator
        copy(entry, into: &ex)
        session!.exchanges.append(ex)
        index[entry.id] = session!.exchanges.count - 1
        scheduleSave()

        if entry.state != .pending { finalize(entry) }
    }

    private func finalize(_ entry: NetworkEntry) {
        guard session != nil, let i = index[entry.id] else { return }
        guard inflight.insert(entry.id).inserted else { return }
        copy(entry, into: &session!.exchanges[i])
        let snapshot = session!.exchanges[i]
        let sessionID = session!.id

        // Plain assets need no enrichment.
        if snapshot.kind == NetworkEntry.Kind.resource.rawValue {
            var done = snapshot
            done.finished = true
            apply(done, sessionID: sessionID)
            return
        }
        let ua = session!.userAgent, lang = session!.acceptLanguage
        Task { [weak self] in
            guard let self else { return }
            let done = await self.enriched(snapshot, userAgent: ua, acceptLanguage: lang)
            self.apply(done, sessionID: sessionID)
        }
    }

    private func apply(_ ex: RecordedExchange, sessionID: UUID) {
        inflight.remove(ex.id)
        guard session?.id == sessionID, let i = index[ex.id] else { return }
        session!.exchanges[i] = ex
        scheduleSave()
    }

    private func copy(_ e: NetworkEntry, into ex: inout RecordedExchange) {
        ex.requestHeaders = e.requestHeaders
        ex.requestBody = e.requestBody
        ex.status = e.status ?? ex.status
        ex.statusText = e.statusText ?? ex.statusText
        if !e.responseHeaders.isEmpty { ex.responseHeaders = e.responseHeaders }
        ex.mimeType = e.mimeType ?? ex.mimeType
        ex.size = e.size ?? ex.size
        ex.duration = e.duration ?? ex.duration
        ex.error = e.error
        if let body = e.responseBody, !body.isEmpty {
            ex.bodyRef = store.storeBody(body)
            ex.bodySource = .page
        }
    }

    // MARK: Enrichment (1.3, 1.4)

    private func enriched(_ input: RecordedExchange, userAgent: String, acceptLanguage: String) async -> RecordedExchange {
        var ex = input
        guard let url = URL(string: ex.url) else { ex.finished = true; return ex }

        let matching = Self.cookies(for: url, in: await currentCookies())
        ex.cookies = matching.map(CookieSnapshot.init)

        var inferred: [String: String] = [:]
        if !userAgent.isEmpty      { inferred["User-Agent"] = userAgent }
        if !acceptLanguage.isEmpty { inferred["Accept-Language"] = acceptLanguage }
        if !matching.isEmpty {
            inferred["Cookie"] = matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        }
        if ex.kind != "document" {
            if let r = Self.referer(page: ex.pageURL, request: url) { inferred["Referer"] = r }
            if let o = Self.origin(page: ex.pageURL, request: url, method: ex.method) { inferred["Origin"] = o }
        }
        ex.inferredHeaders = inferred

        if ex.kind == "document" {
            if refetchDocuments { await refetch(&ex, url: url) }
            await snapshotRendered(&ex, url: url)
        }
        ex.finished = true
        return ex
    }

    private static let plainSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    /// What a scraper will actually receive: same URL, same UA, same cookies, no JS.
    private func refetch(_ ex: inout RecordedExchange, url: URL) async {
        var req = URLRequest(url: url)
        req.httpShouldHandleCookies = false
        for (k, v) in ex.inferredHeaders { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await Self.plainSession.data(for: req)
            guard let http = response as? HTTPURLResponse else { return }
            var headers: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                if let k = k as? String, let v = v as? String { headers[k.lowercased()] = v }
            }
            ex.status = http.statusCode
            ex.responseHeaders = headers
            ex.mimeType = http.mimeType ?? ex.mimeType
            ex.size = data.count
            if data.count <= 3_000_000, let text = Self.decode(data, response: http) {
                ex.bodyRef = store.storeBody(text)
                ex.bodySource = .refetch
            }
            if http.statusCode >= 400 {
                ex.notes.append("Replaying this page with URLSession returned HTTP \(http.statusCode). The site probably needs the WebView (challenge / JS-built token) — Stage 5.4.")
            }
        } catch {
            ex.notes.append("Replay failed: \(error.localizedDescription)")
        }
    }

    /// The DOM as rendered at load — the tree the element picker works on.
    private func snapshotRendered(_ ex: inout RecordedExchange, url: URL) async {
        guard let wv = inspector?.webView,
              Self.stripFragment(wv.url) == Self.stripFragment(url) else {
            ex.notes.append("The page navigated away before its rendered DOM could be snapshotted.")
            return
        }
        let result = try? await wv.evaluateJavaScript("document.documentElement.outerHTML")
        if let html = result as? String, !html.isEmpty {
            ex.renderedBodyRef = store.storeBody(html)
        }
    }

    // MARK: Identity & cookies

    private func identity(for wv: WKWebView) async -> (ua: String, lang: String) {
        if let identityCache { return identityCache }
        let js = "JSON.stringify({ua: navigator.userAgent, langs: (navigator.languages && navigator.languages.length ? navigator.languages.join(',') : navigator.language) || ''})"
        var ua = wv.customUserAgent ?? ""
        var lang = ""
        let result = try? await wv.evaluateJavaScript(js)
        if let raw = result as? String,
           let data = raw.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            ua = obj["ua"] ?? ua
            let langs = (obj["langs"] ?? "").split(separator: ",").map(String.init)
            lang = langs.enumerated().map { i, l in
                i == 0 ? l : "\(l);q=\(String(format: "%.1f", max(0.1, 1.0 - Double(i) * 0.1)))"
            }.joined(separator: ",")
        }
        identityCache = (ua, lang)
        return (ua, lang)
    }

    private func currentCookies() async -> [HTTPCookie] {
        if let cache = cookieCache, Date().timeIntervalSince(cache.date) < 0.5 { return cache.cookies }
        let all = await inspector?.cookies() ?? []
        cookieCache = (Date(), all)
        return all
    }

    // MARK: Header derivation (pure helpers)

    static func cookies(for url: URL, in all: [HTTPCookie]) -> [HTTPCookie] {
        let host = url.host?.lowercased() ?? ""
        let path = url.path.isEmpty ? "/" : url.path
        let secure = url.scheme == "https"
        let now = Date()
        return all.filter { c in
            var domain = c.domain.lowercased()
            let isDomainCookie = domain.hasPrefix(".")
            if isDomainCookie { domain.removeFirst() }
            let domainOK = isDomainCookie ? (host == domain || host.hasSuffix("." + domain)) : host == domain
            let cookiePath = c.path.isEmpty ? "/" : c.path
            let prefix = cookiePath.hasSuffix("/") ? cookiePath : cookiePath + "/"
            let pathOK = path == cookiePath || path.hasPrefix(prefix)
            let live = c.expiresDate.map { $0 > now } ?? true
            return domainOK && pathOK && live && (!c.isSecure || secure)
        }
        .sorted { $0.path.count > $1.path.count }
    }

    private static func originString(_ url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host else { return nil }
        if let port = url.port { return "\(scheme)://\(host):\(port)" }
        return "\(scheme)://\(host)"
    }

    private static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        originString(a)?.lowercased() == originString(b)?.lowercased()
    }

    static func referer(page: String?, request: URL) -> String? {
        guard let page, var comps = URLComponents(string: page) else { return nil }
        comps.fragment = nil
        guard let pageURL = comps.url else { return nil }
        if pageURL.scheme == "https", request.scheme == "http" { return nil }   // downgrade: browsers send none
        if sameOrigin(pageURL, request) { return pageURL.absoluteString }
        return originString(pageURL).map { $0 + "/" }                            // strict-origin-when-cross-origin
    }

    static func origin(page: String?, request: URL, method: String) -> String? {
        guard let page, let pageURL = URL(string: page) else { return nil }
        let simple = ["GET", "HEAD"].contains(method.uppercased())
        if simple && sameOrigin(pageURL, request) { return nil }
        return originString(pageURL)
    }

    private static func stripFragment(_ url: URL?) -> String? {
        guard let url, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        c.fragment = nil
        return c.string
    }

    private static func decode(_ data: Data, response: HTTPURLResponse) -> String? {
        if let name = response.textEncodingName {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId {
                let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if let s = String(data: data, encoding: enc) { return s }
            }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private static func defaultName(for url: URL?) -> String {
        let f = DateFormatter()
        f.dateFormat = "MMM d, HH:mm"
        return "\(url?.host ?? "Session") · \(f.string(from: Date()))"
    }

    // MARK: Persistence of the live session

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self else { return }
            self.commitSession()
        }
    }

    private func commitSession() {
        guard let s = session else { return }
        store.save(s)
        if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i] = s }
    }

    // MARK: Pinning (1.6, 1.7)

    /// Pins a request from the Network panel. Works whether or not a recording is running:
    /// the step embeds its own enriched copy of the exchange.
    @discardableResult
    func pin(entry: NetworkEntry, role: StepRole, title: String? = nil) async -> PinnedStep? {
        var ex: RecordedExchange
        if let s = session, let i = index[entry.id], s.exchanges[i].finished {
            ex = s.exchanges[i]
        } else {
            ex = RecordedExchange(id: entry.id, kind: entry.kind.rawValue, method: entry.method,
                                  url: entry.url, started: entry.started)
            ex.pageURL = inspector?.pageURL?.absoluteString
            ex.initiator = entry.initiator
            copy(entry, into: &ex)
            guard let wv = inspector?.webView else { return nil }
            let id = await identity(for: wv)
            ex = await enriched(ex, userAgent: id.ua, acceptLanguage: id.lang)
        }
        return addStep(exchange: ex, role: role, title: title)
    }

    /// Pins an exchange that is already stored (from the session browser).
    @discardableResult
    func pin(exchange: RecordedExchange, role: StepRole, title: String? = nil) -> PinnedStep {
        addStep(exchange: exchange, role: role, title: title)
    }

    private func addStep(exchange: RecordedExchange, role: StepRole, title: String?) -> PinnedStep {
        let step = PinnedStep(role: role, title: title ?? "\(role.title): \(exchange.displayName)", exchange: exchange)
        var draft = ensureDraft()
        draft.steps.append(step)
        draft.updated = Date()
        update(draft)
        return step
    }

    // MARK: Drafts

    @discardableResult
    func newDraft(name: String? = nil) -> RecipeDraft {
        let d = RecipeDraft(name: name ?? "Draft \(drafts.count + 1)")
        drafts.insert(d, at: 0)
        store.save(d)
        setActiveDraft(d.id)
        return d
    }

    func setActiveDraft(_ id: UUID?) {
        activeDraftID = id
        UserDefaults.standard.set(id?.uuidString, forKey: Self.activeDraftKey)
    }

    func deleteDraft(_ id: UUID) {
        drafts.removeAll { $0.id == id }
        store.deleteDraft(id)
        if activeDraftID == id { setActiveDraft(drafts.first?.id) }
    }

    func renameDraft(_ id: UUID, to name: String) {
        guard var d = drafts.first(where: { $0.id == id }) else { return }
        d.name = name; d.updated = Date(); update(d)
    }

    func removeStep(draft: UUID, step: UUID) {
        guard var d = drafts.first(where: { $0.id == draft }) else { return }
        d.steps.removeAll { $0.id == step }; d.updated = Date(); update(d)
    }

    func setRole(draft: UUID, step: UUID, role: StepRole) {
        guard var d = drafts.first(where: { $0.id == draft }),
              let i = d.steps.firstIndex(where: { $0.id == step }) else { return }
        d.steps[i].role = role; d.updated = Date(); update(d)
    }

    func renameStep(draft: UUID, step: UUID, to title: String) {
        guard var d = drafts.first(where: { $0.id == draft }),
              let i = d.steps.firstIndex(where: { $0.id == step }) else { return }
        d.steps[i].title = title; d.updated = Date(); update(d)
    }

    func moveStep(draft: UUID, from: Int, to: Int) {
        guard var d = drafts.first(where: { $0.id == draft }),
              d.steps.indices.contains(from), d.steps.indices.contains(to) else { return }
        d.steps.insert(d.steps.remove(at: from), at: to)
        d.updated = Date(); update(d)
    }

    private func ensureDraft() -> RecipeDraft {
        if let d = activeDraft { return d }
        return newDraft()
    }

    private func update(_ d: RecipeDraft) {
        guard let i = drafts.firstIndex(where: { $0.id == d.id }) else { return }
        drafts[i] = d
        store.save(d)
    }

    // MARK: Export / bridging to the inspector's own UI

    func body(of ex: RecordedExchange) -> String? { ex.bodyRef.flatMap(store.loadBody) }
    func renderedBody(of ex: RecordedExchange) -> String? { ex.renderedBodyRef.flatMap(store.loadBody) }

    /// A `NetworkEntry` view of a stored exchange, so the existing `NetworkDetailViewController` can show it.
    func networkEntry(for ex: RecordedExchange) -> NetworkEntry {
        let e = NetworkEntry(id: ex.id, kind: NetworkEntry.Kind(rawValue: ex.kind) ?? .fetch,
                             method: ex.method, url: ex.url, started: ex.started)
        e.initiator = ex.initiator
        e.requestHeaders = ex.effectiveHeaders
        e.requestBody = ex.requestBody
        e.status = ex.status
        e.statusText = ex.statusText
        e.responseHeaders = ex.responseHeaders
        e.responseBody = body(of: ex)
        e.mimeType = ex.mimeType
        e.size = ex.size
        e.duration = ex.duration
        e.error = ex.error
        e.state = ex.error != nil ? .failed : (ex.finished ? .finished : .pending)
        return e
    }

    func exportHAR(_ s: RecordingSession) -> Data {
        InspectorExport.har(s.exchanges.map(networkEntry(for:)))
    }
}
