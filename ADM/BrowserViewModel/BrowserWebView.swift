//
//  InsetWebView.swift
//  Grim
//
//  Created by rs on 27/11/2026.
//


//
//  BrowserWebView.swift
//  Grim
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
//

import SwiftUI
import Combine
import WebKit

// MARK: - Tab-bar aware web view

/// Owns the bottom inset outright: no automatic safe-area adjustment (that was adding
/// a second, unwanted strip). The page's last line ends exactly at the web view's
/// bottom edge, or at the tab bar's top if the web view runs underneath it.
final class InsetWebView: WKWebView {
    /// Height of the host app's tab bar, not counting the home indicator.
    var tabBarHeight: CGFloat = 0 {
        didSet { if oldValue != tabBarHeight { updateBottomInset() } }
    }

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        scrollView.contentInsetAdjustmentBehavior = .never
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateBottomInset()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateBottomInset()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateBottomInset()
    }

    private func updateBottomInset() {
        let sv = scrollView
        if sv.contentInsetAdjustmentBehavior != .never { sv.contentInsetAdjustmentBehavior = .never }
        guard let win = window else { return }
        let frameInWindow = convert(bounds, to: nil)
        let safeBottom = win.bounds.height - win.safeAreaInsets.bottom
        var inset: CGFloat = 0
        // Only when the web view actually runs into the home-indicator area is it
        // sitting under an overlaid tab bar; otherwise its bottom edge IS the tab bar's top.
        if frameInWindow.maxY > safeBottom + 1 {
            let tabBarTop = safeBottom - tabBarHeight
            inset = max(0, frameInWindow.maxY - tabBarTop).rounded()
        }
        guard sv.contentInset.bottom != inset || sv.verticalScrollIndicatorInsets.bottom != inset else { return }
        sv.contentInset.bottom = inset
        sv.verticalScrollIndicatorInsets.bottom = inset
    }
}
// MARK: - WKWebView Wrapper

struct WebView: UIViewRepresentable {
    @ObservedObject var viewModel: BrowserViewModel
    /// Height of the host app's tab bar. The web view runs underneath it (no black strip
    /// behind a floating bar), so the page gets this much extra scroll room at the bottom.
    var bottomInset: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme   // re-runs updateUIView when the theme changes

