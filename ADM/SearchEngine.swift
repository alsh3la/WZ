//
//  SearchEngine.swift
//  Grim
//
//  Created by rs on 30/11/2026.
//


//
//  BrowserEnhancements.swift
//  Grim
//
//  Browser upgrades from the 2026-11-29 review, kept in one place:
//   • Search engine choice (+ suggestions off in private tabs)       → SearchEngine, BrowserExtras
//   • Friendly in-page error card with Retry                         → BrowserErrorPage
//   • Recently closed tabs                                           → BrowserExtras.recentlyClosed
//   • Reader View                                                    → ReaderArticle, ReaderModeScript, ReaderView
//   • Text size per site                                             → BrowserExtras.siteZoom
//   • Site info / security sheet (certificate, cookies, clear data)  → SiteInfoSheet
//   • Tab groups                                                     → BrowserExtras.tabGroups
//   • Find on Page match strip                                       → FindOnPageMatchStrip
//   • Download progress ring on the dock's "…" button                → DownloadProgressRing
//

import SwiftUI
import WebKit
import Security

// MARK: - Search engines

enum SearchEngine: String, CaseIterable, Identifiable, Codable {
    case google, duckDuckGo, brave, startpage, bing

    var id: String { rawValue }

    var name: String {
        switch self {
        case .google:     return "Google"
        case .duckDuckGo: return "DuckDuckGo"
        case .brave:      return "Brave Search"
        case .startpage:  return "Startpage"
        case .bing:       return "Bing"
        }
    }

    private var searchBase: (url: String, param: String) {
        switch self {
        case .google:     return ("https://www.google.com/search", "q")
        case .duckDuckGo: return ("https://duckduckgo.com/", "q")
        case .brave:      return ("https://search.brave.com/search", "q")
        case .startpage:  return ("https://www.startpage.com/sp/search", "query")
        case .bing:       return ("https://www.bing.com/search", "q")
        }
    }

    func searchURL(for query: String) -> URL? {
        var c = URLComponents(string: searchBase.url)
        c?.queryItems = [URLQueryItem(name: searchBase.param, value: query)]
        return c?.url
    }

    /// Endpoints that answer OpenSearch JSON: `["query", ["suggestion", ...]]`.
    /// Startpage has none, so it borrows DuckDuckGo's (no tracking).
    func suggestionsURL(for query: String) -> URL? {
        let (base, items): (String, [URLQueryItem])
        switch self {
        case .google:
            (base, items) = ("https://suggestqueries.google.com/complete/search",
                             [URLQueryItem(name: "client", value: "firefox"), URLQueryItem(name: "q", value: query)])
        case .duckDuckGo, .startpage:
            (base, items) = ("https://duckduckgo.com/ac/",
                             [URLQueryItem(name: "q", value: query), URLQueryItem(name: "type", value: "list")])
        case .brave:
            (base, items) = ("https://search.brave.com/api/suggest", [URLQueryItem(name: "q", value: query)])
        case .bing:
            (base, items) = ("https://api.bing.com/osjson.aspx", [URLQueryItem(name: "query", value: query)])
        }
        var c = URLComponents(string: base)
        c?.queryItems = items
        return c?.url
    }
}

// MARK: - Store

struct ClosedTab: Identifiable, Codable, Equatable {
    var id = UUID()
    var url: String
    var title: String
    var closedAt = Date()
}

struct TabGroup: Identifiable, Codable, Equatable, Hashable {
    var id = UUID()
    var name: String
    var colorIndex: Int

    static let palette: [Color] = [
        Color(red: 0.36, green: 0.82, blue: 0.98), Color(red: 0.98, green: 0.56, blue: 0.29),
        Color(red: 0.55, green: 0.85, blue: 0.42), Color(red: 0.85, green: 0.45, blue: 0.95),
        Color(red: 0.98, green: 0.38, blue: 0.45), Color(red: 0.98, green: 0.82, blue: 0.30),
    ]
    var color: Color { Self.palette[((colorIndex % Self.palette.count) + Self.palette.count) % Self.palette.count] }
}

