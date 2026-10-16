//
//  BrowserViewModel.swift
//  Wz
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

// MARK: - Browser View Model

final class BrowserViewModel: ObservableObject {
    @Published var addressText: String
    @Published var currentURL: URL?
    @Published var isLoading: Bool = false
    @Published var loadingProgress: Double = 0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false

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

        let firstTab = BrowserTab(addressText: startURL)
        self.tabs = [firstTab]
        self.activeTabID = firstTab.id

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
        if let first = waiting.first {
            // The first waiting link takes the place of the default start page.
            addressText = first.url.absoluteString
            tabs[0].addressText = addressText
            waiting.dropFirst().forEach { newTab(startURL: $0.url.absoluteString) }
        }

        // Links sent from the iOS share sheet extension (grim://open?url=…).
        // One already waiting at launch replaces the default start page.
        let router = IncomingURLRouter.shared
        if let shared = router.consume() {
            addressText = shared.absoluteString
            tabs[0].addressText = addressText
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
        tabs.remove(at: idx)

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
            if let url = tab.url {
                webView.load(URLRequest(url: url))
            } else {
                submitAddress()
            }
        }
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

        // Private tabs: never copy their cookies into the app-wide shared jar.
        if webViewIsIncognito {
            engine.enqueue(url: url, suggestedFilename: suggestedFilename)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return
        }

        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            for cookie in cookies {
                HTTPCookieStorage.shared.setCookie(cookie)
            }
            DispatchQueue.main.async {
                self?.engine.enqueue(url: url, suggestedFilename: suggestedFilename)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
    }
}

// MARK: - WKWebView Wrapper

