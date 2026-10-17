//
//  BrowserViewModel.swift
//  Grim
//
//  Created by rs on 29/07/2026.
//


//
//  BrowserView.swift
//  In-app browser with real download interception.
//
//  WKWebView normally either lets Safari handle a download or, on modern
//  iOS, silently uses its own WKDownload — neither gives us control over
//  HOW the file is fetched. This wrapper intercepts the navigation
//  response *before* WKWebView acts on it: if it looks like a download
//  (Content-Disposition: attachment, or a MIME type WKWebView can't
//  render inline), it cancels the in-browser navigation, syncs the
//  page's cookies into URLSession's cookie storage (so authenticated
//  downloads still work), and hands the URL to MultipartDownloadEngine
//  instead — which is what gets us the 4-way parallel download.
//
//  Requires iOS 15+
//

import SwiftUI
import Combine
import WebKit

// MARK: - Hosts that must download through WebKit

/// Hosts that refused the engine's own re-fetch (403 / expired / HTML stub). For these the
/// browser keeps WebKit's original response (`.download`) so no second request is made.
/// Persisted; reset by the Cleaner's "Site Data" option.
enum WebKitOnlyHosts {
    private static let key = "bs.webkitHosts"
    private static let lock = NSLock()
    /// Sites known to sit behind bot protection / single-use links: always WebKit-first.
    /// Matches the host and its subdomains (e.g. "vidtube.one" also covers "down.vidtube.one").
    private static let builtIn: Set<String> = ["vidtube.one"]
    private static var hosts: Set<String> = builtIn.union(UserDefaults.standard.stringArray(forKey: key) ?? [])

    static func contains(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func insert(_ host: String) {
        lock.lock(); defer { lock.unlock() }
        hosts.insert(host.lowercased())
        UserDefaults.standard.set(Array(hosts), forKey: key)
    }

    static func clear() {
        lock.lock(); defer { lock.unlock() }
        hosts = builtIn
        UserDefaults.standard.removeObject(forKey: key)
    }
}

// MARK: - Download routing

enum DownloadRouting {
    /// Query parameters that usually mean "signed / one-time link".
    /// x-amz-* and x-goog-* are left out on purpose: S3/GCS presigned links are multi-use and benefit from 4 parts.
    private static let tokenParams: Set<String> = [
        "token", "dl_token", "download_token", "ticket", "sig", "signature",
        "hmac", "hash", "expires", "expire", "exp", "verify", "auth"
    ]

    static func looksSingleUse(_ url: URL) -> Bool {
        let names = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.map { $0.name.lowercased() } ?? []
        return names.contains { tokenParams.contains($0) }
    }
}

// MARK: - Browser View Model

final class BrowserViewModel: ObservableObject {
    @Published var addressText: String
    @Published var currentURL: URL?
    @Published var isLoading: Bool = false
    @Published var loadingProgress: Double = 0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    /// Bottom toolbar auto-hides while the page is scrolled down.
    @Published var chromeHidden: Bool = false

    /// A saved login exists for this site and the page shows a password field
    /// (drives the "Autofill Password" pill).
    @Published var autofillAvailable: Bool = false
    /// Several saved logins match: the person picks one.
    @Published var autofillChoices: [PasswordEntry] = []
    /// Which login screen is showing: `.username` only for saved two-step logins.
    @Published var autofillStep: PasswordAutofill.Step = .password
    private var autofillRecheckTask: Task<Void, Never>?

    weak var webView: WKWebView?
    let engine: MultipartDownloadEngine

    /// In-app DevTools (Console / Network / Elements / Storage), wired to `webView`.
    private(set) var inspector: WebInspector?
    private var cancellables = Set<AnyCancellable>()

    // MARK: Tabs

    @Published var tabs: [BrowserTab] = []
    @Published var activeTabID: BrowserTab.ID?

    private var activeTabIndex: Int? {
        tabs.firstIndex(where: { $0.id == activeTabID })
    }

    /// Whether the active tab is private. Drives which data store the web view uses.
    var activeTabIsIncognito: Bool {
        activeTabIndex.map { tabs[$0].isIncognito } ?? false
    }

    /// Mode of the live web view (set by `WebView.makeUIView`). Differs from
    /// `activeTabIsIncognito` only while a rebuild is pending.
    var webViewIsIncognito = false

    /// One in-memory store shared by all private tabs (like Safari's private
    /// session). Replaced with a fresh one when the last private tab closes,
    /// which discards its cookies, cache and storage.
    private(set) var incognitoDataStore: WKWebsiteDataStore = .nonPersistent()

    private var faviconCache: [String: UIImage] = [:]

