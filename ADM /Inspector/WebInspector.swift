import UIKit
import WebKit

/// In-app DevTools for a WKWebView: Console, Network, Elements, Storage.
///
///     private let inspector = WebInspector()
///     inspector.attach(to: webView)          // once, after creating the web view
///     inspector.toggle(from: self)           // from a button / menu
///     inspector.detach()                     // when the tab / controller goes away
///
/// One inspector per web view (per tab). `attach(to:)` can be re-called with another
/// web view; logs reset when the target changes.
@MainActor
final class WebInspector: NSObject {

    // MARK: State

    private(set) var console: [ConsoleEntry] = []
    private(set) var network: [NetworkEntry] = []
    private(set) var pageURL: URL?
    private(set) var pageTitle: String?
    private(set) weak var webView: WKWebView?

    var preserveLog = false
    var maxConsoleEntries = 2_000
    var maxNetworkEntries = 500

    // MARK: Observers (single slot each, owned by whichever panel is visible)

    var onConsoleChange: (() -> Void)?
    var onNetworkChange: (() -> Void)?
    var onDOMChange: (() -> Void)?
    var onNavigation: ((_ isReady: Bool) -> Void)?
    var onPicked: ((Int) -> Void)?

    // MARK: Network observers (multicast)
    //
    // `onNetworkChange` is a single slot owned by whichever panel is visible.
    // Anything that must keep listening regardless of the UI (the Playground
    // recorder) subscribes here instead. Observers survive `endInspection()`,
    // `detach()` and navigation-time log clears.

    enum NetworkEvent {
        case added(NetworkEntry)
        case updated(NetworkEntry)   // response arrived / request failed
        case cleared                 // the inspector's own log was reset
    }

    private var networkObservers: [UUID: @MainActor (NetworkEvent) -> Void] = [:]

    @discardableResult
    func observeNetwork(_ handler: @escaping @MainActor (NetworkEvent) -> Void) -> UUID {
        let token = UUID()
        networkObservers[token] = handler
        return token
    }

    func removeNetworkObserver(_ token: UUID) {
        networkObservers[token] = nil
    }

    private func emit(_ event: NetworkEvent) {
        for handler in networkObservers.values { handler(event) }
    }

    // MARK: Private

    nonisolated static let bridgeName = "wiBridge"
    private var networkIndex: [String: NetworkEntry] = [:]
    private let bridge = Bridge()
    private weak var presented: UINavigationController?

    override init() {
        super.init()
        bridge.owner = self
    }

    // MARK: Attach / detach

    func attach(to webView: WKWebView) {
        let changed = self.webView !== webView
        detach()
        if changed {
            clearConsole()
            clearNetwork()
        }
        self.webView = webView

        let ucc = webView.configuration.userContentController
        ucc.removeScriptMessageHandler(forName: Self.bridgeName)
        ucc.add(bridge, name: Self.bridgeName)
        ucc.addUserScript(WKUserScript(source: InspectorScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: false))

        // Page already loaded? Inject into the live document too (script is idempotent).
        if webView.url != nil {
            webView.evaluateJavaScript(InspectorScript.source + "\n;window.__wi && window.__wi.setEnabled(true);", completionHandler: nil)
        }
    }