struct WebView: UIViewRepresentable {
    @ObservedObject var viewModel: BrowserViewModel

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let incognito = viewModel.activeTabIsIncognito
        if incognito { config.websiteDataStore = viewModel.incognitoDataStore }
        viewModel.webViewIsIncognito = incognito
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        // Records real finger touches so script-driven navigations that
        // happen with no recent touch can be told apart from user clicks.
        let tracker = TouchTracker()
        tracker.onTouch = { [weak coordinator = context.coordinator] in coordinator?.lastTouch = Date() }
        tracker.cancelsTouchesInView = false
        webView.addGestureRecognizer(tracker)
        webView.allowsBackForwardNavigationGestures = true
        webView.addObserver(context.coordinator, forKeyPath: #keyPath(WKWebView.estimatedProgress), options: .new, context: nil)

        viewModel.webView = webView

        let initialText: String = viewModel.currentURL?.absoluteString ?? viewModel.addressText
        let normalized: String = initialText.contains("://") ? initialText : "https://\(initialText)"
        Task { @MainActor in
            await AdBlocker.apply(to: webView.configuration.userContentController,
                                  enabled: BrowserSettingsStore.shared.adBlockEnabled)
            viewModel.attachInspector(to: webView)   // after AdBlocker.apply, which clears user scripts
            if let url = URL(string: normalized) {
                webView.load(URLRequest(url: url))
            }
        }

        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    /// The web view is now rebuilt when switching between normal and private
    /// tabs, so its KVO observer must be removed before it deallocates.
    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.removeObserver(coordinator, forKeyPath: #keyPath(WKWebView.estimatedProgress))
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

        /// WKDownload.delegate is weak, so the coordinator must own this.
        lazy var downloadDelegate = BrowserDownloadDelegate(engine: viewModel.engine)

        init(viewModel: BrowserViewModel) {
            self.viewModel = viewModel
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
            if s.adBlockEnabled && s.blockRedirects {
                if navigationAction.navigationType == .linkActivated, !AdBlocker.isAdHost(url.host) {
                    webView.load(navigationAction.request)
                }
                return nil
            }
            webView.load(navigationAction.request)
            return nil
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

            // <a download> clicks, including blob:/data: URLs the page built
            // itself. Those only exist inside the web view, so URLSession
            // can't fetch them: let WKDownload write them to disk instead.
            if navigationAction.shouldPerformDownload, let target = navigationAction.request.url {
                if target.scheme == "http" || target.scheme == "https" {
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
    @State private var isQueueExpanded: Bool = true
    @State private var showTabs: Bool = false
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

                queueDrawer
            }
        }
        .onDisappear { browserVM.dismissInspector() }
        .sheet(isPresented: $showTabs) {
            BrowserTabsView(viewModel: browserVM, isPresented: $showTabs)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openBrowserSettings)) { _ in
            showSettings = true
        }
        .sheet(isPresented: $showSettings) {
            BrowserSettingsView(viewModel: browserVM, isPresented: $showSettings)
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

    // MARK: Address Bar

    private var addressBar: some View {
        HStack(spacing: 10) {
            Button { exit() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(BrowserDesign.textSecondary)
            }

            HStack(spacing: 6) {
                Button { browserVM.goBack() } label: {
                    Image(systemName: "chevron.left")
                        .foregroundColor(browserVM.canGoBack ? BrowserDesign.textPrimary : BrowserDesign.textTertiary)
                }
                .disabled(!browserVM.canGoBack)

                Button { browserVM.goForward() } label: {
                    Image(systemName: "chevron.right")
                        .foregroundColor(browserVM.canGoForward ? BrowserDesign.textPrimary : BrowserDesign.textTertiary)
                }
                .disabled(!browserVM.canGoForward)
            }
            .font(.system(size: 15, weight: .semibold))

            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundColor(BrowserDesign.textTertiary)

                TextField("Search or enter address", text: $browserVM.addressText)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(BrowserDesign.textPrimary)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { browserVM.submitAddress() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(BrowserDesign.cardFill)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(BrowserDesign.cardStroke, lineWidth: 1))

            Button { browserVM.reload() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(BrowserDesign.textSecondary)
            }

            Button { showTabs = true } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(BrowserDesign.textSecondary, lineWidth: 1.5)
                        .frame(width: 20, height: 16)
                    Text("\(browserVM.tabs.count)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(BrowserDesign.textSecondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    // MARK: Queue Drawer

    private var queueDrawer: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(BrowserDesign.textTertiary)
                    .rotationEffect(.degrees(isQueueExpanded ? 0 : 180))

                Text("DOWNLOADS")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(BrowserDesign.signatureGradient)
                    .tracking(1.2)

                Spacer()

                Text("\(engine.downloads.count)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(BrowserDesign.textTertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                    isQueueExpanded.toggle()
                }
            }

            if isQueueExpanded && engine.downloads.isEmpty {
                Text("No downloads yet")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(BrowserDesign.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 14)
            } else if isQueueExpanded {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 8) {
                        ForEach(engine.downloads) { download in
                            MultipartDownloadRow(download: download) {
                                engine.remove(download)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                }
                .frame(maxHeight: 280)
            }
        }
        .background(.ultraThinMaterial)
        .overlay(Rectangle().fill(BrowserDesign.cardStroke).frame(height: 1), alignment: .top)
    }
}

// MARK: - Multipart Download Row

/// Visualizes each of the N parallel range downloads as its own segment
/// in a single combined bar — you can see the 4 connections racing
/// independently rather than one flat aggregate percentage.
private struct MultipartDownloadRow: View {
    @ObservedObject var download: MultipartDownload
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(download.suggestedFilename)
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .foregroundColor(BrowserDesign.textPrimary)
                    .lineLimit(1)

                Spacer()

                statusLabel

                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(BrowserDesign.textTertiary)
                }
            }

            segmentedProgressBar

            HStack {
                Text(download.isMultipart ? "\(download.parts.count) parallel connections" : "Single connection")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(BrowserDesign.textTertiary)
                Spacer()
                Text(percentString)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(BrowserDesign.textSecondary)
            }
        }
        .padding(12)
        .background(BrowserDesign.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(BrowserDesign.cardStroke, lineWidth: 1)
        )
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
