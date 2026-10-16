//
//  BrowserSettingsView.swift
//  Grim
//
//  Settings for the in-app browser: ad blocker (pop-ups, redirects, click
//  ads), history, bookmarks (with folders + HTML import), cleaner, desktop
//  mode, JavaScript. Opened by long-pressing the Browser icon in the tab bar.
//  Styled with AppHeaderTheme to match the app's Settings screen.
//
//  Requires iOS 17+.
//

import SwiftUI
import WebKit
import UniformTypeIdentifiers
import QuickLook

// MARK: - Notification

extension Notification.Name {
    /// Posted by MainAppView when the Browser tab icon is long-pressed.
    static let openBrowserSettings = Notification.Name("openBrowserSettings")
}

// MARK: - Models

/// A bookmark (url != nil) or a folder (url == nil, holds children).
struct BookmarkNode: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: URL? = nil
    var children: [BookmarkNode] = []
    var date = Date()

    var isFolder: Bool { url == nil }
}

struct BookmarkFolderOption: Identifiable {
    let id: UUID
    let path: String
}

struct BrowserHistoryEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: URL
    var visitedAt = Date()
}

/// Old flat bookmark shape, only decoded to migrate saved data.
private struct LegacyBookmark: Codable {
    var title: String
    var url: URL
}

// MARK: - Bookmark tree helpers

extension Array where Element == BookmarkNode {
    func find(id: UUID) -> BookmarkNode? {
        for node in self {
            if node.id == id { return node }
            if node.isFolder, let hit = node.children.find(id: id) { return hit }
        }
        return nil
    }

    @discardableResult
    mutating func mutate(id: UUID, _ body: (inout BookmarkNode) -> Void) -> Bool {
        for i in indices {
            if self[i].id == id { body(&self[i]); return true }
            if self[i].isFolder, self[i].children.mutate(id: id, body) { return true }
        }
        return false
    }

    mutating func extract(id: UUID) -> BookmarkNode? {
        if let i = firstIndex(where: { $0.id == id }) { return remove(at: i) }
        for i in indices where self[i].isFolder {
            if let hit = self[i].children.extract(id: id) { return hit }
        }
        return nil
    }

    func containsURL(_ url: URL) -> Bool {
        contains { $0.url == url || ($0.isFolder && $0.children.containsURL(url)) }
    }

    mutating func removeURL(_ url: URL) {
        removeAll { $0.url == url }
        for i in indices where self[i].isFolder { self[i].children.removeURL(url) }
    }

    var urlCount: Int { reduce(0) { $0 + ($1.isFolder ? $1.children.urlCount : 1) } }
    var folderCount: Int { reduce(0) { $0 + ($1.isFolder ? 1 + $1.children.folderCount : 0) } }
}

// MARK: - Store

final class BrowserSettingsStore: ObservableObject {
    static let shared = BrowserSettingsStore()

    private let defaults = UserDefaults.standard
    private let maxHistory = 500

    @Published var adBlockEnabled: Bool { didSet { defaults.set(adBlockEnabled, forKey: "bs.adBlock") } }
    @Published var blockRedirects: Bool { didSet { defaults.set(blockRedirects, forKey: "bs.blockRedirects") } }
    @Published var desktopMode: Bool { didSet { defaults.set(desktopMode, forKey: "bs.desktop") } }
    @Published var javaScriptEnabled: Bool { didSet { defaults.set(javaScriptEnabled, forKey: "bs.js") } }
    @Published var saveHistory: Bool { didSet { defaults.set(saveHistory, forKey: "bs.saveHistory") } }
    @Published var extensionEnabled: Bool { didSet { defaults.set(extensionEnabled, forKey: "bs.extension") } }
    @Published var hideInspector: Bool { didSet { defaults.set(hideInspector, forKey: "bs.hideInspector") } }
    @Published var webKitFirstDownloads: Bool { didSet { defaults.set(webKitFirstDownloads, forKey: "bs.webkitFirst") } }
    @Published var history: [BrowserHistoryEntry] { didSet { save(history, key: "bs.history") } }
    @Published var bookmarks: [BookmarkNode] { didSet { save(bookmarks, key: "bs.bookmarkTree") } }

    private init() {
        let d = UserDefaults.standard
        adBlockEnabled = d.object(forKey: "bs.adBlock") as? Bool ?? true
        blockRedirects = d.object(forKey: "bs.blockRedirects") as? Bool ?? true
        desktopMode = d.object(forKey: "bs.desktop") as? Bool ?? false
        javaScriptEnabled = d.object(forKey: "bs.js") as? Bool ?? true
        saveHistory = d.object(forKey: "bs.saveHistory") as? Bool ?? true
        hideInspector = d.object(forKey: "bs.hideInspector") as? Bool ?? false
        webKitFirstDownloads = d.object(forKey: "bs.webkitFirst") as? Bool ?? false
        extensionEnabled = d.object(forKey: "bs.extension") as? Bool ?? false
        history = Self.load(key: "bs.history")

        var tree: [BookmarkNode] = Self.load(key: "bs.bookmarkTree")
        if tree.isEmpty, d.data(forKey: "bs.bookmarkTree") == nil {
            let legacy: [LegacyBookmark] = Self.load(key: "bs.bookmarks")
            tree = legacy.map { BookmarkNode(title: $0.title, url: $0.url) }
        }
        bookmarks = tree
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(key: String) -> [T] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let items = try? JSONDecoder().decode([T].self, from: data) else { return [] }
        return items
    }

    // MARK: History

