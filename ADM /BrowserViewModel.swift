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
import AVFoundation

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

extension Notification.Name {
    /// Posted by the Current Downloads sheet ("Show in Folder"). MainAppView switches to the Library tab.
    static let showDownloadsFolder = Notification.Name("showDownloadsFolder")
}

// MARK: - Background media

enum BackgroundMedia {
    /// `.playback` lets audio continue with the screen locked or the app in the background.
    /// Needs Background Modes → "Audio, AirPlay, and Picture in Picture" on the target.
    static func activateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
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

/// Short-lived pill message shown over the page.
struct BrowserToast: Equatable, Identifiable {
    let id = UUID()
    let text: String
    let icon: String
    let ok: Bool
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

        // Userscripts changed (toggle, edit, add, delete): rebuild injected scripts and reload.
        NotificationCenter.default.publisher(for: .userScriptsDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshAdBlock(enabled: BrowserSettingsStore.shared.adBlockEnabled, reload: true)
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
        webView?.load(URLRequest(url: url))
    }

    /// Shows the Home Screen in the active tab ("Open Home Screen"). The page stays in the
    /// back list, so Back returns to it. Same blank-page mechanism a fresh tab uses.
    @MainActor
    func showHomeScreen() {
        guard let idx = activeTabIndex else { return }
        isEditingAddress = false
        autofillAvailable = false
        autofillChoices = []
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

    // MARK: Background playback

    /// Remembers which media elements are playing right before the app resigns active.
    @MainActor
    private func markPlayingMedia() {
        guard BrowserSettingsStore.shared.backgroundPlayback, let webView else { return }
        webView.evaluateJavaScript("""
        (function(){window.__rsWasPlaying=[].slice.call(document.querySelectorAll('video,audio'))
        .filter(function(m){return !m.paused&&!m.ended;});})();
        """, completionHandler: nil)
    }

    /// WebKit pauses video when backgrounded; resume what was playing a few times
    /// over the first seconds (the pause can land after the notification).
    @MainActor
    private func resumeMediaInBackground() {
        guard BrowserSettingsStore.shared.backgroundPlayback else { return }
        BackgroundMedia.activateSession()
        for delay in [0.25, 1.0, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard UIApplication.shared.applicationState == .background else { return }
                self?.webView?.evaluateJavaScript("""
                (function(){(window.__rsWasPlaying||[]).forEach(function(m){
                if(m.paused){var p=m.play();if(p&&p.catch)p.catch(function(){});}});})();
                """, completionHandler: nil)
            }
        }
    }

    // MARK: Userscript install

    /// A raw `.user.js` link was opened: fetch, validate, then show the install sheet.
    @MainActor
    func offerUserScriptInstall(from url: URL) {
        let referer = webView?.url?.absoluteString
        let incognito = activeTabIsIncognito
        Task { [weak self] in
            do {
                let pending = try await UserScriptFetcher.fetch(url, referer: referer, ephemeral: incognito)
                self?.pendingScriptInstall = pending
            } catch {
                self?.toast = BrowserToast(text: error.localizedDescription,
                                           icon: "exclamationmark.triangle.fill", ok: false)
            }
        }
    }

