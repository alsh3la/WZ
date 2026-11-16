//
//  RSSArticleContent.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  RSSFeedReader.swift
//  Grim
//
//  In-app "Feed View" for RSS articles opened from the Inbox: the article as
//  delivered by the feed (dark-styled reader), with a Web tab for the full
//  page. Article bodies are cached on disk per Inbox item.
//

import SwiftUI
import WebKit

// MARK: - Stored article content

struct RSSArticleContent: Codable {
    var title: String
    var feedTitle: String
    var author: String
    var link: String
    var date: Date?
    var html: String
    var imageURL: String?
}

enum RSSArticleStore {
    private static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RSSArticles", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    private static func url(_ id: UUID) -> URL { dir.appendingPathComponent(id.uuidString + ".json") }

    static func save(_ content: RSSArticleContent, id: UUID) {
        guard let data = try? JSONEncoder().encode(content) else { return }
        let target = url(id)
        DispatchQueue.global(qos: .utility).async { try? data.write(to: target, options: .atomic) }
    }

    static func load(id: UUID) -> RSSArticleContent? {
        guard let data = try? Data(contentsOf: url(id)) else { return nil }
        return try? JSONDecoder().decode(RSSArticleContent.self, from: data)
    }

    static func delete(id: UUID) {
        try? FileManager.default.removeItem(at: url(id))
    }
}

// MARK: - HTML builder

enum RSSReaderHTML {
    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func plainLength(_ html: String) -> Int {
        html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    /// "#RRGGBB" for a SwiftUI colour, so the article CSS follows the app theme.
    static func hex(_ color: Color) -> String {
        let ui = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    /// Rough reading time; nil for short excerpts where it would be noise.
    static func readingMinutes(_ html: String) -> Int? {
        let words = plainLength(html) / 6
        guard words >= 150 else { return nil }
        return max(1, Int((Double(words) / 220).rounded()))
    }

    static func build(_ c: RSSArticleContent, fallback: String,
                      accent: String = "#7B6FFF", badge: String = "#FF9F0A") -> String {
        var body = c.html.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty {
            body = fallback.isEmpty ? "" : "<p>\(esc(fallback))</p>"
        } else if !body.contains("<") {
            body = "<p>" + esc(body)
                .replacingOccurrences(of: "\n\n", with: "</p><p>")
                .replacingOccurrences(of: "\n", with: "<br>") + "</p>"
        }

        var hero = ""
        if let img = c.imageURL, !img.isEmpty, !body.contains(img) {
            hero = "<img class=\"hero\" src=\"\(esc(img))\">"
        }

        var meta: [String] = []
        if !c.author.isEmpty { meta.append(esc(c.author)) }
        if let d = c.date { meta.append(d.formatted(date: .abbreviated, time: .shortened)) }
        if let m = readingMinutes(c.html) { meta.append("\(m) min read") }

        return """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root { --accent: \(accent); --badge: \(badge); }
        html { -webkit-text-size-adjust: 100%; }
        ::selection { background: \(accent)55; }
        body { margin: 0; padding: 6px 20px 120px; background: transparent; color: rgba(255,255,255,0.86);
               font: 17px/1.7 -apple-system, system-ui, sans-serif; word-wrap: break-word; overflow-wrap: anywhere; }
        .badge { display: inline-block; font-size: 11px; font-weight: 700; letter-spacing: 0.6px;
                 text-transform: uppercase; color: var(--badge); background: \(badge)26;
                 padding: 4px 9px; border-radius: 999px; max-width: 100%; }
        h1 { font-size: 28px; line-height: 1.18; font-weight: 800; letter-spacing: -0.4px;
             margin: 14px 0 10px; color: #fff; }
        .meta { font-size: 13px; color: rgba(255,255,255,0.5); }
        .rule { height: 1px; background: rgba(255,255,255,0.08); margin: 18px 0 20px; }
        img, video, iframe { max-width: 100%; height: auto; border-radius: 14px; }
        img.hero { display: block; width: 100%; margin: 0 0 20px; border: 1px solid rgba(255,255,255,0.08); }
        p { margin: 0 0 1.05em; }
        a { color: var(--accent); text-decoration: none; font-weight: 500; }
        h2, h3, h4 { color: #fff; line-height: 1.3; font-weight: 700; margin: 1.6em 0 0.5em; }
        h2 { font-size: 22px; } h3 { font-size: 19px; } h4 { font-size: 17px; }
        ul, ol { padding-left: 1.3em; } li { margin: 0.35em 0; }
        blockquote { margin: 18px 0; padding: 12px 16px; color: rgba(255,255,255,0.7);
                     background: rgba(255,255,255,0.04); border: 1px solid rgba(255,255,255,0.06);
                     border-left: 3px solid var(--accent); border-radius: 14px; }
        blockquote p:last-child { margin-bottom: 0; }
        pre, code { background: rgba(255,255,255,0.06); border-radius: 8px;
                    font: 14px ui-monospace, Menlo, monospace; }
        pre { padding: 14px; overflow-x: auto; border: 1px solid rgba(255,255,255,0.06); border-radius: 14px; }
        code { padding: 2px 6px; } pre code { padding: 0; background: none; }
        figure { margin: 18px 0; } figcaption { font-size: 13px; color: rgba(255,255,255,0.5); margin-top: 6px; }
        table { max-width: 100%; display: block; overflow-x: auto; border-collapse: collapse; }
        th, td { padding: 8px 12px; border: 1px solid rgba(255,255,255,0.08); }
        hr { border: 0; border-top: 1px solid rgba(255,255,255,0.08); margin: 24px 0; }
        </style></head><body>
        <div class="badge">\(esc(c.feedTitle.isEmpty ? "Feed" : c.feedTitle))</div>
        <h1>\(esc(c.title))</h1>
        <div class="meta">\(meta.joined(separator: " · "))</div>
        <div class="rule"></div>
        \(hero)
        \(body)
        </body></html>
        """
    }
}

// MARK: - Web views

/// Renders feed-supplied HTML. JavaScript is off (untrusted content); link taps
/// are handed back to the reader instead of navigating in place.
struct RSSHTMLWebView: UIViewRepresentable {
    let html: String
    let baseURL: URL?
    let onLink: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.navigationDelegate = context.coordinator
        context.coordinator.html = html
        web.loadHTMLString(html, baseURL: baseURL)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.html != html {
            context.coordinator.html = html
            web.loadHTMLString(html, baseURL: baseURL)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: RSSHTMLWebView
        var html = ""
        init(_ parent: RSSHTMLWebView) { self.parent = parent }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                decisionHandler(.cancel)
                parent.onLink(url)
            } else {
                decisionHandler(.allow)
            }
        }
    }
}

