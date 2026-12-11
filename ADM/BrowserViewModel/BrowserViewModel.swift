//
//  BrowserViewModel.swift
//  Grim
//
//  Created by rs on 27/11/2026.
//


//
//  BrowserViewModel.swift
//  Grim
//
//  Browser state: tabs, session restore, snapshots, favicons, autofill, address bar.
//

import SwiftUI
import Combine
import WebKit

// MARK: - Local file hand-off

/// A local file another screen wants shown in the browser (Note editor → "Open in Browser").
/// Held until the browser's view model exists, like IncomingURLRouter does for shared links.
final class BrowserOpenRequests: ObservableObject {
    static let shared = BrowserOpenRequests()
    @Published private(set) var pendingFile: URL?

    func open(_ url: URL) { pendingFile = url }

    /// Returns the waiting file once.
    func consume() -> URL? {
        guard let url = pendingFile else { return nil }
        pendingFile = nil
        return url
    }
}

// MARK: - Browser View Model

final class BrowserViewModel: ObservableObject {
    @Published var addressText: String
    /// True while the address field has focus; live URL updates then leave the text alone.
    var isEditingAddress = false
    @Published var currentURL: URL?
    @Published var isLoading: Bool = false
    @Published var loadingProgress: Double = 0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    /// Bottom toolbar auto-hides while the page is scrolled down.
    @Published var chromeHidden: Bool = false
    /// A fetched userscript waiting for the person to confirm the install.
    @Published var pendingScriptInstall: PendingUserScript?
    @Published var toast: BrowserToast?
    /// Colour at the top of the current page (BrowserTopColorSniffer.swift); nil = black.
    @Published var pageTopColor: UIColor?
    /// GM_registerMenuCommand entries of the current page (… menu → Script Commands).
    @Published var userScriptCommands: [UserScriptCommand] = []
    /// GM API bridge of the live web view (UserScriptGM.swift).
    weak var gmBridge: UserScriptGMBridge?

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

    /// Article shown in Reader View (BrowserEnhancements.swift); nil = closed.
    @Published var readerArticle: ReaderArticle?
    /// Site Info sheet (lock icon in the address bar).
    @Published var showSiteInfo = false
    /// Watch Library (Playground/WatchLibrary.swift): saved recipes as sources to browse and watch.
    @Published var showWatchLibrary = false

    /// Find on Page bar + highlights (FindOnPage.swift).
    lazy var findOnPage = FindOnPageController { [weak self] in self?.webView }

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

    /// Site icon of the active tab, shown in the address bar when idle.
    var activeFavicon: UIImage? { activeTabIndex.flatMap { tabs[$0].favicon } }

    init(engine: MultipartDownloadEngine, startURL: String = "") {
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
        // "Mark as Ad" rules added or removed: rebuild the injected scripts (applies from the next page load).
        settings.$adRules.dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshAdBlock(enabled: BrowserSettingsStore.shared.adBlockEnabled, reload: false) }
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