    func detach() {
        guard let webView else { return }
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.bridgeName)
        webView.evaluateJavaScript("window.__wi && window.__wi.setEnabled(false)", completionHandler: nil)
        self.webView = nil
    }

    // MARK: Presentation

    var isPresented: Bool { presented?.presentingViewController != nil }

    func toggle(from presenter: UIViewController) {
        if isPresented { dismissInspector() } else { present(from: presenter) }
    }

    func dismissInspector(animated: Bool = true) {
        presented?.dismiss(animated: animated)
    }

    func present(from presenter: UIViewController, animated: Bool = true) {
        guard !isPresented else { return }
        let theme = InspectorTheme.current

        let root = InspectorViewController(inspector: self)
        let nav = UINavigationController(rootViewController: root)
        nav.setNavigationBarHidden(true, animated: false)
        nav.overrideUserInterfaceStyle = .dark
        nav.modalPresentationStyle = .pageSheet

        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = theme.surface
        appearance.titleTextAttributes = [.foregroundColor: theme.text]
        nav.navigationBar.standardAppearance = appearance
        nav.navigationBar.scrollEdgeAppearance = appearance
        nav.navigationBar.tintColor = theme.accent

        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.selectedDetentIdentifier = .medium
            sheet.largestUndimmedDetentIdentifier = .medium   // page stays interactive at half height
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
            sheet.preferredCornerRadius = 20
        }

        var top = presenter
        while let next = top.presentedViewController { top = next }
        top.present(nav, animated: animated)
        presented = nav
    }

    /// Called by the UI when the sheet goes away.
    func endInspection() {
        onConsoleChange = nil
        onNetworkChange = nil
        onDOMChange = nil
        onNavigation = nil
        onPicked = nil
        setPicking(false)
        clearHighlight()
    }

    // MARK: Console

    func clearConsole() {
        console.removeAll()
        onConsoleChange?()
    }

    func clearNetwork() {
        network.removeAll()
        networkIndex.removeAll()
        emit(.cleared)
        onNetworkChange?()
    }

    private func append(_ entry: ConsoleEntry) {
        console.append(entry)
        if console.count > maxConsoleEntries {
            console.removeFirst(console.count - maxConsoleEntries)
        }
        onConsoleChange?()
    }

    /// Runs code in the page's main world. Tries expression form first (so the value is echoed),
    /// then falls back to statement form. Works on pages with a strict CSP (no page-side eval).
    func evaluate(_ code: String) async {
        guard let webView else { return }
        append(ConsoleEntry(level: .input, text: code, date: Date()))
        let result = await run(code, in: webView)
        append(ConsoleEntry(level: result.ok ? .result : .error, text: result.text, date: Date()))
    }

    private func run(_ code: String, in webView: WKWebView) async -> (ok: Bool, text: String) {
        var trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix(";") {
            trimmed.removeLast()
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let expressionBody = """
        try {
          const __r = await (async () => (\(trimmed)
          ))();
          return { ok: true, v: window.__wi.fmt(__r, 0) };
        } catch (e) {
          return { ok: false, v: String(e) };
        }
        """
        let statementBody = """
        try {
        \(code)
          return { ok: true, v: 'undefined' };
        } catch (e) {
          return { ok: false, v: String(e) };
        }
        """

        var lastError = "Unknown error"
        for body in [expressionBody, statementBody] {
            do {
                let r = try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
                if let d = r as? [String: Any], let ok = d["ok"] as? Bool {
                    return (ok, d["v"] as? String ?? "")
                }
                return (true, r.map { "\($0)" } ?? "undefined")
            } catch {
                lastError = Self.describe(error)   // compile-time failure -> try next form
            }
        }
        return (false, lastError)
    }

    // MARK: JS API (DOM / storage)

    func call<T: Decodable>(_ function: String, _ args: [Any] = []) async throws -> T {
        guard let webView else { throw NSError(domain: "WebInspector", code: 1, userInfo: [NSLocalizedDescriptionKey: "Inspector is not attached to a web view"]) }
        var dict: [String: Any] = [:]
        for (i, a) in args.enumerated() { dict["a\(i)"] = a }
        let names = (0..<args.count).map { "a\($0)" }.joined(separator: ", ")
        let body = "return JSON.stringify(window.__wi.\(function)(\(names)));"
        let result = try await webView.callAsyncJavaScript(body, arguments: dict, in: nil, contentWorld: .page)
        guard let json = result as? String, let data = json.data(using: .utf8) else {
            throw NSError(domain: "WebInspector", code: 2, userInfo: [NSLocalizedDescriptionKey: "No result from page"])
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Runs a mutating JS API call. Returns an error message, or nil on success.
    @discardableResult
    func perform(_ function: String, _ args: [Any] = []) async -> String? {
        do {
            let r: InspectorOK = try await call(function, args)
            return r.ok ? nil : (r.error ?? "Failed")
        } catch {
            return Self.describe(error)
        }
    }

    func domChildren(of id: Int) async throws -> [DOMNodeDTO] { try await call("children", [id]) }
    func domInfo(_ id: Int) async throws -> DOMInfo { try await call("info", [id]) }
    func domChain(_ id: Int) async throws -> [Int] { try await call("chain", [id]) }

    func highlight(_ id: Int, scroll: Bool = false) {
        Task { _ = await perform("highlight", [id, scroll]) }
    }

    func clearHighlight() {
        Task { _ = await perform("clearHighlight") }
    }

    func setPicking(_ on: Bool) {
        Task { _ = await perform("pick", [on]) }
    }

    // MARK: Storage

    func storageItems(_ kind: StorageKind) async -> (items: [(key: String, value: String)], error: String?) {
        do {
            let r: StorageListResult = try await call("storage", [kind.rawValue])
            let items = r.items.compactMap { $0.count == 2 ? (key: $0[0], value: $0[1]) : nil }
            return (items, r.ok ? nil : r.error)
        } catch {
            return ([], Self.describe(error))
        }
    }

    func storageValue(_ kind: StorageKind, key: String) async -> String? {
        let r: StorageValueResult? = try? await call("getItem", [kind.rawValue, key])
        return r?.value
    }

    func setStorage(_ kind: StorageKind, key: String, value: String) async -> String? {
        await perform("setItem", [kind.rawValue, key, value])
    }

    func removeStorage(_ kind: StorageKind, key: String) async -> String? {
        await perform("removeItem", [kind.rawValue, key])
    }

    func clearStorage(_ kind: StorageKind) async -> String? {
        await perform("clearStorage", [kind.rawValue])
    }

    // MARK: Cookies (native store, so HttpOnly cookies are included)

    func cookies() async -> [HTTPCookie] {
        guard let webView else { return [] }
        let all = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard let host = webView.url?.host else { return all.sorted { $0.name < $1.name } }
        return all
            .filter { cookie in
                let d = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
                return host == d || host.hasSuffix("." + d)
            }
            .sorted { $0.name < $1.name }
    }

    func setCookie(_ cookie: HTTPCookie) async {
        await webView?.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
    }

    func deleteCookie(_ cookie: HTTPCookie) async {
        await webView?.configuration.websiteDataStore.httpCookieStore.deleteCookie(cookie)
    }

    // MARK: Errors

    nonisolated static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if let m = ns.userInfo["WKJavaScriptExceptionMessage"] as? String { return m }
        return ns.localizedDescription
    }

    // MARK: Message handling

    private final class Bridge: NSObject, WKScriptMessageHandler {
        weak var owner: WebInspector?

        @MainActor
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            owner?.handle(message)
        }
    }

    private func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
    private func int(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue }

    private func date(fromMillis v: Any?) -> Date {
        Date(timeIntervalSince1970: (num(v) ?? Date().timeIntervalSince1970 * 1000) / 1000)
    }

    fileprivate func handle(_ message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let type = m["t"] as? String else { return }

        switch type {
        case "console":
            let level = ConsoleEntry.Level(rawValue: m["l"] as? String ?? "log") ?? .log
            append(ConsoleEntry(level: level, text: m["a"] as? String ?? "", date: date(fromMillis: m["ts"]), sourceURL: m["u"] as? String))

        case "clear":
            if !preserveLog { clearConsole() }

        case "net":
            guard let id = m["id"] as? String else { return }
            let entry = NetworkEntry(
                id: id,
                kind: NetworkEntry.Kind(rawValue: m["k"] as? String ?? "fetch") ?? .fetch,
                method: m["m"] as? String ?? "GET",
                url: m["u"] as? String ?? "",
                started: date(fromMillis: m["ts"])
            )
            entry.requestHeaders = m["rh"] as? [String: String] ?? [:]
            entry.requestBody = m["rb"] as? String
            register(entry)

        case "netEnd":
            guard let id = m["id"] as? String, let entry = networkIndex[id] else { return }
            entry.status = int(m["s"])
            entry.statusText = m["st"] as? String
            entry.responseHeaders = m["rsh"] as? [String: String] ?? [:]
            entry.mimeType = m["mime"] as? String
            entry.size = int(m["size"])
            entry.responseBody = m["body"] as? String
            entry.error = m["err"] as? String
            if let end = num(m["te"]) {
                entry.duration = max(0, end / 1000 - entry.started.timeIntervalSince1970)
            }
            entry.state = entry.error != nil ? .failed : .finished
            emit(.updated(entry))
            onNetworkChange?()

        case "res":
            guard let id = m["id"] as? String else { return }
            let entry = NetworkEntry(
                id: id,
                kind: NetworkEntry.Kind(rawValue: m["k"] as? String ?? "resource") ?? .resource,
                method: "GET",
                url: m["u"] as? String ?? "",
                started: date(fromMillis: m["ts"])
            )
            entry.initiator = m["it"] as? String
            entry.duration = (num(m["d"]) ?? 0) / 1000
            entry.size = int(m["size"])
            if let s = int(m["s"]), s > 0 { entry.status = s }
            entry.state = .finished
            register(entry)

        case "nav":
            let isReady = (m["phase"] as? String) == "ready"
            pageURL = (m["u"] as? String).flatMap(URL.init(string:))
            if let title = m["title"] as? String, !title.isEmpty { pageTitle = title }
            if !isReady && !preserveLog {
                console.removeAll()
                network.removeAll()
                networkIndex.removeAll()
                emit(.cleared)
                onConsoleChange?()
                onNetworkChange?()
            }
            onNavigation?(isReady)

        case "dom":
            onDOMChange?()

        case "picked":
            if let id = int(m["id"]) { onPicked?(id) }

        default:
            break
        }
    }

    private func register(_ entry: NetworkEntry) {
        network.append(entry)
        networkIndex[entry.id] = entry
        emit(.added(entry))
        if network.count > maxNetworkEntries {
            let dropped = Array(network.prefix(network.count - maxNetworkEntries))
            for d in dropped { networkIndex[d.id] = nil }
            network.removeFirst(dropped.count)
        }
        onNetworkChange?()
    }
}