/// Full web page (the Web tab).
struct RSSPageWebView: UIViewRepresentable {
    let url: URL
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        context.coordinator.loaded = url
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.loaded != url {
            context.coordinator.loaded = url
            web.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: RSSPageWebView
        var loaded: URL?
        init(_ parent: RSSPageWebView) { self.parent = parent }

        private func set(_ loading: Bool) {
            DispatchQueue.main.async { self.parent.isLoading = loading }
        }
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { set(true) }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { set(false) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { set(false) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { set(false) }
    }
}

// MARK: - Feed View

struct RSSFeedReaderView: View {
    let item: InboxItem

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @Namespace private var modeNamespace

    private enum Mode: String, CaseIterable { case feed = "Feed", web = "Web" }

    @State private var content: RSSArticleContent?
    @State private var mode: Mode = .feed
    @State private var webURL: URL?
    @State private var isLoading = false
    @State private var showShare = false

    private var articleURL: URL? { item.linkURL }
    private var excerptOnly: Bool {
        guard let content else { return false }
        return RSSReaderHTML.plainLength(content.html) < 400
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ZStack(alignment: .bottom) {
                if mode == .feed {
                    feedBody.transition(.opacity)
                } else {
                    webBody.transition(.opacity)
                }
            }
        }
        // Same backdrop as the Inbox (custom background image if set), with a
        // scrim so long-form text stays readable over a bright image.
        .background {
            ZStack {
                AppHeaderTheme.backgroundView(image: settingsStore.backgroundImage)
                if settingsStore.backgroundImage != nil {
                    Color.black.opacity(0.55).ignoresSafeArea()
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
        .animation(.easeInOut(duration: 0.2), value: mode)
        .task { load() }
        .sheet(isPresented: $showShare) {
            if let url = webURL ?? articleURL { ShareSheet(items: [url]) }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: { circleLabel("xmark", tint: .white) }

            Spacer(minLength: 0)

            if articleURL != nil { modeToggle }

            Spacer(minLength: 0)

            Menu {
                if let url = webURL ?? articleURL {
                    Button { openInAppBrowser(url) } label: { Label("Open in Browser", systemImage: "safari.fill") }
                    Button { openURL(url) } label: { Label("Open in Safari", systemImage: "safari") }
                    Button { showShare = true } label: { Label("Share", systemImage: "square.and.arrow.up") }
                    Button { UIPasteboard.general.string = url.absoluteString } label: {
                        Label("Copy Link", systemImage: "doc.on.doc")
                    }
                }
            } label: {
                circleLabel("ellipsis", tint: .gray)
            }
            .disabled(articleURL == nil)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    /// Same capsule treatment as the Inbox filter chips: white pill on the
    /// selected segment, glass track behind it.
    private var modeToggle: some View {
        HStack(spacing: 2) {
            ForEach(Mode.allCases, id: \.self) { m in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { mode = m }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    Text(m.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(mode == m ? .black : .white.opacity(0.85))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 7)
                        .background {
                            if mode == m {
                                Capsule().fill(Color.white)
                                    .matchedGeometryEffect(id: "modeBG", in: modeNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            Capsule().fill(Color.white.opacity(0.06))
                .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
        )
    }

    private func circleLabel(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(tint)
            .frame(width: 32, height: 32)
            .background(Circle().fill(Color.white.opacity(0.06)))
    }

    // MARK: Feed tab

    @ViewBuilder private var feedBody: some View {
        if let content {
            RSSHTMLWebView(
                html: RSSReaderHTML.build(
                    content,
                    fallback: item.subtitle,
                    accent: RSSReaderHTML.hex(Theme.accent),
                    badge: RSSReaderHTML.hex(item.accentColor)
                ),
                baseURL: articleURL
            ) { url in
                webURL = url
                mode = .web
            }

            if excerptOnly, articleURL != nil {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    mode = .web
                } label: {
                    Label("Load full article", systemImage: "arrow.down.doc")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(Capsule().fill(Color.white))
                        .shadow(color: .black.opacity(0.45), radius: 14, y: 4)
                }
                .padding(.bottom, 24)
            }
        } else {
            ProgressView().tint(Theme.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Web tab

    @ViewBuilder private var webBody: some View {
        if let webURL {
            RSSPageWebView(url: webURL, isLoading: $isLoading)
                .overlay(alignment: .top) {
                    if isLoading { ProgressView().progressViewStyle(.linear).tint(Theme.accent) }
                }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "link.badge.plus")
                    .font(.system(size: 30, weight: .light))
                    .foregroundColor(.gray.opacity(0.5))
                Text("No link for this article.")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.gray)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Open in app browser

    /// Closes the reader sheet, then hands the link to the Browser tab
    /// (IncomingURLRouter -> BrowserViewModel opens it in a new tab and
    /// MainAppView switches to the Browser tab).
    private func openInAppBrowser(_ url: URL) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            IncomingURLRouter.shared.openInBrowser(url)
        }
    }

    // MARK: Load

    private func load() {
        guard content == nil else { return }
        let stored = RSSArticleStore.load(id: item.id)
        content = stored ?? RSSArticleContent(
            title: item.title, feedTitle: "", author: "", link: item.link ?? "",
            date: item.date, html: "", imageURL: nil
        )
        webURL = articleURL
        // Items saved before bodies were cached have nothing to show in Feed.
        if (stored?.html.isEmpty ?? true), articleURL != nil { mode = .web }
    }
}
