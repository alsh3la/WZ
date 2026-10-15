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

    func newTab(startURL: String = "https://Google.com") {
        let tab = BrowserTab(addressText: startURL)
        tabs.append(tab)
        switchTo(tab.id)
    }

    func closeTab(_ id: BrowserTab.ID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasActive: Bool = (activeTabID == id)
        tabs.remove(at: idx)

        if tabs.isEmpty {
            newTab()
            return
        }
        if wasActive {
            let nextIndex: Int = min(idx, tabs.count - 1)
            switchTo(tabs[nextIndex].id)
        }
    }

    func switchTo(_ id: BrowserTab.ID) {
        guard id != activeTabID || webView == nil else { return }
        saveActiveTabState()
        activeTabID = id
        guard let tab = tabs.first(where: { $0.id == id }) else { return }

        addressText = tab.addressText
        currentURL = tab.url

        if let webView = webView {
            if let url = tab.url {
                webView.load(URLRequest(url: url))
            } else {
                submitAddress()
            }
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

        let initialText: String = viewModel.addressText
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
            BrowserSettingsStore.shared.recordVisit(url: webView.url, title: webView.title)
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
                    .overlay {
                        if !settings.hideInspector {
                            FloatingInspectorButton { browserVM.toggleInspector() }
                        }
                    }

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