    func recordVisit(url: URL?, title: String?) {
        guard saveHistory, let url, url.scheme?.hasPrefix("http") == true else { return }
        if history.first?.url == url { return }
        let name = (title?.isEmpty == false ? title! : url.host) ?? url.absoluteString
        history.insert(BrowserHistoryEntry(title: name, url: url), at: 0)
        if history.count > maxHistory { history.removeLast(history.count - maxHistory) }
    }

    func clearHistory() { history.removeAll() }

    // MARK: Bookmarks

    func node(id: UUID) -> BookmarkNode? { bookmarks.find(id: id) }

    func isBookmarked(_ url: URL?) -> Bool {
        guard let url else { return false }
        return bookmarks.containsURL(url)
    }

    func toggleBookmark(url: URL, title: String?) {
        if bookmarks.containsURL(url) {
            bookmarks.removeURL(url)
        } else {
            let name = (title?.isEmpty == false ? title! : url.host) ?? url.absoluteString
            add(BookmarkNode(title: name, url: url), to: nil)
        }
    }

    func add(_ node: BookmarkNode, to folderID: UUID?) {
        if let folderID {
            bookmarks.mutate(id: folderID) { $0.children.insert(node, at: 0) }
        } else {
            bookmarks.insert(node, at: 0)
        }
    }

    func remove(id: UUID) { _ = bookmarks.extract(id: id) }

    func rename(id: UUID, to title: String) {
        bookmarks.mutate(id: id) { $0.title = title }
    }

    func move(id: UUID, to folderID: UUID?) {
        guard id != folderID, let node = bookmarks.find(id: id) else { return }
        // A folder can't be moved into itself or one of its own subfolders.
        if node.isFolder, let folderID, node.children.find(id: folderID) != nil { return }
        guard let moved = bookmarks.extract(id: id) else { return }
        add(moved, to: folderID)
    }

    /// Every folder as a "A / B" path, optionally leaving out one folder's subtree.
    func folderOptions(excluding excluded: UUID?) -> [BookmarkFolderOption] {
        var out: [BookmarkFolderOption] = []
        func walk(_ nodes: [BookmarkNode], prefix: String) {
            for n in nodes where n.isFolder && n.id != excluded {
                let path = prefix.isEmpty ? n.title : "\(prefix) / \(n.title)"
                out.append(BookmarkFolderOption(id: n.id, path: path))
                walk(n.children, prefix: path)
            }
        }
        walk(bookmarks, prefix: "")
        return out
    }

    @discardableResult
    func importBookmarks(_ nodes: [BookmarkNode]) -> (bookmarks: Int, folders: Int) {
        guard !nodes.isEmpty else { return (0, 0) }
        bookmarks.insert(BookmarkNode(title: "Imported Bookmarks", children: nodes), at: 0)
        return (nodes.urlCount, nodes.folderCount)
    }
}

// MARK: - Bookmark HTML import (Netscape format: Safari, Chrome, Firefox, Edge)

enum BookmarkHTMLParser {
    private struct Frame {
        var name: String?
        var children: [BookmarkNode] = []
    }

    static func parse(_ html: String) -> [BookmarkNode] {
        let pattern = #"<DL[^>]*>|</DL\s*>|<H3[^>]*>(.*?)</H3\s*>|<A\s[^>]*?HREF\s*=\s*["']([^"']*)["'][^>]*>(.*?)</A\s*>"#
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }

        var stack = [Frame(name: nil)]
        var pendingFolder: String?

        func pop() {
            guard stack.count > 1 else { return }
            let frame = stack.removeLast()
            if let name = frame.name {
                stack[stack.count - 1].children.append(BookmarkNode(title: name, children: frame.children))
            } else {
                // An unnamed <DL> (e.g. the root list) is transparent.
                stack[stack.count - 1].children.append(contentsOf: frame.children)
            }
        }