    /// Lets the last bit of the page scroll clear of the tab bar (see InsetWebView).
       private func applyBottomInset(_ webView: WKWebView) {
           (webView as? InsetWebView)?.tabBarHeight = bottomInset
       }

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
        let webView = InsetWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        Self.syncSystemTheme(webView)
        applyBottomInset(webView)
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
        // Replaced by custom edge swipes (bubble indicator, haptics, flick support).
        webView.allowsBackForwardNavigationGestures = false
        context.coordinator.installEdgeSwipes(on: webView)
        webView.addObserver(context.coordinator, forKeyPath: #keyPath(WKWebView.estimatedProgress), options: .new, context: nil)

        // Pull down at the top of the page to reload.
        let refresh = UIRefreshControl()
        refresh.tintColor = UIColor(red: 0.36, green: 0.82, blue: 0.98, alpha: 1)
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.handlePullToRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh
        context.coordinator.refreshControl = refresh

        viewModel.webView = webView

        // GM API for userscripts (UserScriptGM.swift): handler lives only in the scripts' own content world.
        let gm = UserScriptGMBridge(webView: webView, viewModel: viewModel)
        gm.install(into: webView.configuration.userContentController)
        context.coordinator.gmBridge = gm
        viewModel.gmBridge = gm

        // Website videos → app player (BrowserLocalPlayer.swift).
        context.coordinator.localPlayer.webView = webView
        webView.configuration.userContentController.add(
            WeakLocalPlayerHandler(context.coordinator.localPlayer), name: LocalPlayerBridge.handlerName)

        // Keep the address bar and back/forward state in step with the page as it changes,
        // not only when a full load finishes (link taps, redirects, single-page sites,
        // history.pushState and back/forward all change the URL without a didFinish).
        context.coordinator.urlSub = webView.publisher(for: \.url)
            .receive(on: DispatchQueue.main)
            .sink { [weak coordinator = context.coordinator, weak webView, weak vm = viewModel] _ in
                coordinator?.syncLocation(webView)
                // Single-page sites change page without a load: re-read the top colour.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { vm?.sniffTopColor(webView) }
            }
        context.coordinator.navStateSub = Publishers.CombineLatest(
                webView.publisher(for: \.canGoBack), webView.publisher(for: \.canGoForward))
            .receive(on: DispatchQueue.main)
            .sink { [weak coordinator = context.coordinator, weak webView] _, _ in
                coordinator?.syncLocation(webView)
            }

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

        // Status-bar strip follows the page: re-read the top colour shortly after scrolling stops.
        context.coordinator.colorSub = webView.scrollView.publisher(for: \.contentOffset)
            .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak vm = viewModel, weak webView] _ in vm?.sniffTopColor(webView) }

        let initialText: String = (viewModel.currentURL?.absoluteString ?? viewModel.addressText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Same rules as the address bar: a search term ("cats") becomes a search, not https://cats.
        let initialURL: URL? = initialText.isEmpty ? nil : viewModel.resolveInput(initialText)
        Task { @MainActor in
            await AdBlocker.apply(to: webView.configuration.userContentController,
                                  enabled: BrowserSettingsStore.shared.adBlockEnabled)
            LocalPlayerBridge.install(into: webView.configuration.userContentController)
            viewModel.attachInspector(to: webView)   // after AdBlocker.apply, which clears user scripts
            if let state = viewModel.restoreDataForActiveTab() {
                webView.interactionState = state
            } else if let url = initialURL {
                BrowserViewModel.load(url, in: webView)   // file:// needs loadFileURL
            }
        }

        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        _ = colorScheme
        Self.syncSystemTheme(uiView)
        applyBottomInset(uiView)
    }

    /// The web view is now rebuilt when switching between normal and private
    /// tabs, so its KVO observer must be removed before it deallocates.
    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.removeObserver(coordinator, forKeyPath: #keyPath(WKWebView.estimatedProgress))
        coordinator.scrollSub = nil
        coordinator.colorSub = nil
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: LocalPlayerBridge.handlerName)
        UserScriptGMBridge.uninstall(from: uiView.configuration.userContentController)
        coordinator.gmBridge = nil
        coordinator.urlSub = nil
        coordinator.navStateSub = nil
        if let o = coordinator.themeObserver { NotificationCenter.default.removeObserver(o) }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    /// Round arrow bubble that follows the finger during a back / forward edge swipe.
    final class EdgeSwipeIndicator: UIView {
        static let size: CGFloat = 46
        private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        private let icon = UIImageView()
        private(set) var armed = false

        init(forward: Bool) {
            super.init(frame: CGRect(x: 0, y: 0, width: Self.size, height: Self.size))
            isUserInteractionEnabled = false
            alpha = 0
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.5
            layer.shadowRadius = 8
            layer.shadowOffset = CGSize(width: 0, height: 3)

            blur.frame = bounds
            blur.clipsToBounds = true
            blur.layer.cornerRadius = Self.size / 2
            blur.layer.borderWidth = 1
            blur.layer.borderColor = UIColor.white.withAlphaComponent(0.15).cgColor
            addSubview(blur)

            icon.image = UIImage(systemName: forward ? "chevron.right" : "chevron.left",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .bold))
            icon.tintColor = .white
            icon.contentMode = .center
            icon.frame = bounds
            addSubview(icon)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        /// Armed = released now, the page changes. Fills with the accent cyan.
        func setArmed(_ on: Bool) {
            guard on != armed else { return }
            armed = on
            UIView.animate(withDuration: 0.18) {
                self.blur.backgroundColor = on ? UIColor(red: 0.36, green: 0.82, blue: 0.98, alpha: 0.9) : .clear
                self.icon.tintColor = on ? .black : .white
            }
        }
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
        var colorSub: AnyCancellable?
        var urlSub: AnyCancellable?
        var navStateSub: AnyCancellable?
        var themeObserver: NSObjectProtocol?
        var gmBridge: UserScriptGMBridge?
        private var lastScrollY: CGFloat = 0
        weak var refreshControl: UIRefreshControl?
        /// The next navigation is our own error card (loadSimulatedRequest), not a real page.
        private var errorPagePending = false
        /// The page on screen is the error card: keep it out of history and thumbnails.
        private(set) var showingErrorPage = false

        @MainActor @objc func handlePullToRefresh(_ control: UIRefreshControl) {
            guard let webView = control.superview?.superview as? WKWebView ?? viewModel.webView,
                  let url = webView.url, url.absoluteString != "about:blank" else {
                control.endRefreshing()
                return
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            if showingErrorPage { webView.load(URLRequest(url: url)) } else { webView.reload() }
            // Safety net: never spin forever if no delegate callback comes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak control] in control?.endRefreshing() }
        }

        private func endRefreshing() {
            DispatchQueue.main.async { [weak self] in self?.refreshControl?.endRefreshing() }
        }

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

        // MARK: Back / forward edge swipes

        private weak var swipeWebView: WKWebView?
        private var backIndicator: EdgeSwipeIndicator?
        private var forwardIndicator: EdgeSwipeIndicator?
        private let swipeThreshold: CGFloat = 90

        @MainActor
        func installEdgeSwipes(on webView: WKWebView) {
            swipeWebView = webView
            let back = EdgeSwipeIndicator(forward: false)
            let forward = EdgeSwipeIndicator(forward: true)
            backIndicator = back
            forwardIndicator = forward
            webView.addSubview(back)
            webView.addSubview(forward)
            for edge in [UIRectEdge.left, .right] {
                let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
                pan.edges = edge
                webView.addGestureRecognizer(pan)
            }
        }

        @MainActor @objc func handleEdgePan(_ g: UIScreenEdgePanGestureRecognizer) {
            guard let webView = swipeWebView, let back = backIndicator, let forward = forwardIndicator else { return }
            let isBack = g.edges == .left
            let indicator = isBack ? back : forward
            let canGo = isBack ? webView.canGoBack : webView.canGoForward
            let half = EdgeSwipeIndicator.size / 2

            let travelled = abs(g.translation(in: webView).x)
            let progress = min(travelled / swipeThreshold, 1)
            // Eases to a stop instead of following the finger 1:1.
            let slide = min(travelled, 140) * 0.55
            let x = isBack ? -half + 4 + slide : webView.bounds.width + half - 4 - slide
            let y = min(max(g.location(in: webView).y, 90), max(webView.bounds.height - 130, 90))

            switch g.state {
            case .began:
                indicator.layer.removeAllAnimations()
                indicator.setArmed(false)
                indicator.center = CGPoint(x: x, y: y)

            case .changed:
                indicator.center = CGPoint(x: x, y: y)
                let scale = 0.65 + 0.35 * progress
                indicator.transform = CGAffineTransform(scaleX: scale, y: scale)
                // Dimmed when there's no page to go to.
                indicator.alpha = canGo ? min(1, progress * 1.4) : min(0.35, progress * 0.5)
                let armed = canGo && progress >= 1
                if armed != indicator.armed {
                    indicator.setArmed(armed)
                    if armed { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                }

            case .ended:
                // Past the threshold, or a quick flick that has travelled a little.
                let flicked = abs(g.velocity(in: webView).x) > 800 && travelled > 40
                let commit = canGo && (progress >= 1 || flicked)
                if commit {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if isBack { webView.goBack() } else { webView.goForward() }
                } else if !canGo && progress >= 1 {
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                }
                dismissIndicator(indicator, isBack: isBack, width: webView.bounds.width)

            default:
                dismissIndicator(indicator, isBack: isBack, width: webView.bounds.width)
            }
        }

        @MainActor
        private func dismissIndicator(_ indicator: EdgeSwipeIndicator, isBack: Bool, width: CGFloat) {
            let half = EdgeSwipeIndicator.size / 2
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.4) {
                indicator.center.x = isBack ? -half - 4 : width + half + 4
                indicator.alpha = 0
                indicator.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
            } completion: { _ in
                indicator.setArmed(false)
            }
        }

        /// WKDownload.delegate is weak, so the coordinator must own this.
        lazy var downloadDelegate = BrowserDownloadDelegate(engine: viewModel.engine)

        /// "Use Local Player" hand-off (BrowserLocalPlayer.swift).
        lazy var localPlayer = LocalPlayerController(viewModel: viewModel)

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
            MainActor.assumeIsolated { gmBridge?.pageWillLoad() }   // old page's script commands go away
            viewModel.isLoading = true
            viewModel.chromeHidden = false
            viewModel.autofillAvailable = false
            pageCommitted = false
            showingErrorPage = errorPagePending
            errorPagePending = false
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            pageCommitted = true
            syncLocation(webView)
            // Text size saved for this site (Site Info sheet).
            let zoom = BrowserExtras.shared.zoom(for: webView.url?.host)
            if webView.pageZoom != zoom { webView.pageZoom = zoom }
        }

        /// Pushes the web view's live URL and back/forward state into the view model.
        /// The address text is only rewritten when the person isn't typing in it.
        func syncLocation(_ webView: WKWebView?) {
            guard let webView else { return }
            viewModel.canGoBack = webView.canGoBack
            viewModel.canGoForward = webView.canGoForward
            // Back to the blank page = back to the Home Screen.
            if webView.url?.absoluteString == "about:blank" {
                if viewModel.currentURL != nil { viewModel.currentURL = nil }
                if !viewModel.isEditingAddress { viewModel.addressText = "" }
                return
            }
            guard let url = webView.url, url.scheme?.hasPrefix("http") == true else { return }
            if viewModel.currentURL != url { viewModel.currentURL = url }
            if !viewModel.isEditingAddress, viewModel.addressText != url.absoluteString {
                viewModel.addressText = url.absoluteString
            }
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
            // Trusted site / known sign-in provider: real popup window that keeps
            // window.opener, so OAuth and payment flows can talk back to the page.
            if PopupTrust.isTrusted(popupURL: url, openerHost: webView.url?.host) {
                return presentPopup(configuration: configuration)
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

        @MainActor
        private func presentPopup(configuration: WKWebViewConfiguration) -> WKWebView? {
            guard let presenter = BrowserViewModel.topViewController() else { return nil }
            let controller = PopupWindowController(configuration: configuration)
            controller.modalPresentationStyle = .pageSheet
            presenter.present(controller, animated: true)
            return controller.webView
        }

        // MARK: Link long-press menu (page preview + Open / New Tab / Copy / Share)

        /// The preview showing for the current long-press, so it can be stopped when the menu closes.
        private var linkPreview: LinkPreviewController?

        /// Touch-and-hold on a link: Safari-style live page preview with a menu.
        /// Tapping the preview opens the link in this tab. Anything that isn't a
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
            // From a private tab, "New Tab" stays private and the preview uses private cookies (like Safari).
            let inPrivate = vm.activeTabIsIncognito
            let showPreview = BrowserSettingsStore.shared.linkPreviews
            let privateStore: WKWebsiteDataStore? = inPrivate ? vm.incognitoDataStore : nil
            let config = UIContextMenuConfiguration(
                identifier: url as NSURL,
                previewProvider: showPreview ? { [weak self] in
                    let preview = LinkPreviewController(
                        url: url,
                        incognito: inPrivate,
                        dataStore: privateStore)
                    self?.linkPreview = preview
                    return preview
                } : nil
            ) { [weak webView] _ in
                let open = UIAction(
                    title: "Open",
                    image: UIImage(systemName: "safari")
                ) { _ in
                    vm.open(url)
                }
                let newTab = UIAction(
                    title: inPrivate ? "Open in New Private Tab" : "Open in New Tab",
                    image: UIImage(systemName: "plus.square.on.square")
                ) { _ in
                    vm.newTab(startURL: url.absoluteString, incognito: inPrivate)
                }
                let backgroundTab = UIAction(
                    title: "Open in Background",
                    image: UIImage(systemName: "square.on.square.dashed")
                ) { _ in
                    vm.newTab(startURL: url.absoluteString, incognito: inPrivate, activate: false)
                    vm.toast = BrowserToast(text: "Opened in a new tab", icon: "plus.square.on.square", ok: true)
                }
                let privateTab = UIAction(
                    title: "Open in Private Tab",
                    image: UIImage(systemName: "eyeglasses")
                ) { _ in
                    vm.newTab(startURL: url.absoluteString, incognito: true)
                }
                let openGroup = UIMenu(options: .displayInline, children:
                    inPrivate ? [open, newTab, backgroundTab] : [open, newTab, backgroundTab, privateTab])

                let copy = UIAction(
                    title: "Copy Link",
                    image: UIImage(systemName: "doc.on.doc")
                ) { _ in
                    UIPasteboard.general.string = url.absoluteString
                }
                let share = UIAction(
                    title: "Share…",
                    image: UIImage(systemName: "square.and.arrow.up")
                ) { _ in
                    // Wait for the menu to finish dismissing before presenting.
                    DispatchQueue.main.async {
                        guard let presenter = BrowserViewModel.topViewController() else { return }
                        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                        if let pop = sheet.popoverPresentationController {
                            pop.sourceView = webView ?? presenter.view
                            pop.sourceRect = CGRect(x: (pop.sourceView?.bounds.midX ?? 0),
                                                    y: (pop.sourceView?.bounds.midY ?? 0),
                                                    width: 1, height: 1)
                        }
                        presenter.present(sheet, animated: true)
                    }
                }
                let linkGroup = UIMenu(options: .displayInline, children: [copy, share])

                return UIMenu(title: url.absoluteString, children: [openGroup, linkGroup])
            }
            completionHandler(config)
        }

        /// Tapping the preview itself: open the link here, like Safari.
        func webView(
            _ webView: WKWebView,
            contextMenuForElement elementInfo: WKContextMenuElementInfo,
            willCommitWithAnimator animator: UIContextMenuInteractionCommitAnimating
        ) {
            guard let url = elementInfo.linkURL else { return }
            animator.preferredCommitStyle = .pop
            animator.addCompletion { [weak self] in
                self?.viewModel.open(url)
            }
        }

        /// Menu closed (any way): stop the preview's loading and media right away.
        func webView(_ webView: WKWebView, contextMenuDidEndForElement elementInfo: WKContextMenuElementInfo) {
            linkPreview?.tearDown()
            linkPreview = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            viewModel.isLoading = false
            endRefreshing()
            if showingErrorPage {
                // Our "Can't open this page" card: show its address, but no history, snapshot or autofill.
                viewModel.canGoBack = webView.canGoBack
                viewModel.canGoForward = webView.canGoForward
                return
            }
            // The blank page behind the Home Screen (about:blank) must not become the current page.
            if let live = webView.url, live.scheme?.hasPrefix("http") == true {
                viewModel.currentURL = live
                viewModel.addressText = live.absoluteString
            }
            viewModel.canGoBack = webView.canGoBack
            viewModel.canGoForward = webView.canGoForward
            viewModel.saveActiveTabState()
            // Private tabs leave no history.
            if !viewModel.activeTabIsIncognito {
                BrowserSettingsStore.shared.recordVisit(url: webView.url, title: webView.title)
            }
            viewModel.pageDidFinish(webView)
            viewModel.sniffTopColor(webView)
            if let url = webView.url, GreasyForkDetector.isScriptListingPage(url) {
                viewModel.toast = BrowserToast(text: "Userscript page: tap the site's Install button",
                                               icon: "puzzlepiece.extension.fill", ok: true)
            }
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
            endRefreshing()
        }

        /// The page never started (offline, DNS, TLS, refused, or a download took over).
        /// Without this the progress bar and the stop (✕) button stayed on forever.
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            viewModel.isLoading = false
            viewModel.loadingProgress = 0
            endRefreshing()
            let ns = error as NSError
            // Cancelled by us or the person, or handed to a download / the local player: not an error.
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            if ns.domain == "WebKitErrorDomain" && (ns.code == 102 || ns.code == 204) { return }
            // Friendly in-page card with Try Again, under the address that failed (like Safari).
            if let failed = (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? webView.url,
               failed.scheme?.hasPrefix("http") == true {
                errorPagePending = true
                webView.loadSimulatedRequest(URLRequest(url: failed),
                                             responseHTML: BrowserErrorPage.html(for: failed, error: ns))
                return
            }
            viewModel.toast = BrowserToast(text: "Couldn't open page: \(ns.localizedDescription)",
                                           icon: "wifi.exclamationmark", ok: false)
        }

        /// WebKit's page process was killed (memory pressure, crash): the view goes blank. Reload it.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            viewModel.isLoading = false
            if webView.url != nil { webView.reload() }
        }

        // MARK: JavaScript dialogs (alert / confirm / prompt)

        /// Without these, alert() did nothing and confirm() always answered "Cancel",
        /// which breaks "Are you sure?" buttons, some logins and checkouts.
        @MainActor
        private func presentDialog(_ alert: UIAlertController, fallback: () -> Void) {
            // A page dialog must never stay unanswered: WebKit waits for the handler.
            guard let presenter = BrowserViewModel.topViewController(), presenter.view.window != nil else {
                fallback()
                return
            }
            presenter.present(alert, animated: true)
        }

        private func dialogTitle(_ frame: WKFrameInfo) -> String {
            let host = frame.securityOrigin.host
            return host.isEmpty ? "This page says" : host
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            let alert = UIAlertController(title: dialogTitle(frame), message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
            presentDialog(alert, fallback: completionHandler)
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            let alert = UIAlertController(title: dialogTitle(frame), message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
            presentDialog(alert) { completionHandler(false) }
        }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                     defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (String?) -> Void) {
            let alert = UIAlertController(title: dialogTitle(frame), message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
                completionHandler(alert?.textFields?.first?.text ?? "")
            })
            presentDialog(alert) { completionHandler(nil) }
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

            // Raw .user.js (GreasyFork's "Install this script"): show the install sheet
            // instead of rendering or downloading the source.
            if navigationResponse.isForMainFrame, GreasyForkDetector.isRawUserScriptURL(url) {
                decisionHandler(.cancel)
                viewModel.offerUserScriptInstall(from: url)
                return
            }

            // "Use Local Player": a video file / stream playlist opened as a page goes to the app player.
            let localPlayer = LocalPlayerSettings.shared
            if navigationResponse.isForMainFrame, localPlayer.enabled,
               LocalPlayerController.isVideoResponse(navigationResponse.response),
               !(httpResponse.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased().contains("attachment"),
               !localPlayer.isRejected(url.host), !localPlayer.isRejected(webView.url?.host) {
                decisionHandler(.cancel)
                let referer = webView.backForwardList.currentItem?.url
                Task { @MainActor in self.localPlayer.openDirect(url, referer: referer) }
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

// MARK: - Popup window (trusted sites / sign-in)

/// Hosts a pop-up web view created from the opener's configuration, so
/// `window.opener`, `postMessage` and `window.close()` keep working.
@MainActor
final class PopupWindowController: UIViewController, WKUIDelegate, WKNavigationDelegate {
    let webView: WKWebView

    init(configuration: WKWebViewConfiguration) {
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
        webView.uiDelegate = self
        webView.navigationDelegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black

        let done = UIButton(type: .system)
        done.setTitle("Done", for: .normal)
        done.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        done.tintColor = UIColor(red: 0.36, green: 0.82, blue: 0.98, alpha: 1)
        done.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        done.translatesAutoresizingMaskIntoConstraints = false

        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(done)
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            done.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            done.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            done.heightAnchor.constraint(equalToConstant: 32),
            webView.topAnchor.constraint(equalTo: done.bottomAnchor, constant: 4),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { webView.stopLoading() }
    }

    @objc private func closeTapped() { dismiss(animated: true) }

    func webViewDidClose(_ webView: WKWebView) { dismiss(animated: true) }

    /// Nested window.open inside the popup loads in place.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        webView.load(navigationAction.request)
        return nil
    }
}