/// Settings and small persisted state added by the upgrade. UserDefaults keys `bs.x.*`.
final class BrowserExtras: ObservableObject {
    static let shared = BrowserExtras()
    private let d = UserDefaults.standard

    @Published var searchEngine: SearchEngine { didSet { d.set(searchEngine.rawValue, forKey: "bs.x.engine") } }
    /// Off by default: what you type in a private tab isn't sent for suggestions.
    @Published var privateSuggestions: Bool { didSet { d.set(privateSuggestions, forKey: "bs.x.privateSuggest") } }
    /// Host (no "www.") → page zoom, 0.5 ... 2.0. Hosts at 100% aren't stored.
    @Published private(set) var siteZoom: [String: Double] { didSet { save(siteZoom, "bs.x.zoom") } }
    @Published var readerFontSize: Double { didSet { d.set(readerFontSize, forKey: "bs.x.readerFont") } }
    /// Normal tabs only, newest first, at most 10.
    @Published private(set) var recentlyClosed: [ClosedTab] { didSet { save(recentlyClosed, "bs.x.closed") } }
    @Published private(set) var tabGroups: [TabGroup] { didSet { save(tabGroups, "bs.x.groups") } }
    /// Tab id → group id.
    @Published private(set) var groupOfTab: [UUID: UUID] { didSet { save(groupOfTab, "bs.x.groupMap") } }