    @MainActor
    func confirmScriptInstall(_ pending: PendingUserScript) {
        UserScriptManager.shared.add(name: pending.metadata.name, code: pending.code, atStart: pending.atStart)
        toast = BrowserToast(text: "Installed “\(pending.metadata.name)”", icon: "checkmark.circle.fill", ok: true)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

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

    func newTab(startURL: String = "", incognito: Bool = false) {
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

    /// Closes every tab in one group (normal or private) in a single pass,
    /// instead of calling closeTab() per tab (which would switch tabs N times).
    func closeAllTabs(incognito: Bool) {
        let removed = tabs.filter { $0.isIncognito == incognito }
        guard !removed.isEmpty else { return }
        let activeWasRemoved = removed.contains { $0.id == activeTabID }

        removed.forEach { BrowserTabStore.remove(id: $0.id) }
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
    func stopLoading() { webView?.stopLoading(); isLoading = false }

    /// Pages behind / ahead of the current one, nearest first (long-press history menu).
    func historyItems(forward: Bool) -> [WKBackForwardListItem] {
        guard let list = webView?.backForwardList else { return [] }
        let items: [WKBackForwardListItem] = forward ? list.forwardList : Array(list.backList.reversed())
        return Array(items.prefix(12))
    }

    func go(to item: WKBackForwardListItem) { webView?.go(to: item) }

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
        // Replaced by custom edge swipes (bubble indicator, haptics, flick support).
        webView.allowsBackForwardNavigationGestures = false
        context.coordinator.installEdgeSwipes(on: webView)
        webView.addObserver(context.coordinator, forKeyPath: #keyPath(WKWebView.estimatedProgress), options: .new, context: nil)

        viewModel.webView = webView

        // Keep the address bar and back/forward state in step with the page as it changes,
        // not only when a full load finishes (link taps, redirects, single-page sites,
        // history.pushState and back/forward all change the URL without a didFinish).
        context.coordinator.urlSub = webView.publisher(for: \.url)
            .receive(on: DispatchQueue.main)
            .sink { [weak coordinator = context.coordinator, weak webView] _ in
                coordinator?.syncLocation(webView)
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

        let initialText: String = viewModel.currentURL?.absoluteString ?? viewModel.addressText
        let normalized: String = initialText.contains("://") ? initialText : "https://\(initialText)"
        Task { @MainActor in
            await AdBlocker.apply(to: webView.configuration.userContentController,
                                  enabled: BrowserSettingsStore.shared.adBlockEnabled)
            viewModel.attachInspector(to: webView)   // after AdBlocker.apply, which clears user scripts
            if let state = viewModel.restoreDataForActiveTab() {
                webView.interactionState = state
            } else if !initialText.isEmpty, let url = URL(string: normalized) {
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
        var urlSub: AnyCancellable?
        var navStateSub: AnyCancellable?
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
            syncLocation(webView)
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
/// gradient (cyan → sky), same gradient icon tiles, same glass cards.
private enum BrowserDesign {
    static let cyan = Color(red: 0.36, green: 0.82, blue: 0.98)
    static let sky = Color(red: 0.27, green: 0.55, blue: 1.0)

    static var signatureGradient: LinearGradient {
        LinearGradient(colors: [cyan, sky], startPoint: .topLeading, endPoint: .bottomTrailing)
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
    /// Chosen in Browser Settings > Top Bar (BrowserTopBarStyles.swift).
    @AppStorage(BrowserTopBarStyle.storageKey) private var topBarStyleRaw = BrowserTopBarStyle.classic.rawValue
    private var topBarStyle: BrowserTopBarStyle { BrowserTopBarStyle(rawValue: topBarStyleRaw) ?? .classic }

    @Environment(\.dismiss) private var dismiss

    /// Called when the person taps the exit control. Defaults to dismissing
    /// this view via the environment, but callers presenting it some other
    /// way (not a sheet/fullScreenCover) can override it.
    var onExit: (() -> Void)?

    /// Height of the host app's tab bar, so the tab grid can keep clear of it.
    var bottomInset: CGFloat = 0

    /// Pass in the same engine instance the rest of the app uses (e.g. the
    /// one owned by DownloadManagerView) so downloads started here show up
    /// in the main queue too. Omit it to run the browser standalone.
    init(
        engine: MultipartDownloadEngine = MultipartDownloadEngine(partCount: 4),
        startURL: String = "",
        bottomInset: CGFloat = 0,
        onExit: (() -> Void)? = nil
    ) {
        self.bottomInset = bottomInset
        _engine = StateObject(wrappedValue: engine)
        _browserVM = StateObject(wrappedValue: BrowserViewModel(engine: engine, startURL: startURL))
        self.onExit = onExit
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                addressBar

                if browserVM.isLoading && !topBarStyle.drawsOwnProgress {
                    GeometryReader { geo in
                        Capsule()
                            .fill(BrowserDesign.signatureGradient)
                            .frame(width: geo.size.width * max(browserVM.loadingProgress, 0.06))
                            .animation(.easeOut(duration: 0.2), value: browserVM.loadingProgress)
                    }
                    .frame(height: 2)
                    .transition(.opacity)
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

            // New Home Screen (wallpaper, search, recent searches) on empty tabs.
            // Covers the address bar and the page; the web view stays alive underneath.
            if browserVM.showsHome {
                BrowserHomeView(
                    viewModel: browserVM,
                    bottomInset: bottomInset,
                    onShowTabs: { browserVM.captureActiveSnapshot(); showTabs = true },
                    onShowFavorites: { showBookmarks = true },
                    onShowDownloads: { showDownloads = true },
                    onShowSettings: { showSettings = true }
                )
                .scaleEffect(showTabs ? 0.9 : 1)
                .opacity(showTabs ? 0 : 1)
                .blur(radius: showTabs ? 6 : 0)
            }
        }
        .onDisappear {
            browserVM.dismissInspector()
            browserVM.saveActiveTabState()
        }
        .onChange(of: addressFocused) { _, focused in
            browserVM.isEditingAddress = focused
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
                BrowserTabsView(viewModel: browserVM, isPresented: $showTabs, bottomInset: bottomInset)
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
        .sheet(item: $browserVM.pendingScriptInstall) { pending in
            UserScriptInstallSheet(pending: pending) { browserVM.confirmScriptInstall(pending) }
                .presentationDetents([.height(330), .medium])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: browserVM.toast) { _, toast in
            if let toast { showSendToast(toast.text, icon: toast.icon, ok: toast.ok) }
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

    /// Adds the active page (title + favicon + URL) to the Home Screen favorites.
    @MainActor
    private func addCurrentToHomeFavorites() {
        guard let url = sendableTabURL else { return }
        let store = HomeFavoritesStore.shared
        if store.contains(url) {
            showSendToast("Already in Home favorites", icon: "star.fill", ok: true)
        } else if store.isFull {
            showSendToast("Home favorites are full", icon: "exclamationmark.triangle.fill", ok: false)
        } else {
            store.add(title: browserVM.webView?.title ?? "", url: url, icon: browserVM.activeFavicon)
            showSendToast("Added to Home favorites", icon: "star.fill", ok: true)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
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

    /// Items of the "…" menu. The top bar (BrowserTopBarStyles.swift) draws the button itself.
    @ViewBuilder
    private var moreMenuItems: some View {
            Button { sendCurrentTab() } label: {
                Label("Send Current Tab", systemImage: "desktopcomputer.and.arrow.down")
            }
            .disabled(sendableTabURL == nil || isSendingTab)
            Button { showDownloads = true } label: {
                Label(activeDownloadCount > 0 ? "Downloads (\(activeDownloadCount))" : "Downloads",
                      systemImage: "arrow.down.circle")
            }
            Button { browserVM.startAdPicker() } label: {
                Label("Mark as Ad", systemImage: "eye.slash")
            }
            .disabled(browserVM.currentURL?.scheme?.hasPrefix("http") != true)
            Button { addCurrentToHomeFavorites() } label: {
                Label("Add to Home Favorites", systemImage: "star")
            }
            .disabled(sendableTabURL == nil)
            Divider()
            Button(role: .destructive) { exit() } label: {
                Label("Close Browser", systemImage: "xmark.circle")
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

    private var isPrivateTab: Bool { browserVM.activeTabIsIncognito }

    private var displayURL: URL? { browserVM.currentURL ?? URL(string: browserVM.addressText) }

    private var isInsecure: Bool { displayURL?.scheme?.lowercased() == "http" }

    /// "google.com" + "/search?q=…", split so the idle pill can bold the host and dim the rest.
    private var idleParts: (host: String, rest: String) {
        guard let url = displayURL, let host = url.host, !host.isEmpty else {
            return (browserVM.addressText, "")
        }
        var h = host
        if h.hasPrefix("www.") { h.removeFirst(4) }
        var rest = url.path == "/" ? "" : url.path
        if let q = url.query, !q.isEmpty { rest += "?" + q }
        return (h, rest)
    }

    @ViewBuilder
    private var addressLeadingIcon: some View {
        if addressFocused {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(BrowserDesign.cyan)
        } else if let favicon = browserVM.activeFavicon {
            Image(uiImage: favicon)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else if isPrivateTab {
            Image(systemName: "eyeglasses")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(BrowserDesign.sky)
        } else if isInsecure {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.orange)
        } else {
            Image(systemName: "lock.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(BrowserDesign.textTertiary)
        }
    }

    private func barButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(BrowserDesign.textSecondary)
                .frame(width: 36, height: 36)
                .background(Circle().fill(BrowserDesign.cardFill))
                .overlay(Circle().stroke(BrowserDesign.cardStroke, lineWidth: 1))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
    }

    private var addressBar: some View {
        BrowserTopBar(
            style: topBarStyle,
            text: $browserVM.addressText,
            focused: $addressFocused,
            pageTitle: browserVM.webView?.title ?? "",
            host: idleParts.host,
            rest: idleParts.rest,
            favicon: browserVM.activeFavicon,
            isPrivate: isPrivateTab,
            isInsecure: isInsecure,
            isLoading: browserVM.isLoading,
            progress: browserVM.loadingProgress,
            hasDownloads: activeDownloadCount > 0,
            onSubmit: { commitTyped() },
            onReload: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if browserVM.isLoading { browserVM.stopLoading() } else { browserVM.reload() }
            }
        ) {
            moreMenuItems
        }
    }

    // MARK: Bottom Toolbar

    /// Back · Forward · Share · Bookmarks · Tabs · Settings. Floats over the page on a
    /// see-through glass capsule and slides away while scrolling down.
    private var bottomToolbar: some View {
        let url = browserVM.currentURL
        let saved = settings.isBookmarked(url)
        return HStack(spacing: 0) {
            toolbarButton("chevron.left", enabled: browserVM.canGoBack) { browserVM.goBack() }
                .contextMenu { historyMenu(forward: false) }
            toolbarButton("chevron.right", enabled: browserVM.canGoForward) { browserVM.goForward() }
                .contextMenu { historyMenu(forward: true) }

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
                        .stroke(browserVM.activeTabIsIncognito ? BrowserDesign.sky : Color.white, lineWidth: 1.8)
                        .frame(width: 22, height: 18)
                    Text("\(browserVM.tabs.count)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(browserVM.activeTabIsIncognito ? BrowserDesign.sky : .white)
                }
                .frame(height: 44)
            }
            .frame(maxWidth: .infinity)
            .contextMenu {
                Button { browserVM.newTab() } label: {
                    Label("New Tab", systemImage: "plus.square.on.square")
                }
                Button { browserVM.newTab(incognito: true) } label: {
                    Label("New Private Tab", systemImage: "eyeglasses")
                }
                Button { browserVM.showHomeScreen() } label: {
                    Label("Open Home Screen", systemImage: "house")
                }
                Divider()
                Button(role: .destructive) {
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    browserVM.closeAllTabs(incognito: browserVM.activeTabIsIncognito)
                } label: {
                    Label(browserVM.activeTabIsIncognito ? "Close All Private Tabs" : "Close All Tabs",
                          systemImage: "trash")
                }
            }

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

    /// Long-press on Back / Forward: jump straight to an earlier or later page.
    @ViewBuilder
    private func historyMenu(forward: Bool) -> some View {
        let items = browserVM.historyItems(forward: forward)
        if items.isEmpty {
            Text(forward ? "No pages ahead" : "No earlier pages")
        } else {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    browserVM.go(to: item)
                } label: {
                    Label((item.title?.isEmpty == false ? item.title : item.url.host) ?? item.url.absoluteString,
                          systemImage: "clock")
                }
            }
        }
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

    /// Closes the sheet, then asks the app to open the Library tab where the Downloads folder lives.
    private func showInFolder() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            NotificationCenter.default.post(name: .showDownloadsFolder, object: nil)
        }
    }

    private var showInFolderBar: some View {
        Button(action: showInFolder) {
            Label("Show in Folder", systemImage: "folder.fill")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundColor(BrowserDesign.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(BrowserDesign.cardFill)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(BrowserDesign.cardStroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .padding(.top, 6)
        .background(Color.black)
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
        .safeAreaInset(edge: .bottom, spacing: 0) { showInFolderBar }
        .preferredColorScheme(.dark)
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