    init(engine: MultipartDownloadEngine, startURL: String = "https://Google.com") {
        self.engine = engine
        self.addressText = startURL

        // Reopen where the person left off (also survives a force-quit).
        let restored = Self.loadSession()
        if let restored {
            self.tabs = restored.tabs
            self.activeTabID = restored.active
            let tab = restored.tabs.first { $0.id == restored.active }
            self.addressText = tab?.addressText ?? startURL
            self.currentURL = tab?.url
        } else {
            let firstTab = BrowserTab(addressText: startURL)
            self.tabs = [firstTab]
            self.activeTabID = firstTab.id
        }
        let didRestore = restored != nil

        // Save the live URLs the moment the app leaves the foreground: a swipe-away
        // from the app switcher can't run any code after that.
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] _ in self?.saveActiveTabState() }
                .store(in: &cancellables)
        }

        let settings = BrowserSettingsStore.shared
        settings.$adBlockEnabled.dropFirst().removeDuplicates()
            .sink { [weak self] on in self?.refreshAdBlock(enabled: on, reload: true) }
            .store(in: &cancellables)
        // Links sent from the Chrome extension (also starts the receiver if enabled).
        let bridge = ExtensionBridge.shared
        bridge.incoming
            .receive(on: DispatchQueue.main)
            .sink { [weak self] link in self?.openFromExtension(link) }
            .store(in: &cancellables)
        let waiting = bridge.drainPending()
        if didRestore {
            waiting.forEach { newTab(startURL: $0.url.absoluteString) }
        } else if let first = waiting.first {
            // The first waiting link takes the place of the default start page.
            addressText = first.url.absoluteString
            tabs[0].addressText = addressText
            waiting.dropFirst().forEach { newTab(startURL: $0.url.absoluteString) }
        }

        // Links sent from the iOS share sheet extension (grim://open?url=…).
        // One already waiting at launch replaces the default start page.
        let router = IncomingURLRouter.shared
        if let shared = router.consume() {
            if didRestore {
                newTab(startURL: shared.absoluteString)
            } else {
                addressText = shared.absoluteString
                tabs[0].addressText = addressText
            }
        }
        router.$pendingURL
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] url in
                _ = IncomingURLRouter.shared.consume()
                self?.newTab(startURL: url.absoluteString)
            }
            .store(in: &cancellables)

        settings.$hideInspector.dropFirst().removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.syncInspector() } }
            .store(in: &cancellables)
        Publishers.Merge(settings.$desktopMode.dropFirst().map { _ in () },
                         settings.$javaScriptEnabled.dropFirst().map { _ in () })
            .sink { [weak self] in DispatchQueue.main.async { self?.webView?.reload() } }
            .store(in: &cancellables)
    }

    func open(_ url: URL) { webView?.load(URLRequest(url: url)) }

    // MARK: Extension

    func openFromExtension(_ link: ExtensionLink) {
        ExtensionBridge.shared.consume(link.id)
        newTab(startURL: link.url.absoluteString)
    }

    // MARK: Inspector

    /// Called once when the WKWebView is created. The same web view is reused
    /// across tabs, so a single attach covers every tab.
    @MainActor
    func attachInspector(to webView: WKWebView) {
        inspector = inspector ?? WebInspector()
        syncInspector()
    }

    /// Makes the inspector match the current state: attached (script + bridge
    /// installed) unless "Hide Inspector" is on. Safe to call repeatedly, and
    /// must be called again after anything that clears the user scripts.
    @MainActor
    func syncInspector() {
        guard let inspector, let wv = webView else { return }
        if BrowserSettingsStore.shared.hideInspector {
            inspector.dismissInspector(animated: false)
            inspector.detach()
        } else {
            inspector.attach(to: wv)
        }
    }

    @MainActor
    func toggleInspector() {
        guard let presenter = Self.topViewController() else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        inspector?.toggle(from: presenter)
    }

    @MainActor
    func dismissInspector() { inspector?.dismissInspector(animated: false) }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    func refreshAdBlock(enabled: Bool, reload: Bool) {
        guard let wv = webView else { return }
        Task { @MainActor in
            await AdBlocker.apply(to: wv.configuration.userContentController, enabled: enabled)
            self.syncInspector()   // AdBlocker.apply removes ALL user scripts, inspector's included
            if reload { wv.reload() }
        }
    }

    /// Persists the currently-loaded address/URL back into the active tab's
    /// record, so the tabs grid reflects where each tab actually is.
    func saveActiveTabState() {
        guard let idx = activeTabIndex else { return }
        tabs[idx].addressText = addressText
        tabs[idx].url = currentURL
        // Back/forward list, scroll position and form data, as WebKit records them.
        if let wv = webView, webViewIsIncognito == tabs[idx].isIncognito, wv.url != nil,
           let state = wv.interactionState as? Data {
            if tabs[idx].isIncognito { tabs[idx].interactionData = state }
            else { BrowserTabStore.saveState(state, id: tabs[idx].id) }
        }
        // Prefer the live URL: single-page sites change it without a full page load.
        if let wv = webView, webViewIsIncognito == tabs[idx].isIncognito,
           let live = wv.url, live.scheme?.hasPrefix("http") == true {
            tabs[idx].url = live
        }
        persistSession()
    }

    // MARK: Session restore

    private struct SavedSession: Codable {
        var urls: [String]
        var activeIndex: Int
        var ids: [String]? = nil
    }

    private static let sessionKey = "bs.session"

    /// Writes the normal (non-private) tabs. Private tabs are never stored.
    func persistSession() {
        let normal = tabs.filter { !$0.isIncognito }
        guard !normal.isEmpty else {
            UserDefaults.standard.removeObject(forKey: Self.sessionKey)
            return
        }
        let session = SavedSession(
            urls: normal.map { $0.url?.absoluteString ?? $0.addressText },
            activeIndex: normal.firstIndex { $0.id == activeTabID } ?? 0,
            ids: normal.map { $0.id.uuidString }
        )
        if let data = try? JSONEncoder().encode(session) {
            UserDefaults.standard.set(data, forKey: Self.sessionKey)
        }
    }

    private static func loadSession() -> (tabs: [BrowserTab], active: BrowserTab.ID)? {
        guard let data = UserDefaults.standard.data(forKey: sessionKey),
              let saved = try? JSONDecoder().decode(SavedSession.self, from: data),
              !saved.urls.isEmpty else { return nil }
        let tabs: [BrowserTab] = saved.urls.enumerated().map { index, text in
            var tab = BrowserTab(addressText: text)
            if let url = URL(string: text), url.scheme?.hasPrefix("http") == true { tab.url = url }
            if let ids = saved.ids, ids.count == saved.urls.count, let id = UUID(uuidString: ids[index]) {
                tab.id = id
                tab.snapshot = BrowserTabStore.snapshot(id: id)
                tab.favicon = BrowserTabStore.favicon(id: id)
            }
            return tab
        }
        BrowserTabStore.prune(keeping: Set(tabs.map(\.id)))
        return (tabs, tabs[min(max(saved.activeIndex, 0), tabs.count - 1)].id)
    }

    func newTab(startURL: String = "https://Google.com", incognito: Bool = false) {
        let tab = BrowserTab(addressText: startURL, isIncognito: incognito)
        tabs.append(tab)
        switchTo(tab.id)
    }

    func closeTab(_ id: BrowserTab.ID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasActive: Bool = (activeTabID == id)
        let wasIncognito: Bool = tabs[idx].isIncognito
        let removedID = tabs[idx].id
        tabs.remove(at: idx)
        BrowserTabStore.remove(id: removedID)
        persistSession()

        // Last private tab gone → drop the private session entirely.
        if wasIncognito, !tabs.contains(where: { $0.isIncognito }) {
            incognitoDataStore = .nonPersistent()
        }

        if tabs.isEmpty {
            newTab()
            return
        }
        if wasActive {
            let nextIndex: Int = min(idx, tabs.count - 1)
            switchTo(tabs[nextIndex].id)
        }
    }

    func closeAllIncognitoTabs() {
        for id in tabs.filter({ $0.isIncognito }).map(\.id) { closeTab(id) }
    }

    func switchTo(_ id: BrowserTab.ID) {
        guard id != activeTabID || webView == nil else { return }
        saveActiveTabState()
        captureActiveSnapshot()   // grab the page we're leaving
        autofillAvailable = false
        autofillChoices = []
        activeTabID = id
        persistSession()
        guard let tab = tabs.first(where: { $0.id == id }) else { return }

        addressText = tab.addressText
        currentURL = tab.url

        // A web view's data store is fixed at creation, so crossing between
        // normal and private means rebuilding it. `WebView` is keyed on the
        // mode (see BrowserDownloadView) and loads this tab's URL itself.
        if webViewIsIncognito != tab.isIncognito {
            webView = nil
            return
        }

        if let webView = webView {
            if let state = restoreData(for: tab) {
                webView.interactionState = state
            } else if let url = tab.url {
                webView.load(URLRequest(url: url))
            } else {
                submitAddress()
            }
        }
    }

    private func restoreData(for tab: BrowserTab) -> Data? {
        tab.interactionData ?? (tab.isIncognito ? nil : BrowserTabStore.state(id: tab.id))
    }

    /// Saved state for the active tab, used when the web view is (re)built.
    func restoreDataForActiveTab() -> Data? {
        activeTabIndex.flatMap { restoreData(for: tabs[$0]) }
    }

    // MARK: Snapshot & favicon

    /// Renders the active tab's visible page into a small in-memory thumbnail.
    func captureActiveSnapshot() {
        guard let webView = webView, let id = activeTabID, webView.url != nil else { return }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 320   // points; keeps each thumbnail small
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            guard let self, let image else { return }
            DispatchQueue.main.async {
                guard let idx = self.tabs.firstIndex(where: { $0.id == id }) else { return }
                self.tabs[idx].snapshot = image
                if !self.tabs[idx].isIncognito { BrowserTabStore.saveSnapshot(image, id: id) }
            }
        }
    }

    /// Called when a page finishes loading: refresh the tab's thumbnail and icon.
    func pageDidFinish(_ webView: WKWebView) {
        guard let id = activeTabID else { return }
        // Give late-painting pages a moment before snapshotting.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.activeTabID == id else { return }
            self.captureActiveSnapshot()
        }
        refreshFavicon(for: id, webView: webView)
        Task { @MainActor [weak self] in self?.refreshAutofill(webView) }
    }

    // MARK: Password autofill (PasswordManager.swift)

    /// Shows the Autofill pill when a saved login matches this site and the
    /// page has a password field. Reads no passwords: that needs an unlock.
    @MainActor
    func refreshAutofill(_ webView: WKWebView) {
        guard PasswordAutofill.isFillable(webView.url),
              let host = webView.url?.host else {
            autofillAvailable = false
            return
        }
        let matches = PasswordAutofill.entries(forHost: host)
        guard !matches.isEmpty else {
            autofillAvailable = false
            return
        }
        let wantsUsernameStep = matches.contains { $0.twoStepLogin }
        PasswordAutofill.detectStep(webView, wantsUsernameStep: wantsUsernameStep) { [weak self] step in
            guard let self else { return }
            if let step {
                self.autofillStep = step
                self.autofillAvailable = true
            } else {
                self.autofillAvailable = false
            }
        }
    }

    /// Two-step sites swap in the password screen without a page load, so after the
    /// username is filled the page is checked again a few times for the next screen.
    @MainActor
    private func scheduleAutofillRechecks() {
        autofillRecheckTask?.cancel()
        autofillRecheckTask = Task { @MainActor [weak self] in
            for seconds in [1.5, 3.0, 5.0, 8.0, 12.0] {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled, let self, let webView = self.webView else { return }
                self.refreshAutofill(webView)
            }
        }
    }

    /// Pill tapped: unlock with Face ID / passcode, then fill (or let the person choose).
    @MainActor
    func beginAutofill() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        PasswordAutofill.authenticate { [weak self] success in
            guard success, let self else { return }
            self.finishAutofill()
        }
    }

    @MainActor
    private func finishAutofill() {
        guard PasswordAutofill.isFillable(webView?.url),
              let host = webView?.url?.host else { return }
        var matches = PasswordAutofill.entries(forHost: host)
        // The username screen only applies to logins marked as two-step.
        if autofillStep == .username { matches = matches.filter { $0.twoStepLogin } }
        switch matches.count {
        case 0:  autofillAvailable = false
        case 1:  fillLogin(matches[0])
        default: autofillChoices = matches
        }
    }

    @MainActor
    func fillLogin(_ entry: PasswordEntry) {
        autofillChoices = []
        guard let webView else { return }
        PasswordAutofill.fill(entry, in: webView, step: autofillStep)
        if autofillStep == .username { scheduleAutofillRechecks() }
    }

    private func refreshFavicon(for id: BrowserTab.ID, webView: WKWebView) {
        guard let pageURL = webView.url, let host = pageURL.host else { return }
        let incognito = webViewIsIncognito

        if !incognito, let cached = faviconCache[host] {
            setFavicon(cached, for: id, host: host)
            return
        }

        // Prefer apple-touch-icon / the largest declared icon; fall back to /favicon.ico.
        let js = """
        (function() {
          var best = null, bestScore = -1;
          document.querySelectorAll('link[rel~="icon"], link[rel^="apple-touch-icon"]').forEach(function(l) {
            if (!l.href) return;
            var s = parseInt((l.getAttribute('sizes') || '').split('x')[0]) || 16;
            if ((l.getAttribute('rel') || '').indexOf('apple-touch-icon') === 0) s = Math.max(s, 180);
            if (s > bestScore) { bestScore = s; best = l.href; }
          });
          return best;
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self else { return }
            var iconURL: URL?
            if let str = result as? String { iconURL = URL(string: str) }
            if iconURL == nil, let scheme = pageURL.scheme {
                iconURL = URL(string: "\(scheme)://\(host)/favicon.ico")
            }
            guard let iconURL else { return }

            Task {
                // Private tabs fetch with an ephemeral session: nothing cached or stored.
                let session = incognito ? URLSession(configuration: .ephemeral) : URLSession.shared
                var request = URLRequest(url: iconURL)
                request.timeoutInterval = 10
                guard let (data, response) = try? await session.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let image = UIImage(data: data) else { return }
                let small = Self.downscale(image, to: 32)
                await MainActor.run {
                    if !incognito { self.faviconCache[host] = small }
                    self.setFavicon(small, for: id, host: host)
                }
            }
        }
    }

    private func setFavicon(_ image: UIImage, for id: BrowserTab.ID, host: String) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }),
              tabs[idx].url?.host == host || tabs[idx].url == nil else { return }
        tabs[idx].favicon = image
        if !tabs[idx].isIncognito { BrowserTabStore.saveFavicon(image, id: id) }
    }

    private static func downscale(_ image: UIImage, to side: CGFloat) -> UIImage {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    func submitAddress() {
        guard let webView = webView else { return }
        let text = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let url = resolveInput(text) else { return }
        webView.load(URLRequest(url: url))
    }

    /// Turns whatever was typed into a URL: real addresses load directly,
    /// anything else becomes a Google search.
    private func resolveInput(_ text: String) -> URL? {
        // Already has a scheme (https://, http://, file://, ...)
        if text.contains("://") { return URL(string: text) }

        let hasSpaces: Bool = text.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
        let lower: String = text.lowercased()
        let looksLikeHost: Bool =
            !hasSpaces && (
                (text.contains(".") && !text.hasPrefix(".") && !text.hasSuffix("."))
                || lower == "localhost" || lower.hasPrefix("localhost:") || lower.hasPrefix("localhost/")
            )

        if looksLikeHost, let url = URL(string: "https://" + text) { return url }

        var components = URLComponents(string: "https://www.google.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: text)]
        return components?.url
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }

    /// Called by the navigation delegate when a response looks like a
    /// downloadable file rather than a page to render.
    func interceptDownload(url: URL, suggestedFilename: String?) {
        guard let webView = webView else {
            engine.enqueue(url: url, suggestedFilename: suggestedFilename)
            return
        }

        // The engine re-requests the file with URLSession, so give it what the page's
        // own request had: User-Agent, Referer and the matching cookies. Many hosts
        // answer 403 / an HTML page without them. Sent as headers (not copied into the
        // app-wide jar), so private tabs stay private.
        let referer = webView.url?.absoluteString
        webView.evaluateJavaScript("navigator.userAgent") { [weak self] ua, _ in
            var headers: [String: String] = [:]
            if let ua = ua as? String { headers["User-Agent"] = ua }
            if let referer { headers["Referer"] = referer }
            // Hotlink / bot filters often look at these too.
            headers["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
            headers["Accept-Language"] = Locale.preferredLanguages.prefix(3).joined(separator: ",")

            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                let host = url.host?.lowercased() ?? ""
                let matching = cookies.filter { c in
                    let d = c.domain.lowercased().drop(while: { $0 == "." })
                    guard host == d || host.hasSuffix("." + d) else { return false }
                    if c.isSecure && url.scheme != "https" { return false }
                    return c.path == "/" || url.path.hasPrefix(c.path)
                }
                if let cookie = HTTPCookie.requestHeaderFields(with: matching)["Cookie"] {
                    headers["Cookie"] = cookie
                }
                DispatchQueue.main.async {
                    self?.engine.enqueue(url: url, suggestedFilename: suggestedFilename, headers: headers)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }
        }
    }
}

// MARK: - WKWebView Wrapper

struct WebView: UIViewRepresentable {
    @ObservedObject var viewModel: BrowserViewModel
    @Environment(\.colorScheme) private var colorScheme   // re-runs updateUIView when the theme changes

    /// The device's real light/dark setting (a window or SwiftUI override doesn't affect UIScreen's traits).
    private static var systemStyle: UIUserInterfaceStyle {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first?
            .screen.traitCollection.userInterfaceStyle ?? .unspecified
    }

    /// Pins the web view to the system theme; this is what flips `prefers-color-scheme`
    /// for Google, YouTube and every other site that supports dark mode.
    @MainActor static func syncSystemTheme(_ webView: WKWebView) {
        let style = systemStyle
        webView.overrideUserInterfaceStyle = style
        webView.underPageBackgroundColor = style == .dark ? .black : .white
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Play video inline instead of auto-entering full screen on iPhone.
        config.allowsInlineMediaPlayback = true
        let incognito = viewModel.activeTabIsIncognito
        if incognito { config.websiteDataStore = viewModel.incognitoDataStore }
        viewModel.webViewIsIncognito = incognito
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        Self.syncSystemTheme(webView)
        context.coordinator.themeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak webView] _ in
            guard let webView else { return }
            MainActor.assumeIsolated { WebView.syncSystemTheme(webView) }
        }

        // Records real finger touches so script-driven navigations that
        // happen with no recent touch can be told apart from user clicks.
        let tracker = TouchTracker()
        tracker.onTouch = { [weak coordinator = context.coordinator] in coordinator?.lastTouch = Date() }
        tracker.cancelsTouchesInView = false
        webView.addGestureRecognizer(tracker)
        webView.allowsBackForwardNavigationGestures = true
        webView.addObserver(context.coordinator, forKeyPath: #keyPath(WKWebView.estimatedProgress), options: .new, context: nil)

        viewModel.webView = webView

        // The engine's own re-fetch was refused: remember the host (next tap uses WebKit's original
        // response, no second request) and try once now with the web view's cookies and TLS stack.
        viewModel.engine.webFallback = { [weak webView, weak coordinator = context.coordinator] url, referer in
            guard let webView, let coordinator else { return }
            if let host = url.host?.lowercased() { WebKitOnlyHosts.insert(host) }
            var request = URLRequest(url: url)
            if let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
            webView.startDownload(using: request) { $0.delegate = coordinator.downloadDelegate }
        }

        // Scroll down hides the bottom toolbar, scroll up (or reaching the top) shows it.
        context.coordinator.scrollSub = webView.scrollView.publisher(for: \.contentOffset)
            .sink { [weak coordinator = context.coordinator, weak sv = webView.scrollView] _ in
                guard let sv else { return }
                coordinator?.handleScroll(sv)
            }

        let initialText: String = viewModel.currentURL?.absoluteString ?? viewModel.addressText
        let normalized: String = initialText.contains("://") ? initialText : "https://\(initialText)"
        Task { @MainActor in
            await AdBlocker.apply(to: webView.configuration.userContentController,
                                  enabled: BrowserSettingsStore.shared.adBlockEnabled)
            viewModel.attachInspector(to: webView)   // after AdBlocker.apply, which clears user scripts
            if let state = viewModel.restoreDataForActiveTab() {
                webView.interactionState = state
            } else if let url = URL(string: normalized) {
                webView.load(URLRequest(url: url))
            }
        }

        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        _ = colorScheme
        Self.syncSystemTheme(uiView)
    }

    /// The web view is now rebuilt when switching between normal and private
    /// tabs, so its KVO observer must be removed before it deallocates.
    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.removeObserver(coordinator, forKeyPath: #keyPath(WKWebView.estimatedProgress))
        coordinator.scrollSub = nil
        if let o = coordinator.themeObserver { NotificationCenter.default.removeObserver(o) }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    /// Never recognizes anything; just timestamps touches.
    final class TouchTracker: UIGestureRecognizer {
        var onTouch: (() -> Void)?
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            onTouch?()
            state = .failed
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let viewModel: BrowserViewModel
        var pageCommitted = false
        var lastTouch = Date.distantPast
        /// Method of the latest main-frame request; POST-driven downloads can't be re-fetched.
        var lastMethod = "GET"
        var scrollSub: AnyCancellable?
        var themeObserver: NSObjectProtocol?
        private var lastScrollY: CGFloat = 0

        func handleScroll(_ sv: UIScrollView) {
            let y = sv.contentOffset.y
            defer { lastScrollY = y }
            let maxY = sv.contentSize.height - sv.bounds.height
            let set: (Bool) -> Void = { [weak self] hide in
                DispatchQueue.main.async {
                    guard let vm = self?.viewModel, vm.chromeHidden != hide else { return }
                    vm.chromeHidden = hide
                }
            }
            if y <= 8 { set(false); return }                    // at the top
            guard sv.isTracking || sv.isDecelerating, y < maxY else { return }   // ignore rubber-band / programmatic
            let dy = y - lastScrollY
            if abs(dy) < 6 { return }
            set(dy > 0)
        }

        /// WKDownload.delegate is weak, so the coordinator must own this.
        lazy var downloadDelegate = BrowserDownloadDelegate(engine: viewModel.engine)

        init(viewModel: BrowserViewModel) {
            self.viewModel = viewModel
        }

        /// One routing decision for every download entry point (link click, pop-up window,
        /// navigation response). True = skip the multipart engine and let WebKit save the
        /// original response. Using it everywhere stops a single click from being started twice.
        func prefersWebKit(_ url: URL, in webView: WKWebView) -> Bool {
            lastMethod != "GET"
                || BrowserSettingsStore.shared.webKitFirstDownloads
                || WebKitOnlyHosts.contains(url.host)
                || WebKitOnlyHosts.contains(webView.url?.host)
                || DownloadRouting.looksSingleUse(url)
        }

        override func observeValue(
            forKeyPath keyPath: String?,
            of object: Any?,
            change: [NSKeyValueChangeKey: Any]?,
            context: UnsafeMutableRawPointer?
        ) {
            guard keyPath == #keyPath(WKWebView.estimatedProgress), let webView = object as? WKWebView else { return }
            let progress: Double = webView.estimatedProgress
            DispatchQueue.main.async {
                self.viewModel.loadingProgress = progress
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            viewModel.isLoading = true
            viewModel.chromeHidden = false
            viewModel.autofillAvailable = false
            pageCommitted = false
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            pageCommitted = true
        }

        // MARK: Pop-up blocking

        /// window.open / target=_blank. Pop-ups are never opened as new
        /// windows; a genuine link tap to a non-ad site loads in this tab.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            let s = BrowserSettingsStore.shared
            guard let url = navigationAction.request.url else { return nil }
            // <a download target=_blank> and blob:/data: windows are file saves, not ads.
            if navigationAction.shouldPerformDownload || url.scheme == "blob" || url.scheme == "data" {
                if (url.scheme == "http" || url.scheme == "https") && !prefersWebKit(url, in: webView) {
                    viewModel.interceptDownload(url: url, suggestedFilename: nil)
                } else if navigationAction.shouldPerformDownload {
                    webView.startDownload(using: navigationAction.request) { [weak self] d in
                        d.delegate = self?.downloadDelegate
                    }
                } else {
                    webView.load(navigationAction.request)
                }
                return nil
            }
            if s.adBlockEnabled && s.blockRedirects {
                if navigationAction.navigationType == .linkActivated, !AdBlocker.isAdHost(url.host) {
                    webView.load(navigationAction.request)
                }
                return nil
            }
            webView.load(navigationAction.request)
            return nil
        }

        // MARK: Link long-press menu (Copy Link / New Tab / Private Tab)

        /// Touch-and-hold on a link: Safari-style menu. Anything that isn't a
        /// web link (images, plain text, ...) keeps WebKit's default menu.
        func webView(
            _ webView: WKWebView,
            contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
            completionHandler: @escaping (UIContextMenuConfiguration?) -> Void
        ) {
            guard let url = elementInfo.linkURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                completionHandler(nil)
                return
            }
            let vm = viewModel
            let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
                // From a private tab, "New Tab" stays private (like Safari).
                let inPrivate = vm.activeTabIsIncognito
                let newTab = UIAction(
                    title: "Open in New Tab",
                    image: UIImage(systemName: "plus.square.on.square")
                ) { _ in
                    vm.newTab(startURL: url.absoluteString, incognito: inPrivate)
                }
                let privateTab = UIAction(
                    title: "Open in Private Tab",
                    image: UIImage(systemName: "eyeglasses")
                ) { _ in
                    vm.newTab(startURL: url.absoluteString, incognito: true)
                }
                let copy = UIAction(
                    title: "Copy Link",
                    image: UIImage(systemName: "doc.on.doc")
                ) { _ in
                    UIPasteboard.general.string = url.absoluteString
                }
                return UIMenu(children: [newTab, privateTab, copy])
            }
            completionHandler(config)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            viewModel.isLoading = false
            viewModel.currentURL = webView.url
            if let urlString = webView.url?.absoluteString {
                viewModel.addressText = urlString
            }
            viewModel.canGoBack = webView.canGoBack
            viewModel.canGoForward = webView.canGoForward
            viewModel.saveActiveTabState()
            // Private tabs leave no history.
            if !viewModel.activeTabIsIncognito {
                BrowserSettingsStore.shared.recordVisit(url: webView.url, title: webView.title)
            }
            viewModel.pageDidFinish(webView)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            let s = BrowserSettingsStore.shared
            preferences.preferredContentMode = s.desktopMode ? .desktop : .mobile
            preferences.allowsContentJavaScript = s.javaScriptEnabled
            if navigationAction.targetFrame?.isMainFrame ?? true {
                lastMethod = navigationAction.request.httpMethod ?? "GET"
            }

            // <a download> clicks, including blob:/data: URLs the page built
            // itself. Those only exist inside the web view, so URLSession
            // can't fetch them: let WKDownload write them to disk instead.
            if navigationAction.shouldPerformDownload, let target = navigationAction.request.url {
                if (target.scheme == "http" || target.scheme == "https") && !prefersWebKit(target, in: webView) {
                    decisionHandler(.cancel, preferences)
                    viewModel.interceptDownload(url: target, suggestedFilename: nil)
                } else {
                    decisionHandler(.download, preferences)
                }
                return
            }

            // Redirect blocking (main frame only)
            if s.adBlockEnabled, s.blockRedirects,
               navigationAction.targetFrame?.isMainFrame ?? false,
               let target = navigationAction.request.url,
               target.scheme?.hasPrefix("http") == true {

                // 1. Anything headed to a known ad host
                if AdBlocker.isAdHost(target.host) {
                    decisionHandler(.cancel, preferences)
                    return
                }
                // 2. Script-driven jump to a different site with no recent
                //    touch, after the page already loaded (auto-redirect ad)
                if navigationAction.navigationType == .other,
                   pageCommitted,
                   Date().timeIntervalSince(lastTouch) > 2,
                   let current = webView.url?.host,
                   AdBlocker.siteKey(current) != AdBlocker.siteKey(target.host) {
                    decisionHandler(.cancel, preferences)
                    return
                }
            }
            decisionHandler(.allow, preferences)
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = downloadDelegate
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = downloadDelegate
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            viewModel.isLoading = false
        }

        /// The interception point: decide whether this response is a
        /// page to render or a file to hand off to the download engine.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            if let scheme = navigationResponse.response.url?.scheme,
               scheme == "blob" || scheme == "data",
               !navigationResponse.canShowMIMEType {
                decisionHandler(.download)
                return
            }

            guard let httpResponse = navigationResponse.response as? HTTPURLResponse,
                  let url = navigationResponse.response.url else {
                decisionHandler(.allow)
                return
            }

            let contentDisposition: String = (httpResponse.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased()
            let isAttachment: Bool = contentDisposition.contains("attachment")
            let cannotRenderInline: Bool = !navigationResponse.canShowMIMEType

            if isAttachment || cannotRenderInline {
                // Form POSTs, one-time links and hosts that rejected the engine can't be re-fetched
                // by URLSession: keep WebKit's own response.
                // Also match the page the person is on: the file often comes from a different CDN host.
                if prefersWebKit(url, in: webView) {
                    decisionHandler(.download)
                    return
                }
                decisionHandler(.cancel)
                let suggestedFilename: String? = httpResponse.suggestedFilename
                viewModel.interceptDownload(url: url, suggestedFilename: suggestedFilename)
            } else {
                decisionHandler(.allow)
            }
        }
    }
}

// MARK: - Browser + Queue Container

/// Matches the visual language from the Download Manager: same signature
/// gradient (cyan → violet), same gradient icon tiles, same glass cards.
private enum BrowserDesign {
    static let cyan = Color(red: 0.36, green: 0.82, blue: 0.98)
    static let violet = Color(red: 0.62, green: 0.5, blue: 0.98)

    static var signatureGradient: LinearGradient {
        LinearGradient(colors: [cyan, violet], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static let cardFill = Color.white.opacity(0.045)
    static let cardStroke = Color.white.opacity(0.09)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.5)
    static let textTertiary = Color.white.opacity(0.32)
}

/// Draggable floating DevTools button. Tap to open the inspector; drag anywhere
/// and it snaps to the nearest side edge.
private struct FloatingInspectorButton: View {
    let action: () -> Void

    private let size: CGFloat = 46
    private let margin: CGFloat = 10

    @State private var anchor: CGPoint? = nil      // resting centre
    @State private var drag: CGSize = .zero
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geo in
            let rest = anchor ?? CGPoint(x: geo.size.width - size / 2 - margin,
                                         y: geo.size.height * 0.62)
            Image(systemName: "ladybug.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: size, height: size)
                .background(BrowserDesign.signatureGradient)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                .scaleEffect(isDragging ? 1.1 : 1)
                .opacity(isDragging ? 1 : 0.88)
                .position(x: rest.x + drag.width, y: rest.y + drag.height)
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { v in
                            isDragging = true
                            drag = v.translation
                        }
                        .onEnded { v in
                            let y = min(max(rest.y + v.translation.height, size / 2 + margin),
                                        geo.size.height - size / 2 - margin)
                            let x = rest.x + v.translation.width
                            let snapX = x < geo.size.width / 2
                                ? size / 2 + margin
                                : geo.size.width - size / 2 - margin
                            anchor = CGPoint(x: snapX, y: y)
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                                drag = .zero
                                isDragging = false
                            }
                        }
                )
                .onTapGesture(perform: action)
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isDragging)
                .accessibilityLabel("Web Inspector")
        }
    }
}

struct BrowserDownloadView: View {
    @StateObject private var engine: MultipartDownloadEngine
    @StateObject private var browserVM: BrowserViewModel
    @State private var showTabs: Bool = false
    @State private var showBookmarks: Bool = false
    @State private var showDownloads: Bool = false
    /// Short-lived result pill for "Send Current Tab" (nil = hidden).
    @State private var sendToast: (text: String, icon: String, ok: Bool)?
    @State private var isSendingTab: Bool = false
    @FocusState private var addressFocused: Bool
    @StateObject private var suggestions = BrowserSuggestionEngine()
    /// Address text when editing began; used to restore it on cancel and to
    /// tell "tapped the bar" (show top sites) from "typed something".
    @State private var textBeforeEdit: String = ""
    @State private var committed: Bool = false
    @State private var showSettings: Bool = false
    @ObservedObject private var settings = BrowserSettingsStore.shared

    @Environment(\.dismiss) private var dismiss

    /// Called when the person taps the exit control. Defaults to dismissing
    /// this view via the environment, but callers presenting it some other
    /// way (not a sheet/fullScreenCover) can override it.
    var onExit: (() -> Void)?

    /// Pass in the same engine instance the rest of the app uses (e.g. the
    /// one owned by DownloadManagerView) so downloads started here show up
    /// in the main queue too. Omit it to run the browser standalone.
    init(
        engine: MultipartDownloadEngine = MultipartDownloadEngine(partCount: 4),
        startURL: String = "https://Google.com",
        onExit: (() -> Void)? = nil
    ) {
        _engine = StateObject(wrappedValue: engine)
        _browserVM = StateObject(wrappedValue: BrowserViewModel(engine: engine, startURL: startURL))
        self.onExit = onExit
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                addressBar

                if browserVM.isLoading {
                    ProgressView(value: browserVM.loadingProgress)
                        .tint(BrowserDesign.cyan)
                        .frame(height: 2)
                }

                WebView(viewModel: browserVM)
                    .id(browserVM.activeTabIsIncognito)   // new web view per mode (data store is fixed at creation)
                    .overlay {
                        if !settings.hideInspector {
                            FloatingInspectorButton { browserVM.toggleInspector() }
                        }
                    }
                    .overlay(alignment: .top) {
                        if browserVM.autofillAvailable {
                            autofillPill
                                .padding(.top, 10)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: browserVM.autofillAvailable)
                    .overlay(alignment: .bottom) { bottomToolbar }
                    .overlay {
                        if addressFocused {
                            BrowserSuggestionsPanel(
                                engine: suggestions,
                                query: browserVM.addressText == textBeforeEdit ? "" : browserVM.addressText,
                                onSelect: selectSuggestion,
                                onFill: fillSuggestion,
                                onDismiss: { addressFocused = false }
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: addressFocused)
                    .overlay(alignment: .top) {
                        if let toast = sendToast {
                            HStack(spacing: 7) {
                                Image(systemName: toast.icon)
                                    .font(.system(size: 12, weight: .bold))
                                Text(toast.text)
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .lineLimit(1)
                            }
                            .foregroundColor(toast.ok ? .green : .orange)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
                            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                            .padding(.top, 10)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: sendToast?.text)
            }
            // The page recedes as the tab grid comes in, and returns when it closes.
            .scaleEffect(showTabs ? 0.9 : 1)
            .opacity(showTabs ? 0 : 1)
            .blur(radius: showTabs ? 6 : 0)
        }
        .onDisappear {
            browserVM.dismissInspector()
            browserVM.saveActiveTabState()
        }
        .onChange(of: addressFocused) { _, focused in
            if focused {
                beginEditing()
            } else {
                if !committed { browserVM.addressText = textBeforeEdit }
                suggestions.cancel()
            }
        }
        .onChange(of: browserVM.addressText) { _, text in
            guard addressFocused else { return }
            suggestions.update(query: text == textBeforeEdit ? "" : text)
        }
        // Tab switcher: an in-place overlay (not a sheet) so it can animate like Safari's.
        .overlay {
            if showTabs {
                BrowserTabsView(viewModel: browserVM, isPresented: $showTabs)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 1.06).combined(with: .opacity),
                        removal: .scale(scale: 1.06).combined(with: .opacity)
                    ))
                    .zIndex(10)
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: showTabs)
        .onReceive(NotificationCenter.default.publisher(for: .openBrowserSettings)) { _ in
            showSettings = true
        }
        .sheet(isPresented: $showSettings) {
            BrowserSettingsView(viewModel: browserVM, isPresented: $showSettings)
        }
        .sheet(isPresented: $showDownloads) {
            BrowserCurrentDownloadsSheet(engine: engine)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showBookmarks) {
            NavigationStack {
                BrowserBookmarksPage(folderID: nil) { url in
                    browserVM.open(url)
                    showBookmarks = false
                }
            }
            .preferredColorScheme(.dark)
        }
        .confirmationDialog(
            "Choose a login",
            isPresented: Binding(
                get: { !browserVM.autofillChoices.isEmpty },
                set: { if !$0 { browserVM.autofillChoices = [] } }
            ),
            titleVisibility: .visible
        ) {
            ForEach(browserVM.autofillChoices) { entry in
                Button(entry.username.isEmpty ? entry.title : entry.username) {
                    browserVM.fillLogin(entry)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Floating "Autofill Password" button, shown when a saved login matches this site.
    private var autofillPill: some View {
        Button { browserVM.beginAutofill() } label: {
            HStack(spacing: 7) {
                Image(systemName: browserVM.autofillStep == .username ? "person.fill" : "key.fill")
                    .font(.system(size: 12, weight: .bold))
                Text(browserVM.autofillStep == .username ? "Autofill Username" : "Autofill Password")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(BrowserDesign.signatureGradient)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
    }

    private func exit() {
        if let onExit = onExit {
            onExit()
        } else {
            dismiss()
        }
    }

    // MARK: More menu (Send Current Tab · Downloads · Close Browser)

    /// The active tab's page as a link the computer can open (http/https only).
    private var sendableTabURL: URL? {
        let url = browserVM.webView?.url ?? browserVM.currentURL
        return url.flatMap { ExtensionBridge.safeURL($0.absoluteString) }
    }

    /// Pushes the active tab to the paired computer (Wi-Fi first, cloud relay as fallback).
    private func sendCurrentTab() {
        guard !isSendingTab, let url = sendableTabURL else { return }
        isSendingTab = true
        let title = browserVM.webView?.title.flatMap { $0.isEmpty ? nil : $0 }
        Task { @MainActor in
            let result = await ExtensionBridge.shared.sendToPC(url, title: title)
            isSendingTab = false
            switch result {
            case .lan:
                showSendToast("Sent to computer", icon: "checkmark.circle.fill", ok: true)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .cloud:
                showSendToast("Sent via cloud relay", icon: "icloud.and.arrow.up.fill", ok: true)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .failed(let reason):
                showSendToast(reason, icon: "exclamationmark.triangle.fill", ok: false)
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }

    @MainActor
    private func showSendToast(_ text: String, icon: String, ok: Bool) {
        withAnimation { sendToast = (text, icon, ok) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation { sendToast = nil }
        }
    }

    private var activeDownloadCount: Int {
        engine.downloads.filter { d in
            switch d.state {
            case .probing, .downloading, .unsupportedFallback, .paused: return true
            case .completed, .failed: return false
            }
        }.count
    }

    private var moreMenu: some View {
        Menu {
            Button { sendCurrentTab() } label: {
                Label("Send Current Tab", systemImage: "desktopcomputer.and.arrow.down")
            }
            .disabled(sendableTabURL == nil || isSendingTab)
            Button { showDownloads = true } label: {
                Label(activeDownloadCount > 0 ? "Downloads (\(activeDownloadCount))" : "Downloads",
                      systemImage: "arrow.down.circle")
            }
            Divider()
            Button(role: .destructive) { exit() } label: {
                Label("Close Browser", systemImage: "xmark.circle")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(BrowserDesign.textSecondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    if activeDownloadCount > 0 {
                        Circle().fill(BrowserDesign.cyan).frame(width: 7, height: 7)
                    }
                }
        }
    }

    // MARK: Suggestions

    private func beginEditing() {
        textBeforeEdit = browserVM.addressText
        committed = false
        suggestions.update(query: "")
        // Select the whole address so typing replaces it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
        }
    }

    private func commitTyped() {
        committed = true
        browserVM.submitAddress()
        addressFocused = false
    }

    private func selectSuggestion(_ s: BrowserSuggestion) {
        UISelectionFeedbackGenerator().selectionChanged()
        committed = true
        if let url = s.url {
            browserVM.addressText = url.absoluteString
            browserVM.open(url)
        } else {
            browserVM.addressText = s.fillText
            browserVM.submitAddress()
        }
        addressFocused = false
    }

    private func fillSuggestion(_ s: BrowserSuggestion) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        browserVM.addressText = s.fillText
    }

    // MARK: Address Bar

    private var addressBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: addressFocused ? "magnifyingglass" : "lock.fill")
                    .font(.system(size: 10))
                    .foregroundColor(addressFocused ? BrowserDesign.cyan : BrowserDesign.textTertiary)
                    .contentTransition(.symbolEffect(.replace))

                TextField("Search or enter address", text: $browserVM.addressText)
                    .focused($addressFocused)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(BrowserDesign.textPrimary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.webSearch)
                    .submitLabel(.go)
                    .onSubmit { commitTyped() }

                if addressFocused && !browserVM.addressText.isEmpty {
                    Button { browserVM.addressText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(BrowserDesign.textTertiary)
                    }
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(BrowserDesign.cardFill)
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(
                    addressFocused ? AnyShapeStyle(BrowserDesign.signatureGradient) : AnyShapeStyle(BrowserDesign.cardStroke),
                    lineWidth: addressFocused ? 1.4 : 1)
            )

            if addressFocused {
                Button("Cancel") { addressFocused = false }
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundColor(BrowserDesign.cyan)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                HStack(spacing: 12) {
                    Button { browserVM.reload() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(BrowserDesign.textSecondary)
                    }
                    moreMenu
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        // Solid black (was .ultraThinMaterial, which read as gray). Extends under the status bar.
        .background(Color.black)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: addressFocused)
    }

    // MARK: Bottom Toolbar

    /// Back · Forward · Share · Bookmarks · Tabs · Settings. Floats over the page on a
    /// see-through glass capsule and slides away while scrolling down.
    private var bottomToolbar: some View {
        let url = browserVM.currentURL
        let saved = settings.isBookmarked(url)
        return HStack(spacing: 0) {
            toolbarButton("chevron.left", enabled: browserVM.canGoBack) { browserVM.goBack() }
            toolbarButton("chevron.right", enabled: browserVM.canGoForward) { browserVM.goForward() }

            if let url {
                ShareLink(item: url) { toolbarIcon("square.and.arrow.up") }
                    .frame(maxWidth: .infinity)
            } else {
                toolbarButton("square.and.arrow.up", enabled: false) {}
            }

            toolbarButton(saved ? "bookmark.fill" : "bookmark", tint: saved ? BrowserDesign.cyan : nil) {
                showBookmarks = true
            }
            .contextMenu {
                if let url {
                    Button {
                        BrowserSettingsStore.shared.toggleBookmark(url: url, title: browserVM.webView?.title)
                    } label: {
                        Label(saved ? "Remove Bookmark" : "Add Bookmark", systemImage: saved ? "bookmark.slash" : "bookmark")
                    }
                }
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                browserVM.captureActiveSnapshot()   // fresh thumbnail for the active card
                showTabs = true
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(Color.white, lineWidth: 1.8)
                        .frame(width: 22, height: 18)
                    Text("\(browserVM.tabs.count)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                }
                .frame(height: 44)
            }
            .frame(maxWidth: .infinity)

            toolbarButton("slider.horizontal.3") { showSettings = true }
        }
        .padding(.horizontal, 10)
        .background(.ultraThinMaterial.opacity(0.55), in: Capsule())
        .overlay(Capsule().stroke(BrowserDesign.cardStroke, lineWidth: 1))
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
        .offset(y: browserVM.chromeHidden ? 90 : 0)
        .opacity(browserVM.chromeHidden ? 0 : 1)
        .allowsHitTesting(!browserVM.chromeHidden)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: browserVM.chromeHidden)
    }

    private func toolbarIcon(_ symbol: String, enabled: Bool = true, tint: Color? = nil) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundColor(enabled ? (tint ?? .white) : Color.white.opacity(0.3))
            .frame(height: 44)
            .shadow(color: .black.opacity(0.5), radius: 2)
    }

    private func toolbarButton(_ symbol: String, enabled: Bool = true, tint: Color? = nil,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) { toolbarIcon(symbol, enabled: enabled, tint: tint) }
            .disabled(!enabled)
            .frame(maxWidth: .infinity)
    }
}

// MARK: - Multipart Download Row

/// Visualizes each of the N parallel range downloads as its own segment
/// in a single combined bar — you can see the 4 connections racing
/// independently rather than one flat aggregate percentage.
private struct MultipartDownloadRow: View {
    @ObservedObject var download: MultipartDownload
    let onTogglePause: () -> Void
    let onRemove: () -> Void

    @State private var copied = false

    private var isActive: Bool { download.state == .downloading || download.state == .unsupportedFallback }
    private var canPause: Bool { (isActive || download.state == .paused) && !download.isLocal }
    private var isRemote: Bool { ["http", "https"].contains(download.sourceURL.scheme?.lowercased() ?? "") }
    private var received: Int64 { download.parts.reduce(0) { $0 + $1.bytesReceived } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(download.suggestedFilename)
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .foregroundColor(BrowserDesign.textPrimary)
                    .lineLimit(1)

                Spacer()

                statusLabel

                if canPause {
                    Button(action: onTogglePause) {
                        Image(systemName: download.state == .paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(BrowserDesign.textSecondary)
                            .frame(width: 22, height: 22)
                    }
                }

                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(BrowserDesign.textTertiary)
                        .frame(width: 22, height: 22)
                }
            }

            segmentedProgressBar

            HStack(spacing: 12) {
                stat("speedometer", isActive ? Format.speed(download.currentSpeed) : "—")
                stat("clock", isActive ? etaText(download.etaSeconds) : "—")
                stat("arrow.down.circle", sizeText)
                Spacer(minLength: 0)
                Text(percentString)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(BrowserDesign.textPrimary)
            }

            if case .failed(let message) = download.state {
                Text(message)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.red)
                    .lineLimit(2)
            }

            HStack(spacing: 6) {
                Image(systemName: isRemote ? "link" : "doc.badge.gearshape")
                    .font(.system(size: 9))
                    .foregroundColor(BrowserDesign.textTertiary)
                Text(isRemote ? download.sourceURL.absoluteString : "Created by the page (\(download.sourceURL.scheme ?? "local"))")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(BrowserDesign.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Text(download.isMultipart ? "\(download.parts.count)×" : "1×")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(BrowserDesign.textTertiary)
                if isRemote {
                    Button(action: copyLink) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(copied ? .green : BrowserDesign.textSecondary)
                            .frame(width: 24, height: 22)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
            }
        }
        .padding(12)
        .background(BrowserDesign.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(BrowserDesign.cardStroke, lineWidth: 1)
        )
        .contextMenu {
            if isRemote {
                Button { copyLink() } label: { Label("Copy Link", systemImage: "link") }
            }
            Button { UIPasteboard.general.string = download.suggestedFilename } label: {
                Label("Copy File Name", systemImage: "textformat")
            }
        }
    }

    private func copyLink() {
        UIPasteboard.general.string = download.sourceURL.absoluteString
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation { copied = false } }
    }

    private func stat(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9, weight: .bold))
            Text(text).font(.system(size: 10, weight: .semibold, design: .monospaced))
        }
        .foregroundColor(BrowserDesign.textSecondary)
        .lineLimit(1)
    }

    private var sizeText: String {
        download.totalBytes > 0
            ? "\(Format.size(Double(received))) / \(Format.size(Double(download.totalBytes)))"
            : Format.size(Double(received))
    }

    /// m:ss, or h:mm:ss past an hour.
    private func etaText(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
        let t = Int(seconds)
        return t >= 3600
            ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }

    private var statusLabel: some View {
        Group {
            switch download.state {
            case .probing:
                Text("PROBING").foregroundColor(BrowserDesign.textTertiary)
            case .downloading:
                Text("DOWNLOADING").foregroundColor(BrowserDesign.cyan)
            case .unsupportedFallback:
                Text("SINGLE STREAM").foregroundColor(.orange)
            case .paused:
                Text("PAUSED").foregroundColor(.yellow)
            case .completed:
                Text("DONE").foregroundColor(.green)
            case .failed:
                Text("FAILED").foregroundColor(.red)
            }
        }
        .font(.system(size: 8, weight: .bold, design: .monospaced))
    }

    private var percentString: String {
        let value: Int = Int(min(max(download.progress, 0), 1) * 100)
        return "\(value)%"
    }

    /// One colored segment per part, each sized proportionally to its
    /// byte range, filled according to that part's own progress.
    private var segmentedProgressBar: some View {
        GeometryReader { geo in
            let totalWidth: CGFloat = geo.size.width
            let gap: CGFloat = 2

            HStack(spacing: gap) {
                ForEach(download.parts) { part in
                    let widthShare: CGFloat = download.totalBytes > 0
                        ? totalWidth * CGFloat(part.rangeSize) / CGFloat(download.totalBytes)
                        : totalWidth / CGFloat(max(download.parts.count, 1))

                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.08))
                        Capsule()
                            .fill(BrowserDesign.signatureGradient)
                            .frame(width: max(0, widthShare * CGFloat(part.fraction)))
                    }
                    .frame(width: max(0, widthShare - gap))
                }
            }
        }
        .frame(height: 6)
    }
}


// MARK: - Current Downloads Sheet

/// Live list of this session's downloads (opened from the 3-dots menu).
private struct BrowserCurrentDownloadsSheet: View {
    @ObservedObject var engine: MultipartDownloadEngine
    @Environment(\.dismiss) private var dismiss

    private var hasFinished: Bool {
        engine.downloads.contains { d in
            switch d.state {
            case .completed, .failed: return true
            default: return false
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("DOWNLOADS")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(BrowserDesign.signatureGradient)
                    .tracking(1.2)
                Text("\(engine.downloads.count)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(BrowserDesign.textTertiary)
                Spacer()
                if hasFinished {
                    Button("Clear Finished") {
                        for d in engine.downloads {
                            switch d.state {
                            case .completed, .failed: engine.remove(d)
                            default: break
                            }
                        }
                    }
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(BrowserDesign.textSecondary)
                }
                Button("Done") { dismiss() }
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundColor(BrowserDesign.cyan)
                    .padding(.leading, 8)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            if engine.downloads.isEmpty {
                Spacer()
                Text("No downloads yet")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(BrowserDesign.textTertiary)
                Spacer()
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 8) {
                        ForEach(engine.downloads) { download in
                            MultipartDownloadRow(download: download,
                                                 onTogglePause: { engine.togglePause(download) },
                                                 onRemove: { engine.remove(download) })
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}