    private init() {
        searchEngine = SearchEngine(rawValue: d.string(forKey: "bs.x.engine") ?? "") ?? .google
        privateSuggestions = d.object(forKey: "bs.x.privateSuggest") as? Bool ?? false
        readerFontSize = d.object(forKey: "bs.x.readerFont") as? Double ?? 19
        siteZoom = Self.load("bs.x.zoom") ?? [:]
        recentlyClosed = Self.load("bs.x.closed") ?? []
        tabGroups = Self.load("bs.x.groups") ?? []
        groupOfTab = Self.load("bs.x.groupMap") ?? [:]
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { d.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: Suggestions

    func suggestionsAllowed(inPrivate: Bool) -> Bool { !inPrivate || privateSuggestions }

    // MARK: Zoom

    static func zoomKey(_ host: String?) -> String? {
        guard var h = host?.lowercased(), !h.isEmpty else { return nil }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    func zoom(for host: String?) -> Double {
        Self.zoomKey(host).flatMap { siteZoom[$0] } ?? 1
    }

    func setZoom(_ value: Double, for host: String?) {
        guard let key = Self.zoomKey(host) else { return }
        let clamped = min(max((value * 10).rounded() / 10, 0.5), 2.0)
        siteZoom[key] = abs(clamped - 1) < 0.01 ? nil : clamped
    }

    // MARK: Recently closed

    func recordClosed(url: String, title: String) {
        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != "about:blank" else { return }
        var list = recentlyClosed.filter { $0.url != text }
        list.insert(ClosedTab(url: text, title: title.isEmpty ? text : title), at: 0)
        recentlyClosed = Array(list.prefix(10))
    }

    /// Removes and returns one closed tab (the newest when `id` is nil).
    func takeClosed(_ id: ClosedTab.ID? = nil) -> ClosedTab? {
        let index: Int?
        if let id { index = recentlyClosed.firstIndex { $0.id == id } } else { index = recentlyClosed.isEmpty ? nil : 0 }
        guard let index else { return nil }
        return recentlyClosed.remove(at: index)
    }

    func clearClosed() { recentlyClosed = [] }

    // MARK: Tab groups

    @discardableResult
    func addGroup(named raw: String) -> TabGroup? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let existing = tabGroups.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return existing }
        let group = TabGroup(name: name, colorIndex: tabGroups.count)
        tabGroups.append(group)
        return group
    }

    func deleteGroup(_ id: TabGroup.ID) {
        tabGroups.removeAll { $0.id == id }
        groupOfTab = groupOfTab.filter { $0.value != id }
    }

    func group(of tab: BrowserTab.ID) -> TabGroup? {
        groupOfTab[tab].flatMap { gid in tabGroups.first { $0.id == gid } }
    }

    func assign(_ tab: BrowserTab.ID, to group: TabGroup.ID?) {
        groupOfTab[tab] = group
    }

    /// Drops group links of tabs that no longer exist.
    func pruneGroups(keeping ids: Set<UUID>) {
        let kept = groupOfTab.filter { ids.contains($0.key) }
        if kept.count != groupOfTab.count { groupOfTab = kept }
    }
}

// MARK: - Error page

enum BrowserErrorPage {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func html(for url: URL, error: NSError) -> String {
        let (title, symbol): (String, String)
        switch error.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed:
            (title, symbol) = ("You're offline", "📡")
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            (title, symbol) = ("Can't find this site", "🔍")
        case NSURLErrorTimedOut:
            (title, symbol) = ("The site took too long to answer", "⏳")
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorClientCertificateRejected:
            (title, symbol) = ("This connection isn't private", "🔒")
        case NSURLErrorCannotConnectToHost:
            (title, symbol) = ("The site refused to connect", "⛔️")
        default:
            (title, symbol) = ("Can't open this page", "⚠️")
        }
        let host = escape(url.host ?? url.absoluteString)
        let detail = escape(error.localizedDescription)
        let href = escape(url.absoluteString)
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(escape(title))</title>
        <style>
        :root{color-scheme:light dark}
        body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;
             font:-apple-system-body;font-family:-apple-system,system-ui;background:#000;color:#fff}
        @media (prefers-color-scheme: light){body{background:#f2f2f7;color:#111}.card{background:#fff!important}.d{color:#666!important}}
        .card{max-width:340px;margin:24px;padding:28px 24px;border-radius:22px;background:#1c1c1e;text-align:center}
        .i{font-size:44px}.t{font-size:21px;font-weight:700;margin:12px 0 6px}
        .h{font-size:15px;font-weight:600;opacity:.8;word-break:break-all}
        .d{font-size:13px;color:#999;margin:10px 0 22px}
        a.b{display:inline-block;padding:12px 30px;border-radius:999px;font-weight:700;text-decoration:none;
            color:#000;background:linear-gradient(135deg,#5cd1fa,#468cff)}
        </style></head><body><div class="card">
        <div class="i">\(symbol)</div><div class="t">\(escape(title))</div>
        <div class="h">\(host)</div><div class="d">\(detail)</div>
        <a class="b" href="\(href)">Try Again</a>
        </div></body></html>
        """
    }
}

// MARK: - Reader View

struct ReaderArticle: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let byline: String
    let site: String
    let contentHTML: String
}

enum ReaderModeScript {
    /// Readability-lite: scores the parents of long paragraphs, returns the best block cleaned of
    /// scripts, styles, forms, navigation and attributes. Null when the page isn't an article.
    static let extract = #"""
    const score = new Map();
    const add = (el, n) => { if (el && el !== document.body) score.set(el, (score.get(el) || 0) + n); };
    for (const p of document.querySelectorAll('p, pre, blockquote')) {
      const len = (p.innerText || '').trim().length;
      if (len < 60) continue;
      const commas = (p.innerText.match(/[,،]/g) || []).length;
      const pts = Math.min(len, 1200) + commas * 20;
      add(p.parentElement, pts);
      if (p.parentElement) add(p.parentElement.parentElement, pts / 2);
    }
    let best = null, top = 0;
    for (const [el, s] of score) {
      const hint = (el.className + ' ' + el.id).toLowerCase();
      let v = s;
      if (/comment|footer|sidebar|related|promo|share|nav|menu|cookie/.test(hint)) v *= 0.3;
      if (el.tagName === 'ARTICLE' || /article|content|entry|post|story|body/.test(hint)) v *= 1.25;
      if (v > top) { top = v; best = el; }
    }
    if (!best || top < 400) return null;

    const clone = best.cloneNode(true);
    clone.querySelectorAll('script,style,noscript,iframe,form,button,input,select,textarea,nav,aside,footer,svg,canvas,video,audio,object,embed,[aria-hidden="true"],[hidden]')
      .forEach(n => n.remove());
    clone.querySelectorAll('[class*="share"],[class*="social"],[class*="related"],[class*="advert"],[class*="promo"],[id*="ad-"],[class*="newsletter"]')
      .forEach(n => n.remove());
    for (const img of clone.querySelectorAll('img')) {
      const src = img.getAttribute('data-src') || img.getAttribute('data-original') || img.currentSrc || img.src;
      if (src) { try { img.setAttribute('src', new URL(src, location.href).href); } catch (e) { img.remove(); continue; } }
      else { img.remove(); continue; }
    }
    for (const a of clone.querySelectorAll('a[href]')) {
      try { a.setAttribute('href', new URL(a.getAttribute('href'), location.href).href); } catch (e) {}
    }
    const keep = { A: ['href'], IMG: ['src', 'alt'], TD: ['colspan', 'rowspan'], TH: ['colspan', 'rowspan'] };
    for (const el of [clone, ...clone.querySelectorAll('*')]) {
      const allowed = keep[el.tagName] || [];
      for (const attr of [...el.attributes]) if (!allowed.includes(attr.name)) el.removeAttribute(attr.name);
    }
    const meta = (sel) => { const m = document.querySelector(sel); return m ? (m.getAttribute('content') || '').trim() : ''; };
    const h1 = document.querySelector('h1');
    return {
      title: meta('meta[property="og:title"]') || (h1 ? h1.innerText.trim() : '') || document.title,
      byline: meta('meta[name="author"]') || meta('meta[property="article:author"]'),
      site: meta('meta[property="og:site_name"]') || location.hostname.replace(/^www\./, ''),
      html: clone.innerHTML
    };
    """#

    static func page(for article: ReaderArticle, fontSize: Double) -> String {
        let e = BrowserErrorPage.escape
        let byline = article.byline.isEmpty ? e(article.site) : "\(e(article.byline)) · \(e(article.site))"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        :root{color-scheme:dark}
        body{margin:0;background:#111;color:#e8e8ea;font-family:"New York",Georgia,serif;
             font-size:\(Int(fontSize))px;line-height:1.6;-webkit-text-size-adjust:none}
        main{max-width:680px;margin:0 auto;padding:28px 20px 80px}
        h1.t{font-family:-apple-system,system-ui;font-size:1.55em;line-height:1.2;margin:0 0 8px}
        .by{font-family:-apple-system,system-ui;font-size:.75em;color:#8e8e93;margin-bottom:26px}
        img{max-width:100%;height:auto;border-radius:10px}
        a{color:#5cd1fa}
        pre,code{font-size:.8em;white-space:pre-wrap;word-break:break-word}
        blockquote{margin:0;padding-left:14px;border-left:3px solid #468cff;color:#bbb}
        table{width:100%;border-collapse:collapse;font-size:.85em}td,th{border:1px solid #333;padding:4px}
        h2,h3{font-family:-apple-system,system-ui;line-height:1.25}
        </style></head><body><main>
        <h1 class="t">\(e(article.title))</h1><div class="by">\(byline)</div>
        \(article.contentHTML)
        </main></body></html>
        """
    }
}

/// Renders the article with page JavaScript off. A tapped link closes Reader and opens in the tab.
struct ReaderWebView: UIViewRepresentable {
    let article: ReaderArticle
    let fontSize: Double
    let onOpenLink: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onOpenLink: onOpenLink) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = context.coordinator
        wv.isOpaque = false
        wv.backgroundColor = .black
        wv.scrollView.backgroundColor = .black
        context.coordinator.lastFont = fontSize
        wv.loadHTMLString(ReaderModeScript.page(for: article, fontSize: fontSize), baseURL: article.url)
        return wv
    }

    func updateUIView(_ wv: WKWebView, context: Context) {
        guard context.coordinator.lastFont != fontSize else { return }
        context.coordinator.lastFont = fontSize
        // JS is off for page content, but our own evaluate still runs.
        wv.evaluateJavaScript("document.body.style.fontSize='\(Int(fontSize))px'")
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onOpenLink: (URL) -> Void
        var lastFont: Double = 0
        init(onOpenLink: @escaping (URL) -> Void) { self.onOpenLink = onOpenLink }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url {
                decisionHandler(.cancel)
                onOpenLink(url)
                return
            }
            decisionHandler(.allow)
        }
    }
}

struct ReaderSheet: View {
    let article: ReaderArticle
    let onOpenLink: (URL) -> Void
    @ObservedObject private var extras = BrowserExtras.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ReaderWebView(article: article, fontSize: extras.readerFontSize) { url in
                dismiss()
                onOpenLink(url)
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(article.site)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { extras.readerFontSize = max(13, extras.readerFontSize - 1) } label: {
                        Image(systemName: "textformat.size.smaller")
                    }
                    .accessibilityLabel("Smaller text")
                    Button { extras.readerFontSize = min(30, extras.readerFontSize + 1) } label: {
                        Image(systemName: "textformat.size.larger")
                    }
                    .accessibilityLabel("Larger text")
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Site info / security sheet

struct SiteInfoSheet: View {
    @ObservedObject var viewModel: BrowserViewModel
    @ObservedObject private var extras = BrowserExtras.shared
    @ObservedObject private var settings = BrowserSettingsStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var certSubject: String?
    @State private var certIssuer: String?
    @State private var cookieCount: Int?
    @State private var cleared = false

    private let accent = Color(red: 0.36, green: 0.82, blue: 0.98)
    private var url: URL? { viewModel.currentURL }
    private var host: String { url?.host ?? "" }
    private var isSecure: Bool { url?.scheme?.lowercased() == "https" && viewModel.webView?.hasOnlySecureContent == true }
    private var zoom: Double { extras.zoom(for: host) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: isSecure ? "lock.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(isSecure ? .green : .orange)
                            .frame(width: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(isSecure ? "Connection is secure" : "Connection is not secure")
                                .font(.headline)
                            Text(isSecure
                                 ? "Information you send to \(host) is encrypted."
                                 : "Don't enter passwords or card details on this page.")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    if let certSubject {
                        LabeledContent("Certificate", value: certSubject)
                    }
                    if let certIssuer {
                        LabeledContent("Issued by", value: certIssuer)
                    }
                    if let cookieCount {
                        LabeledContent("Cookies", value: "\(cookieCount)")
                    }
                } header: { Text(host.isEmpty ? "This Page" : host) }

                Section("Page") {
                    HStack {
                        Text("Text Size")
                        Spacer()
                        Button { setZoom(zoom - 0.1) } label: { Image(systemName: "minus") }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Smaller text")
                        Text("\(Int((zoom * 100).rounded()))%")
                            .font(.body.monospacedDigit())
                            .frame(minWidth: 52)
                        Button { setZoom(zoom + 0.1) } label: { Image(systemName: "plus") }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Larger text")
                    }
                    Button("Reader View") {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { viewModel.openReader() }
                    }
                    Button(settings.isTrusted(host: host) ? "Remove Trust (Pop-ups)" : "Trust This Site (Pop-ups)") {
                        settings.toggleTrust(host: host)
                    }
                    .disabled(host.isEmpty)
                }

                Section(footer: Text("Signs you out of \(host.isEmpty ? "this site" : host) and removes its cookies, storage and cache.")) {
                    Button(cleared ? "Site Data Cleared" : "Clear Data for This Site", role: .destructive) {
                        clearSiteData()
                    }
                    .disabled(host.isEmpty || cleared)
                }
            }
            .navigationTitle("Site Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .tint(accent)
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: load)
    }

    private func setZoom(_ value: Double) {
        UISelectionFeedbackGenerator().selectionChanged()
        extras.setZoom(value, for: host)
        viewModel.webView?.pageZoom = extras.zoom(for: host)
    }

    private func load() {
        if let trust = viewModel.webView?.serverTrust,
           let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first {
            certSubject = SecCertificateCopySubjectSummary(leaf) as String?
            if chain.count > 1 { certIssuer = SecCertificateCopySubjectSummary(chain[1]) as String? }
        }
        guard let store = viewModel.webView?.configuration.websiteDataStore, !host.isEmpty else { return }
        let h = host.lowercased()
        store.httpCookieStore.getAllCookies { cookies in
            let n = cookies.filter { c in
                let dom = c.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return h == dom || h.hasSuffix("." + dom)
            }.count
            DispatchQueue.main.async { cookieCount = n }
        }
    }

    private func clearSiteData() {
        guard let wv = viewModel.webView, !host.isEmpty else { return }
        let store = wv.configuration.websiteDataStore
        var h = host.lowercased()
        if h.hasPrefix("www.") { h.removeFirst(4) }
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
            let mine = records.filter { r in
                let name = r.displayName.lowercased()
                return h == name || h.hasSuffix("." + name) || name.hasSuffix("." + h)
            }
            store.removeData(ofTypes: types, for: mine) {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                cleared = true
                cookieCount = 0
                wv.reload()
            }
        }
    }
}

// MARK: - Find on Page match strip

/// Thin marks on the page's right edge, one per match, the current one in orange (like Safari's scroll bar marks).
struct FindOnPageMatchStrip: View {
    @ObservedObject var controller: FindOnPageController