        // Local files from the Note editor ("Open in Browser"). One waiting at launch
        // replaces the default start page, like a shared link.
        let files = BrowserOpenRequests.shared
        if let file = files.consume() {
            if didRestore {
                newTab(startURL: file.absoluteString)
            } else {
                addressText = file.absoluteString
                tabs[0].addressText = addressText
            }
        }
        files.$pendingFile
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let url = BrowserOpenRequests.shared.consume() else { return }
                self?.openLocalFile(url)
            }
            .store(in: &cancellables)

        // Trusted list is baked into the injected guard script: rebuild it and reload.
        // `.receive(on:)` defers past @Published's willSet so the store holds the new list.
        settings.$trustedSites.dropFirst().removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshAdBlock(enabled: BrowserSettingsStore.shared.adBlockEnabled, reload: true)
            }
            .store(in: &cancellables)

        // Background playback: audio session + resume media WebKit pauses when the app leaves the foreground.
        BackgroundMedia.activateSession()
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.markPlayingMedia() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.resumeMediaInBackground() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { _ in BackgroundMedia.activateSession() }
            .store(in: &cancellables)
        settings.$backgroundPlayback.dropFirst().removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in self?.refreshAdBlock(enabled: BrowserSettingsStore.shared.adBlockEnabled, reload: true) }
            .store(in: &cancellables)

        // A script stored a GM value: rebuild the injected scripts (fresh values for the next page), no reload.
        NotificationCenter.default.publisher(for: .userScriptValuesChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshAdBlock(enabled: BrowserSettingsStore.shared.adBlockEnabled, reload: false)
            }
            .store(in: &cancellables)

        // Userscripts changed (toggle, edit, add, delete): rebuild injected scripts and reload.
        NotificationCenter.default.publisher(for: .userScriptsDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshAdBlock(enabled: BrowserSettingsStore.shared.adBlockEnabled, reload: true)
            }
            .store(in: &cancellables)

        // "Use Local Player" (BrowserLocalPlayer.swift): its page script is added / removed with the others.
        let localPlayer = LocalPlayerSettings.shared
        localPlayer.$enabled.dropFirst().removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshAdBlock(enabled: BrowserSettingsStore.shared.adBlockEnabled, reload: true)
            }
            .store(in: &cancellables)
        localPlayer.$rejectedHosts.dropFirst().removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshAdBlock(enabled: BrowserSettingsStore.shared.adBlockEnabled, reload: false)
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

    /// Loads `url` in the active tab. Setting the address text first dismisses the Home Screen
    /// at once (Favorites, History, Bookmarks, ...) instead of waiting for the navigation to commit.
    func open(_ url: URL) {
        addressText = url.absoluteString
        if let webView { Self.load(url, in: webView) }
    }

    /// file:// pages get read access to their own folder (relative CSS / JS / images);
    /// anything else is a normal request.
    static func load(_ url: URL, in webView: WKWebView) {
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    /// A local HTML file in a new tab. Already showing that file: reload it (picks up the edit).
    func openLocalFile(_ url: URL) {
        if let webView, let live = webView.url, live.isFileURL,
           live.standardizedFileURL == url.standardizedFileURL {
            webView.reload()
            return
        }
        newTab(startURL: url.absoluteString)
    }

    /// Shows the Home Screen in the active tab ("Open Home Screen"). The page stays in the
    /// back list, so Back returns to it. Same blank-page mechanism a fresh tab uses.
    @MainActor
    func showHomeScreen() {
        guard let idx = activeTabIndex else { return }
        isEditingAddress = false
        autofillAvailable = false
        autofillChoices = []
        pageTopColor = nil
        currentURL = nil
        addressText = ""
        tabs[idx].url = nil
        tabs[idx].addressText = ""
        tabs[idx].snapshot = nil
        tabs[idx].favicon = nil
        BrowserTabStore.remove(id: tabs[idx].id)   // stale thumbnail / icon of the page we left
        persistSession()
        if let webView {
            webView.stopLoading()
            webView.load(URLRequest(url: URL(string: "about:blank")!))
        }
    }

    /// True on an empty tab: the Home Screen (BrowserHomeView) is shown instead of a page.
    var showsHome: Bool {
        currentURL == nil && addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Inspector

    /// Called once when the WKWebView is created. The same web view is reused
    /// across tabs, so a single attach covers every tab.
    @MainActor
    func attachInspector(to webView: WKWebView) {
        inspector = inspector ?? WebInspector()
        if let inspector { PlaygroundRecorder.shared.attach(to: inspector) }   // Addon Playground recorder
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
    static func topViewController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    /// "Mark as Ad": the person taps an element in the page, confirms, and it is hidden now and on every
    /// later visit to that site (BrowserSettingsStore.adRules, applied by AdBlocker.userRulesScript).
    func startAdPicker() {
        guard let wv = webView, wv.url?.scheme?.hasPrefix("http") == true else { return }
        toast = BrowserToast(text: "Tap the ad, then Hide", icon: "hand.tap.fill", ok: true)
        Task { @MainActor in
            do {
                let result = try await wv.callAsyncJavaScript(AdBlocker.pickerScript, arguments: [:],
                                                              in: nil, contentWorld: .page)
                guard let dict = result as? [String: Any],
                      let selector = dict["selector"] as? String, !selector.isEmpty,
                      let host = dict["host"] as? String else { return }   // cancelled
                let added = BrowserSettingsStore.shared.addAdRule(host: host, selector: selector)
                self.toast = BrowserToast(text: added ? "Ad hidden on this site" : "Already hidden",
                                          icon: "eye.slash.fill", ok: true)
            } catch {
                self.toast = BrowserToast(text: "Couldn't start the picker on this page",
                                          icon: "exclamationmark.triangle.fill", ok: false)
            }
        }
    }

    func refreshAdBlock(enabled: Bool, reload: Bool) {
        guard let wv = webView else { return }
        Task { @MainActor in
            await AdBlocker.apply(to: wv.configuration.userContentController, enabled: enabled)
            LocalPlayerBridge.install(into: wv.configuration.userContentController)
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
        // Not for file:// pages: restoring them skips loadFileURL's read access, so they reload from the address.
        if let wv = webView, webViewIsIncognito == tabs[idx].isIncognito,
           let live = wv.url, !live.isFileURL,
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
        BrowserExtras.shared.pruneGroups(keeping: Set(tabs.map(\.id)))
        return (tabs, tabs[min(max(saved.activeIndex, 0), tabs.count - 1)].id)
    }

    /// `activate: false` adds the tab without switching to it (GM_openInTab in the background):
    /// the page on screen keeps running, the new tab loads when it is opened.
    @discardableResult
    func newTab(startURL: String = "", incognito: Bool = false, activate: Bool = true) -> BrowserTab.ID {
        var tab = BrowserTab(addressText: startURL, isIncognito: incognito)
        if !activate, let url = URL(string: startURL), url.scheme?.hasPrefix("http") == true { tab.url = url }
        tabs.append(tab)
        if activate { switchTo(tab.id) } else { persistSession() }
        return tab.id
    }

    func closeTab(_ id: BrowserTab.ID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasActive: Bool = (activeTabID == id)
        let wasIncognito: Bool = tabs[idx].isIncognito
        let removedID = tabs[idx].id
        if !wasIncognito { recordClosed(tabs[idx]) }
        tabs.remove(at: idx)
        BrowserExtras.shared.assign(removedID, to: nil)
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

    /// Closes every tab in one group (normal or private) in a single pass,
    /// instead of calling closeTab() per tab (which would switch tabs N times).
    func closeAllTabs(incognito: Bool) {
        let removed = tabs.filter { $0.isIncognito == incognito }
        guard !removed.isEmpty else { return }
        let activeWasRemoved = removed.contains { $0.id == activeTabID }

        removed.forEach { BrowserTabStore.remove(id: $0.id) }
        if !incognito { removed.reversed().forEach(recordClosed) }
        removed.forEach { BrowserExtras.shared.assign($0.id, to: nil) }
        tabs.removeAll { $0.isIncognito == incognito }

        // Dropping all private tabs discards the private session's cookies/cache.
        if incognito { incognitoDataStore = .nonPersistent() }
        persistSession()

        if tabs.isEmpty {
            newTab(incognito: false)          // always leave one usable tab
        } else if activeWasRemoved {
            switchTo(tabs[0].id)
        }
    }

    func closeAllIncognitoTabs() { closeAllTabs(incognito: true) }

    // MARK: Recently closed (BrowserEnhancements.swift)

    private func recordClosed(_ tab: BrowserTab) {
        let live = tab.id == activeTabID ? (webView?.url?.absoluteString ?? currentURL?.absoluteString) : nil
        let text = live ?? tab.url?.absoluteString ?? tab.addressText
        let title = tab.id == activeTabID ? (webView?.title ?? "") : ""
        BrowserExtras.shared.recordClosed(url: text, title: title.isEmpty ? tab.displayTitle : title)
    }

    /// Reopens the newest closed tab, or the one picked from "Recently Closed".
    func reopenClosedTab(_ id: ClosedTab.ID? = nil) {
        guard let closed = BrowserExtras.shared.takeClosed(id) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        newTab(startURL: closed.url)
    }

    // MARK: Swipe between tabs

    /// Next (+1) or previous (-1) tab of the same kind (normal / private), wrapping around.
    /// Returns false when there is no other tab.
    @discardableResult
    func switchToAdjacentTab(_ delta: Int) -> Bool {
        guard let id = activeTabID, let current = tabs.first(where: { $0.id == id }) else { return false }
        let peers = tabs.filter { $0.isIncognito == current.isIncognito }
        guard peers.count > 1, let i = peers.firstIndex(where: { $0.id == id }) else { return false }
        let next = peers[((i + delta) % peers.count + peers.count) % peers.count]
        switchTo(next.id)
        return true
    }

    // MARK: Reader View

    /// Pulls the article out of the page; shows a toast when the page isn't one.
    @MainActor
    func openReader() {
        guard let wv = webView, let url = wv.url, url.scheme?.hasPrefix("http") == true else { return }
        Task { @MainActor in
            let result = try? await wv.callAsyncJavaScript(ReaderModeScript.extract, arguments: [:],
                                                           in: nil, contentWorld: .defaultClient)
            guard let dict = result as? [String: Any], let html = dict["html"] as? String, !html.isEmpty else {
                self.toast = BrowserToast(text: "Reader View isn't available for this page",
                                          icon: "doc.plaintext", ok: false)
                return
            }
            self.readerArticle = ReaderArticle(url: url,
                                               title: dict["title"] as? String ?? (wv.title ?? ""),
                                               byline: dict["byline"] as? String ?? "",
                                               site: dict["site"] as? String ?? (url.host ?? ""),
                                               contentHTML: html)
        }
    }

    func switchTo(_ id: BrowserTab.ID) {
        guard id != activeTabID || webView == nil else { return }
        findOnPage.dismiss()   // highlights belong to the page we're leaving
        saveActiveTabState()
        captureActiveSnapshot()   // grab the page we're leaving
        autofillAvailable = false
        autofillChoices = []
        pageTopColor = nil   // re-sniffed when the tab's page shows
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
            } else if tab.addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Empty tab: clear the old page that would otherwise sit behind the Home Screen.
                webView.load(URLRequest(url: URL(string: "about:blank")!))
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
        guard let webView = webView, let id = activeTabID,
              webView.url?.scheme?.hasPrefix("http") == true else { return }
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
        findOnPage.pageDidLoad()   // bar still open: search the new page too
    }

    // MARK: Find on Page

    /// Opens the find bar in the dock (… menu / Settings › Current Page).
    func showFindOnPage() {
        chromeHidden = false
        findOnPage.show()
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
                // One shared ephemeral session: a new URLSession per icon was never invalidated (leak).
                let session = incognito ? Self.privateIconSession : URLSession.shared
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

    /// Icon fetches for private tabs: nothing cached or stored on disk.
    private static let privateIconSession = URLSession(configuration: .ephemeral)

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
        Self.load(url, in: webView)
    }

    /// Turns whatever was typed into a URL: real addresses load directly,
    /// anything else becomes a Google search.
    func resolveInput(_ text: String) -> URL? {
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

        return BrowserExtras.shared.searchEngine.searchURL(for: text)   // Settings › Search
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }
    func stopLoading() { webView?.stopLoading(); isLoading = false }

    /// Pages behind / ahead of the current one, nearest first (long-press history menu).
    func historyItems(forward: Bool) -> [WKBackForwardListItem] {
        guard let list = webView?.backForwardList else { return [] }
        let items: [WKBackForwardListItem] = forward ? list.forwardList : Array(list.backList.reversed())
        return Array(items.prefix(12))
    }

    func go(to item: WKBackForwardListItem) { webView?.go(to: item) }
}