        let ns = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range).lowercased()
            if token.hasPrefix("</dl") {
                pop()
            } else if token.hasPrefix("<dl") {
                stack.append(Frame(name: pendingFolder))
                pendingFolder = nil
            } else if token.hasPrefix("<h3") {
                let name = clean(ns.substring(with: match.range(at: 1)))
                pendingFolder = name.isEmpty ? "Untitled Folder" : name
            } else if token.hasPrefix("<a") {
                let href = decode(ns.substring(with: match.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
                guard let url = URL(string: href), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
                var title = clean(ns.substring(with: match.range(at: 3)))
                if title.isEmpty { title = url.host ?? href }
                stack[stack.count - 1].children.append(BookmarkNode(title: title, url: url))
            }
        }
        while stack.count > 1 { pop() }
        return stack[0].children
    }

    private static func clean(_ raw: String) -> String {
        let stripped = raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decode(stripped).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

// MARK: - Ad Blocker

/// Compiles a WKContentRuleList (network blocks for common ad/tracker
/// hosts + cosmetic hiding of common ad containers) and attaches it to
/// the web view's content controller.
@MainActor
enum AdBlocker {
    private static let identifier = "RSAdBlockRules"
    private static var cached: WKContentRuleList?

    nonisolated static let blockedDomains: [String] = [
        "onclickads.net", "clickadu.com", "hilltopads.net", "adcash.com",
        "popcash.net", "monetag.com", "a-ads.com", "ad-maven.com",
        "admaven.com", "tsyndicate.com", "realsrv.com", "exdynsrv.com",
        "effectivegatecpm.com", "highperformanceformat.com",
        "profitablecpmrate.com", "pushails.com", "richpush.co",
        "clickaine.com", "adspyglass.com", "bidvertiser.com", "evadav.com",
        "zeroredirect1.com", "onclkds.com", "yllix.com",
        "doubleclick.net", "googlesyndication.com", "googleadservices.com",
        "adservice.google.com", "2mdn.net", "adnxs.com", "taboola.com",
        "outbrain.com", "criteo.com", "criteo.net", "pubmatic.com",
        "rubiconproject.com", "openx.net", "amazon-adsystem.com",
        "moatads.com", "scorecardresearch.com", "popads.net",
        "propellerads.com", "exoclick.com", "adsterra.com", "juicyads.com",
        "trafficjunky.com", "mgid.com", "revcontent.com", "smartadserver.com",
        "adform.net", "yieldmo.com", "google-analytics.com",
        "googletagmanager.com", "hotjar.com", "adcolony.com", "unityads.unity3d.com"
    ]

    private static let hiddenSelectors = [
        ".adsbygoogle", "ins.adsbygoogle", "[id^='google_ads']",
        "[id^='div-gpt-ad']", ".ad-banner", ".ad-container", ".ad-slot",
        ".advert", ".advertisement", "[class*='sponsored-']"
    ]

    private static func rulesJSON() -> String {
        var rules: [[String: Any]] = blockedDomains.map { domain in
            let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
            return [
                "trigger": ["url-filter": "^https?://([^/]+\\.)?\(escaped)[/:]"],
                "action": ["type": "block"]
            ]
        }
        rules.append([
            "trigger": ["url-filter": ".*"],
            "action": ["type": "css-display-none", "selector": hiddenSelectors.joined(separator: ", ")]
        ])
        let data = (try? JSONSerialization.data(withJSONObject: rules)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private static func ruleList() async -> WKContentRuleList? {
        if let cached { return cached }
        let list = try? await WKContentRuleListStore.default()
            .compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rulesJSON())
        cached = list
        return list
    }

    nonisolated static func isAdHost(_ host: String?) -> Bool {
        guard let h = host?.lowercased(), !h.isEmpty else { return false }
        return blockedDomains.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    /// Rough "same site" key: last two host labels (example.com).
    nonisolated static func siteKey(_ host: String?) -> String {
        let parts = (host ?? "").lowercased().split(separator: ".")
        return parts.suffix(2).joined(separator: ".")
    }

    /// Injected at document start in every frame: kills window.open pop-ups,
    /// programmatic <a target=_blank>.click() pop-unders, links to ad hosts,
    /// and transparent full-screen overlays that hijack the first click.
    private static func guardScript() -> String {
        let domains = (try? JSONSerialization.data(withJSONObject: blockedDomains))
            .map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return #"""
        (function () {
          if (window.__rsGuard) return; window.__rsGuard = true;
          var ADS = __DOMAINS__;
          function isAd(u) {
            try { var h = new URL(u, location.href).hostname.toLowerCase();
              return ADS.some(function (d) { return h === d || h.endsWith('.' + d); });
            } catch (e) { return false; }
          }
          var realOpen = window.open;
          window.open = function (u) {
            try { if (u && /^(blob|data):/i.test(String(u))) return realOpen.apply(window, arguments); } catch (e) {}
            return null;
          };
          var realClick = HTMLAnchorElement.prototype.click;
          HTMLAnchorElement.prototype.click = function () {
            // <a download href=blob:...> (often with target=_blank) is a file save, not a pop-under.
            if (this.hasAttribute('download') || /^(blob|data):/i.test(this.href)) {
              if (this.target === '_blank') this.removeAttribute('target');
              return realClick.apply(this, arguments);
            }
            if (this.target === '_blank' || isAd(this.href)) return;
            return realClick.apply(this, arguments);
          };
          function isOverlay(el) {
            if (!el || el.nodeType !== 1 || el === document.body || el === document.documentElement) return false;
            var cs = getComputedStyle(el);
            if (cs.position !== 'fixed' && cs.position !== 'absolute') return false;
            var r = el.getBoundingClientRect();
            if (r.width < innerWidth * 0.8 || r.height < innerHeight * 0.8) return false;
            if ((el.innerText || '').trim().length > 0) return false;
            if (el.querySelector('video,img,canvas,input,button,a,iframe')) return false;
            return true;
          }
          function block(e) {
            var t = e.target;
            var a = t && t.closest ? t.closest('a[href]') : null;
            if (a && !a.hasAttribute('download') && (isAd(a.href) || (a.target === '_blank' && !a.isConnected))) {
              e.preventDefault(); e.stopImmediatePropagation(); return;
            }
            if (isOverlay(t)) {
              e.preventDefault(); e.stopImmediatePropagation();
              try { t.remove(); } catch (x) {}
            }
          }
          ['click', 'auxclick', 'mousedown', 'touchend'].forEach(function (n) {
            document.addEventListener(n, block, true);
          });
        })();
        """#.replacingOccurrences(of: "__DOMAINS__", with: domains)
    }

    /// Pages often call URL.revokeObjectURL right after a.click(); WKDownload fetches the
    /// blob asynchronously and then finds it gone. Keep blob URLs alive for a minute.
    /// Installed even when the ad blocker is off.
    private static let blobKeepAliveScript = #"""
    (function () {
      if (window.__rsBlobKeep) return; window.__rsBlobKeep = true;
      var real = URL.revokeObjectURL.bind(URL);
      URL.revokeObjectURL = function (u) { setTimeout(function () { try { real(u); } catch (e) {} }, 60000); };
    })();
    """#

    static func apply(to controller: WKUserContentController, enabled: Bool) async {
        controller.removeAllContentRuleLists()
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: blobKeepAliveScript,
                                              injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false))
        guard enabled else { return }
        controller.addUserScript(WKUserScript(source: guardScript(),
                                              injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false))
        if let list = await ruleList() { controller.add(list) }
    }
}

// MARK: - Cleaner

enum BrowserCleaner {
    struct Options {
        var cache = true
        var cookies = false
        var siteData = true
        var history = false
    }

    @MainActor
    static func clean(_ options: Options) async {
        var types = Set<String>()
        if options.cache {
            types.insert(WKWebsiteDataTypeDiskCache)
            types.insert(WKWebsiteDataTypeMemoryCache)
            types.insert(WKWebsiteDataTypeOfflineWebApplicationCache)
        }
        if options.cookies { types.insert(WKWebsiteDataTypeCookies) }
        if options.siteData {
            types.insert(WKWebsiteDataTypeLocalStorage)
            types.insert(WKWebsiteDataTypeSessionStorage)
            types.insert(WKWebsiteDataTypeIndexedDBDatabases)
            types.insert(WKWebsiteDataTypeWebSQLDatabases)
            types.insert(WKWebsiteDataTypeServiceWorkerRegistrations)
        }
        if !types.isEmpty {
            await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
        }
        if options.cookies {
            // The download interceptor copies cookies into URLSession's
            // shared storage, so wipe that copy too.
            HTTPCookieStorage.shared.cookies?.forEach { HTTPCookieStorage.shared.deleteCookie($0) }
        }
        if options.history { BrowserSettingsStore.shared.clearHistory() }
        // Saved tab state holds scroll, history and typed form data.
        if options.siteData || options.cookies { BrowserTabStore.clearStates() }
        // Forget which hosts were switched to WebKit-only downloads.
        if options.siteData { WebKitOnlyHosts.clear() }
    }
}

// MARK: - Theme

/// Visual tokens lifted from the app's Settings screen.
private enum BS {
    static let link = Color(red: 0.30, green: 0.52, blue: 0.98)
    static let purple = Color(red: 0.62, green: 0.50, blue: 0.97)
    static let red = Color(red: 0.90, green: 0.33, blue: 0.31)
    static let toggleTint = Color(red: 0.27, green: 0.45, blue: 0.90)
    static let cardFill = Color(red: 0.063, green: 0.063, blue: 0.075)
    static let cardStroke = Color.white.opacity(0.08)
    static let divider = Color.white.opacity(0.07)
    static let secondary = Color.white.opacity(0.5)
    static let tertiary = Color.white.opacity(0.3)
    static let radius: CGFloat = 22
}

private struct BSRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background(configuration.isPressed ? Color.white.opacity(0.06) : Color.clear)
    }
}

private struct BSCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BS.cardFill)
            .clipShape(RoundedRectangle(cornerRadius: BS.radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: BS.radius, style: .continuous)
                    .stroke(BS.cardStroke, lineWidth: 1)
            )
    }
}

private struct BSDivider: View {
    var body: some View {
        Rectangle().fill(BS.divider).frame(height: 1).padding(.leading, 14)
    }
}

private struct BSSection<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .tracking(1.2)
                .foregroundColor(BS.secondary)
                .padding(.horizontal, 4)
            BSCard { content }
            if let footer {
                Text(footer)
                    .font(.system(size: 12))
                    .foregroundColor(BS.tertiary)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// Page scaffold: gradient wash, "Back" row, eyebrow + heavy rounded title.
private struct BSScreen<Trailing: View, Content: View>: View {
    let eyebrow: String
    let title: String
    let backLabel: String
    let backSymbol: String
    let onBack: () -> Void
    let trailing: Trailing
    let content: Content

    init(
        eyebrow: String,
        title: String,
        backLabel: String = "Back",
        backSymbol: String = "chevron.left",
        onBack: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.eyebrow = eyebrow
        self.title = title
        self.backLabel = backLabel
        self.backSymbol = backSymbol
        self.onBack = onBack
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        ZStack {
            AppHeaderTheme.backgroundView()

            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    HStack {
                        Button(action: onBack) {
                            HStack(spacing: 6) {
                                Image(systemName: backSymbol)
                                    .font(.system(size: 19, weight: .semibold))
                                Text(backLabel)
                                    .font(.system(size: 19))
                            }
                            .foregroundColor(BS.link)
                        }
                        Spacer()
                        HStack(spacing: 20) { trailing }
                            .font(.system(size: 18, weight: .semibold))
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        AppHeaderTheme.eyebrowText(eyebrow)
                        Text(title)
                            .font(AppHeaderTheme.largeTitleFont)
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }

                    content
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }
}

extension BSScreen where Trailing == EmptyView {
    fileprivate init(
        eyebrow: String,
        title: String,
        backLabel: String = "Back",
        backSymbol: String = "chevron.left",
        onBack: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.init(eyebrow: eyebrow, title: title, backLabel: backLabel, backSymbol: backSymbol,
                  onBack: onBack, trailing: { EmptyView() }, content: content)
    }
}

// MARK: - Rows

private struct BSIconTile: View {
    let symbol: String
    var color: Color = BS.link
    var side: CGFloat = 42

    var body: some View {
        RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)
            .fill(color.opacity(0.18))
            .frame(width: side, height: side)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: side * 0.46, weight: .semibold))
                    .foregroundColor(color)
            )
    }
}

/// Letter tile standing in for a favicon.
private struct BSLetterTile: View {
    let url: URL?
    var side: CGFloat = 38

    private var letter: String {
        let host = (url?.host ?? "•").replacingOccurrences(of: "www.", with: "")
        return String(host.first ?? "•").uppercased()
    }

    var body: some View {
        RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)
            .fill(Color.white.opacity(0.06))
            .frame(width: side, height: side)
            .overlay(
                Text(letter)
                    .font(.system(size: side * 0.45, weight: .bold, design: .rounded))
                    .foregroundStyle(
                        LinearGradient(colors: AppHeaderTheme.eyebrowGradient,
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
            )
    }
}

private struct BSToggleRow: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool
    var isDisabled = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 17))
                    .foregroundColor(.white)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundColor(BS.secondary)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(BS.toggleTint)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .opacity(isDisabled ? 0.4 : 1)
        .disabled(isDisabled)
    }
}

private struct BSNavRow: View {
    let symbol: String
    var color: Color = BS.link
    let title: String
    let subtitle: String
    var showsChevron = true

    var body: some View {
        HStack(spacing: 14) {
            BSIconTile(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundColor(.white)
                Text(subtitle)
                    .font(.system(size: 14))
                    .foregroundColor(BS.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(BS.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BSActionRow: View {
    let title: String
    var color: Color = BS.link
    var isDisabled = false
    var trailing: AnyView? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 17))
                    .foregroundColor(color)
                Spacer()
                if let trailing { trailing }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(BSRowButtonStyle())
        .opacity(isDisabled ? 0.4 : 1)
        .disabled(isDisabled)
    }
}

private struct BSEmpty: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(spacing: 12) {
            BSIconTile(symbol: symbol, side: 64)
            Text(text)
                .font(.subheadline)
                .foregroundColor(BS.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }
}

// MARK: - Bookmark import (file picker + result alert)

private struct BookmarkImportModifier: ViewModifier {
    @Binding var isPresented: Bool
    @State private var message: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isPresented, allowedContentTypes: [.html, .plainText]) { result in
                handle(result)
            }
            .alert("Import Bookmarks", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
    }

    private func handle(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            message = error.localizedDescription
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                message = "Couldn't read that file."
                return
            }
            let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            let nodes = BookmarkHTMLParser.parse(html)
            if nodes.urlCount == 0 {
                message = "No bookmarks were found in that file."
            } else {
                let r = BrowserSettingsStore.shared.importBookmarks(nodes)
                let folderText = r.folders == 1 ? "1 folder" : "\(r.folders) folders"
                message = "Imported \(r.bookmarks) bookmark\(r.bookmarks == 1 ? "" : "s") in \(folderText) into \"Imported Bookmarks\"."
            }
        }
    }
}

private extension View {
    func bookmarkImporter(isPresented: Binding<Bool>) -> some View {
        modifier(BookmarkImportModifier(isPresented: isPresented))
    }
}

// MARK: - Settings View

struct BrowserSettingsView: View {
    @ObservedObject var viewModel: BrowserViewModel
    @ObservedObject private var store = BrowserSettingsStore.shared
    @Binding var isPresented: Bool

    @ObservedObject private var bridge = ExtensionBridge.shared
    @State private var options = BrowserCleaner.Options()
    @State private var confirmClean = false
    @State private var isCleaning = false
    @State private var cleanedFlash = false
    @State private var showImport = false

    private var nothingToClean: Bool {
        !(options.cache || options.cookies || options.siteData || options.history)
    }

    var body: some View {
        NavigationStack {
            BSScreen(
                eyebrow: "SETTINGS · PRIVACY",
                title: "Browser",
                backLabel: "Done",
                backSymbol: "chevron.down",
                onBack: { isPresented = false }
            ) {
                privacySection
                browsingSection
                extensionSection
                librarySection
                currentPageSection
                cleanerSection
            }
            .confirmationDialog("Clean selected browser data?", isPresented: $confirmClean, titleVisibility: .visible) {
                Button("Clean", role: .destructive) { runClean() }
                Button("Cancel", role: .cancel) {}
            }
            .bookmarkImporter(isPresented: $showImport)
        }
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
    }

    // MARK: Sections

    private var privacySection: some View {
        BSSection(title: "Privacy", footer: "The page reloads when you change these.") {
            BSToggleRow(title: "Ad Blocker", detail: "Blocks ads and trackers", isOn: $store.adBlockEnabled)
            BSDivider()
            BSToggleRow(
                title: "Block Pop-ups & Redirects",
                detail: "Also stops click-hijacking overlays",
                isOn: $store.blockRedirects,
                isDisabled: !store.adBlockEnabled
            )
        }
    }

    private var browsingSection: some View {
        BSSection(title: "Browsing") {
            BSToggleRow(title: "Request Desktop Site", isOn: $store.desktopMode)
            BSDivider()
            BSToggleRow(title: "JavaScript", isOn: $store.javaScriptEnabled)
            BSDivider()
            BSToggleRow(title: "Save History", isOn: $store.saveHistory)
            BSDivider()
            BSToggleRow(
                title: "Hide Inspector",
                detail: "Hides the floating DevTools button and turns inspection off",
                isOn: $store.hideInspector
            )
            BSDivider()
            BSToggleRow(
                title: "Compatible Downloads",
                detail: "Use the browser's own download. Fixes blocked links, but no 4-part speedup",
                isOn: $store.webKitFirstDownloads
            )
        }
    }

    private var extensionSection: some View {
        BSSection(title: "Extension", footer: "Receive pages sent from the \"Send to RS Infinity\" Chrome extension. Links open in a new tab.") {
            BSToggleRow(title: "RS Extension", detail: "Accept pages from your computer", isOn: $store.extensionEnabled)
            BSDivider()
            NavigationLink {
                ExtensionSetupView()
            } label: {
                BSNavRow(symbol: "puzzlepiece.extension.fill", color: BS.purple, title: "Extension Setup",
                         subtitle: store.extensionEnabled ? bridge.summary : "Off · pair your browser")
            }
            .buttonStyle(BSRowButtonStyle())
        }
    }

    private var librarySection: some View {
        let pages = store.history.count
        let marks = store.bookmarks.urlCount
        let folders = store.bookmarks.folderCount
        return BSSection(title: "Library") {
            NavigationLink {
                BrowserHistoryPage(onOpen: open)
            } label: {
                BSNavRow(symbol: "clock.fill", title: "History",
                         subtitle: pages == 1 ? "1 page" : "\(pages) pages")
            }
            .buttonStyle(BSRowButtonStyle())

            BSDivider()

            NavigationLink {
                BrowserBookmarksPage(folderID: nil, onOpen: open)
            } label: {
                BSNavRow(symbol: "bookmark.fill", color: BS.purple, title: "Bookmarks",
                         subtitle: "\(marks) bookmark\(marks == 1 ? "" : "s") · \(folders) folder\(folders == 1 ? "" : "s")")
            }
            .buttonStyle(BSRowButtonStyle())

            BSDivider()

            NavigationLink {
                BrowserDownloadsPage(engine: viewModel.engine)
            } label: {
                let count = BlobStore.shared.listFiles().count
                BSNavRow(symbol: "arrow.down.circle.fill", color: Color(red: 0.42, green: 0.85, blue: 0.55),
                         title: "Downloads", subtitle: count == 1 ? "1 file" : "\(count) files")
            }
            .buttonStyle(BSRowButtonStyle())

            BSDivider()

            Button { showImport = true } label: {
                BSNavRow(symbol: "square.and.arrow.down.fill", title: "Import Bookmarks",
                         subtitle: "HTML file · folders supported")
            }
            .buttonStyle(BSRowButtonStyle())
        }
    }

    private var currentPageSection: some View {
        let url = viewModel.currentURL
        let saved = store.isBookmarked(url)
        let pageTitle = viewModel.webView?.title.flatMap { $0.isEmpty ? nil : $0 } ?? url?.host ?? "No page loaded"
        return BSSection(title: "Current Page") {
            HStack(spacing: 12) {
                BSLetterTile(url: url)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pageTitle)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(url?.absoluteString ?? "—")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(BS.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            BSDivider()

            BSActionRow(
                title: saved ? "Remove Bookmark" : "Add Bookmark",
                color: saved ? BS.red : BS.link,
                isDisabled: url == nil
            ) {
                if let url { store.toggleBookmark(url: url, title: viewModel.webView?.title) }
            }

            BSDivider()

            BSActionRow(title: "New Tab") {
                viewModel.newTab()
                isPresented = false
            }
        }
    }

    private var cleanerSection: some View {
        BSSection(title: "Cleaner", footer: "Cleaning cookies signs you out of websites.") {
            BSToggleRow(title: "Cache", isOn: $options.cache)
            BSDivider()
            BSToggleRow(title: "Cookies", isOn: $options.cookies)
            BSDivider()
            BSToggleRow(title: "Site Data", detail: "Local storage and databases", isOn: $options.siteData)
            BSDivider()
            BSToggleRow(title: "History", isOn: $options.history)
            BSDivider()
            BSActionRow(
                title: "Clean Now",
                color: BS.red,
                isDisabled: isCleaning || nothingToClean,
                trailing: AnyView(cleanerStatus)
            ) {
                confirmClean = true
            }
        }
    }

    @ViewBuilder private var cleanerStatus: some View {
        if isCleaning {
            ProgressView().tint(.white)
        } else if cleanedFlash {
            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        }
    }

    // MARK: Actions

    private func open(_ url: URL) {
        viewModel.open(url)
        isPresented = false
    }

    private func runClean() {
        isCleaning = true
        Task {
            await BrowserCleaner.clean(options)
            isCleaning = false
            cleanedFlash = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            cleanedFlash = false
        }
    }
}

// MARK: - History Page

private struct BrowserHistoryPage: View {
    let onOpen: (URL) -> Void

    @ObservedObject private var store = BrowserSettingsStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var confirmClear = false

    private struct Group: Identifiable {
        let id: Date
        let title: String
        let items: [BrowserHistoryEntry]
    }

    private var groups: [Group] {
        let filtered = query.isEmpty ? store.history : store.history.filter {
            $0.title.localizedCaseInsensitiveContains(query) ||
            $0.url.absoluteString.localizedCaseInsensitiveContains(query)
        }
        let cal = Calendar.current
        let byDay = Dictionary(grouping: filtered) { cal.startOfDay(for: $0.visitedAt) }
        return byDay.keys.sorted(by: >).map { day in
            let title: String
            if cal.isDateInToday(day) { title = "Today" }
            else if cal.isDateInYesterday(day) { title = "Yesterday" }
            else { title = day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) }
            return Group(id: day, title: title, items: byDay[day] ?? [])
        }
    }

    var body: some View {
        BSScreen(
            eyebrow: "BROWSER · HISTORY",
            title: "History",
            onBack: { dismiss() },
            trailing: {
                if !store.history.isEmpty {
                    Button("Clear") { confirmClear = true }
                        .font(.system(size: 17))
                        .foregroundColor(BS.red)
                }
            },
            content: {
                searchField

                if groups.isEmpty {
                    BSEmpty(symbol: "clock.fill", text: query.isEmpty ? "No history yet" : "No results")
                } else {
                    ForEach(groups) { group in
                        BSSection(title: group.title) {
                            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, entry in
                                if index > 0 { BSDivider() }
                                row(entry)
                            }
                        }
                    }
                }
            }
        )
        .confirmationDialog("Clear all browsing history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { store.clearHistory() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(BS.tertiary)
            TextField("", text: $query, prompt: Text("Search history").foregroundColor(BS.tertiary))
                .foregroundColor(.white)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(BS.tertiary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(BS.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
    }

    private func row(_ entry: BrowserHistoryEntry) -> some View {
        HStack(spacing: 0) {
            Button { onOpen(entry.url) } label: {
                HStack(spacing: 12) {
                    BSLetterTile(url: entry.url)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(entry.url.host ?? entry.url.absoluteString)
                            .font(.system(size: 12))
                            .foregroundColor(BS.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 14)
                .padding(.vertical, 10)
            }
            .buttonStyle(BSRowButtonStyle())

            Button {
                store.history.removeAll { $0.id == entry.id }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(BS.tertiary)
                    .frame(width: 44, height: 44)
            }
        }
    }
}

// MARK: - Bookmarks Page (recursive: one page per folder)

struct BrowserBookmarksPage: View {
    let folderID: UUID?
    let onOpen: (URL) -> Void

    init(folderID: UUID?, onOpen: @escaping (URL) -> Void) {
        self.folderID = folderID
        self.onOpen = onOpen
    }

    @ObservedObject private var store = BrowserSettingsStore.shared
    @Environment(\.dismiss) private var dismiss

    private enum FolderPrompt { case new, rename(UUID) }

    @State private var showImport = false
    @State private var showPrompt = false
    @State private var promptKind: FolderPrompt = .new
    @State private var promptText = ""
    @State private var showDeleteConfirm = false
    @State private var deleteTarget: BookmarkNode?

    private var title: String {
        folderID.flatMap { store.node(id: $0)?.title } ?? "Bookmarks"
    }

    /// Folders first, then bookmarks; stored order kept within each group.
    private var nodes: [BookmarkNode] {
        let raw = folderID.map { store.node(id: $0)?.children ?? [] } ?? store.bookmarks
        return raw.filter { $0.isFolder } + raw.filter { !$0.isFolder }
    }

    var body: some View {
        BSScreen(
            eyebrow: folderID == nil ? "BROWSER · BOOKMARKS" : "BOOKMARKS · FOLDER",
            title: title,
            onBack: { dismiss() },
            trailing: {
                Button { showImport = true } label: { Image(systemName: "square.and.arrow.down") }
                Button { startNewFolder() } label: { Image(systemName: "folder.badge.plus") }
            },
            content: {
                if nodes.isEmpty {
                    BSEmpty(symbol: folderID == nil ? "bookmark.fill" : "folder.fill",
                            text: folderID == nil ? "No bookmarks yet" : "This folder is empty")
                } else {
                    BSCard {
                        ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                            if index > 0 { BSDivider() }
                            if node.isFolder { folderRow(node) } else { bookmarkRow(node) }
                        }
                    }
                }
            }
        )
        .bookmarkImporter(isPresented: $showImport)
        .alert(promptTitle, isPresented: $showPrompt) {
            TextField("Folder name", text: $promptText)
            Button("Save") { commitPrompt() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete \"\(deleteTarget?.title ?? "folder")\" and everything in it?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete Folder", role: .destructive) {
                if let target = deleteTarget { store.remove(id: target.id) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Rows

    private func folderRow(_ node: BookmarkNode) -> some View {
        let marks = node.children.urlCount
        return NavigationLink {
            BrowserBookmarksPage(folderID: node.id, onOpen: onOpen)
        } label: {
            BSNavRow(symbol: "folder.fill", color: BS.purple, title: node.title,
                     subtitle: "\(marks) bookmark\(marks == 1 ? "" : "s")")
        }
        .buttonStyle(BSRowButtonStyle())
        .contextMenu {
            Button { startRename(node) } label: { Label("Rename", systemImage: "pencil") }
            moveMenu(for: node)
            Button(role: .destructive) {
                deleteTarget = node
                if node.children.isEmpty { store.remove(id: node.id) } else { showDeleteConfirm = true }
            } label: { Label("Delete Folder", systemImage: "trash") }
        }
    }

    private func bookmarkRow(_ node: BookmarkNode) -> some View {
        Button {
            if let url = node.url { onOpen(url) }
        } label: {
            HStack(spacing: 12) {
                BSLetterTile(url: node.url)
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.title)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(node.url?.host ?? "")
                        .font(.system(size: 12))
                        .foregroundColor(BS.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(BSRowButtonStyle())
        .contextMenu {
            moveMenu(for: node)
            if let url = node.url {
                Button { UIPasteboard.general.string = url.absoluteString } label: {
                    Label("Copy Link", systemImage: "doc.on.doc")
                }
            }
            Button(role: .destructive) { store.remove(id: node.id) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    @ViewBuilder private func moveMenu(for node: BookmarkNode) -> some View {
        let options = store.folderOptions(excluding: node.isFolder ? node.id : nil)
            .filter { $0.id != folderID }
        if folderID != nil || !options.isEmpty {
            Menu {
                if folderID != nil {
                    Button("Top Level") { store.move(id: node.id, to: nil) }
                }
                ForEach(options) { option in
                    Button(option.path) { store.move(id: node.id, to: option.id) }
                }
            } label: {
                Label("Move To…", systemImage: "folder")
            }
        }
    }

    // MARK: Folder prompt

    private var promptTitle: String {
        if case .rename = promptKind { return "Rename Folder" }
        return "New Folder"
    }

    private func startNewFolder() {
        promptKind = .new
        promptText = ""
        showPrompt = true
    }

    private func startRename(_ node: BookmarkNode) {
        promptKind = .rename(node.id)
        promptText = node.title
        showPrompt = true
    }

    private func commitPrompt() {
        let name = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch promptKind {
        case .new:
            store.add(BookmarkNode(title: name), to: folderID)
        case .rename(let id):
            store.rename(id: id, to: name)
        }
    }
}


// MARK: - Downloads Page

/// Files saved by the browser (Documents/Downloads) plus anything still downloading.
private struct BrowserDownloadsPage: View {
    @ObservedObject var engine: MultipartDownloadEngine
    @Environment(\.dismiss) private var dismiss

    private struct FileItem: Identifiable {
        let url: URL
        let size: Int64
        let date: Date
        var id: URL { url }
    }

    @State private var files: [FileItem] = []
    @State private var preview: URL?
    @State private var deleteTarget: FileItem?
    @State private var confirmDeleteAll = false

    private var active: [MultipartDownload] { engine.downloads.filter { $0.state != .completed } }

    var body: some View {
        BSScreen(
            eyebrow: "BROWSER · DOWNLOADS",
            title: "Downloads",
            onBack: { dismiss() },
            trailing: {
                if !files.isEmpty {
                    Button("Delete All") { confirmDeleteAll = true }
                        .font(.system(size: 17))
                        .foregroundColor(BS.red)
                }
            },
            content: {
                if !active.isEmpty {
                    BSSection(title: "In Progress") {
                        ForEach(Array(active.enumerated()), id: \.element.id) { index, download in
                            if index > 0 { BSDivider() }
                            BSActiveDownloadRow(download: download, engine: engine, onChange: reload)
                        }
                    }
                }

                if files.isEmpty && active.isEmpty {
                    BSEmpty(symbol: "arrow.down.circle.fill", text: "No downloads yet")
                } else if !files.isEmpty {
                    BSSection(title: "Files", footer: "Tap to preview. Press and hold for more.") {
                        ForEach(Array(files.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { BSDivider() }
                            fileRow(item)
                        }
                    }
                }
            }
        )
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .blobStoreDidAddFile)) { _ in reload() }
        .onChange(of: engine.downloads.count) { _, _ in reload() }
        .quickLookPreview($preview)
        .confirmationDialog(
            "Delete \"\(deleteTarget?.url.lastPathComponent ?? "file")\"?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete File", role: .destructive) {
                if let target = deleteTarget { BlobStore.shared.delete(target.url); reload() }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete all downloaded files?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) {
                files.forEach { BlobStore.shared.delete($0.url) }
                reload()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func fileRow(_ item: FileItem) -> some View {
        let category = DownloadCategory.infer(fromURL: item.url.lastPathComponent)
        return HStack(spacing: 0) {
            Button { preview = item.url } label: {
                HStack(spacing: 12) {
                    BSIconTile(symbol: category.icon, color: category.accent, side: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.url.lastPathComponent)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text("\(Format.size(Double(item.size))) · \(item.date.formatted(.relative(presentation: .named)))")
                            .font(.system(size: 12))
                            .foregroundColor(BS.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 14)
                .padding(.vertical, 10)
            }
            .buttonStyle(BSRowButtonStyle())

            ShareLink(item: item.url) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(BS.link)
                    .frame(width: 48, height: 48)
            }
        }
        .contextMenu {
            ShareLink(item: item.url) { Label("Share", systemImage: "square.and.arrow.up") }
            Button(role: .destructive) { deleteTarget = item } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func reload() {
        // Skip files that are still being written.
        let busy = Set(active.map { $0.destinationURL })
        files = BlobStore.shared.listFiles()
            .filter { !busy.contains($0) }
            .map { url in
                let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return FileItem(url: url, size: Int64(v?.fileSize ?? 0), date: v?.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.date > $1.date }
    }
}

private struct BSActiveDownloadRow: View {
    @ObservedObject var download: MultipartDownload
    let engine: MultipartDownloadEngine
    let onChange: () -> Void

    private var isPaused: Bool { download.state == .paused }
    private var canPause: Bool { (download.state == .downloading || download.state == .unsupportedFallback || isPaused) && !download.isLocal }

    private var status: String {
        let pct = Format.percent(download.progress)
        switch download.state {
        case .probing: return "Checking server…"
        case .downloading, .unsupportedFallback: return "\(pct) · \(Format.speed(download.currentSpeed)) · ETA \(Format.eta(download.etaSeconds))"
        case .paused: return "Paused · \(pct)"
        case .failed(let message): return message
        case .completed: return "Done"
        }
    }

    var body: some View {
        let category = DownloadCategory.infer(fromURL: download.suggestedFilename)
        HStack(spacing: 12) {
            BSIconTile(symbol: category.icon, color: category.accent, side: 38)
            VStack(alignment: .leading, spacing: 6) {
                Text(download.suggestedFilename)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if case .failed = download.state {
                    Text(status).font(.system(size: 12)).foregroundColor(BS.red).lineLimit(2)
                } else {
                    ProgressView(value: min(max(download.progress, 0), 1)).tint(BS.link)
                    Text(status).font(.system(size: 11, design: .monospaced)).foregroundColor(BS.secondary)
                }
            }
            Spacer(minLength: 0)

            if canPause {
                Button { engine.togglePause(download) } label: {
                    Image(systemName: isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(BS.link)
                        .frame(width: 36, height: 36)
                }
            }
            Button {
                engine.remove(download)
                BlobStore.shared.delete(download.destinationURL)   // partial file
                onChange()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(BS.tertiary)
                    .frame(width: 36, height: 36)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contextMenu {
            if ["http", "https"].contains(download.sourceURL.scheme?.lowercased() ?? "") {
                Button { UIPasteboard.general.string = download.sourceURL.absoluteString } label: {
                    Label("Copy Link", systemImage: "link")
                }
            }
        }
    }
}