    var body: some View {
        if controller.isActive, !controller.positions.isEmpty {
            GeometryReader { geo in
                ZStack(alignment: .topTrailing) {
                    ForEach(Array(controller.positions.enumerated()), id: \.offset) { i, pos in
                        let isCurrent = i + 1 == controller.current
                        Capsule()
                            .fill(isCurrent ? Color(red: 1, green: 0.59, blue: 0.2) : Color(red: 1, green: 0.88, blue: 0.4).opacity(0.85))
                            .frame(width: isCurrent ? 5 : 3, height: isCurrent ? 8 : 4)
                            .offset(y: min(max(pos, 0), 1) * (geo.size.height - 8))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing)
            }
            .padding(.trailing, 1)
            .padding(.vertical, 6)
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Download progress ring

/// Combined progress of active downloads, drawn around the "…" button. Re-reads once a second
/// (each download publishes its own changes, which the dock doesn't observe).
struct DownloadProgressRing: View {
    let engine: MultipartDownloadEngine
    let tint: AnyShapeStyle
    let fallbackDot: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if let p = progress {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.15), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: max(0.04, p))
                        .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.4), value: p)
                }
                .frame(width: 12, height: 12)
                .accessibilityLabel("Downloading, \(Int(p * 100)) percent")
            } else if fallbackDot {
                Circle().fill(tint).frame(width: 7, height: 7)
            }
        }
    }

    private var progress: Double? {
        let active = engine.downloads.filter { $0.state == .downloading || $0.state == .unsupportedFallback || $0.state == .probing }
        guard !active.isEmpty else { return nil }
        let total = active.reduce(Int64(0)) { $0 + $1.totalBytes }
        let got = active.reduce(Int64(0)) { sum, d in sum + d.parts.reduce(0) { $0 + $1.bytesReceived } }
        guard total > 0 else { return 0 }
        return min(1, Double(got) / Double(total))
    }
}
