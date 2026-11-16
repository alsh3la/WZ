//
//  SiteFeedGenerator.swift
//  Grim
//
//  On-device "website -> RSS" engine.
//
//  1. SitePageScraper loads a page in an off-screen WKWebView (so JavaScript-rendered
//     sites work) and runs an auto-detection script that finds the repeating block of
//     articles (title, link, image, summary, date).
//  2. SiteFeedGenerator turns that into an RSS 2.0 XML file saved in Application Support.
//  3. The feed is exposed to RSSFeedEngine as  generated://<site host>/<feed id>.
//     RSSFeedEngine.fetch() sees that scheme, calls `SiteFeedGenerator.regenerateXML`,
//     and parses the XML with the normal RSS parser. So refresh, notifications, background
//     refresh, the Inbox, and the Feed View all work with no other changes.
//
//  Every refresh re-scrapes the site and rewrites the XML, so it stays in sync.
//

import SwiftUI
import WebKit

// MARK: - Errors

enum SiteFeedError: LocalizedError {
    case invalidURL
    case loadFailed(String)
    case noArticles
    case unknownFeed
    case duplicate
    case badSelection(String?)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "That's not a valid website URL."
        case .loadFailed(let why): return "The page couldn't be loaded (\(why))."
        case .noArticles:
            return "No list of articles was detected on this page. Try a section or listing page (a blog index, news front page, or category) instead of a single article."
        case .unknownFeed: return "This generated feed is no longer on this device."
        case .duplicate: return "A feed for this page was already built."
        case .badSelection(let details):
            let base = "The selected area couldn't be read as a list of articles. Try again and tap a headline inside the list."
            guard let details, !details.isEmpty else { return base }
            return base + " (\(details))"
        }
    }
}

// MARK: - Scrape models

/// Where the article list lives on the page, remembered so refreshes keep picking the same block.
struct SiteHint: Codable, Equatable {
    var parent: String   // CSS path to the container
    var sig: String      // tag + classes shared by each article card ("~TAG" = same tag only)
    /// Article links seen in the list. If the path stops matching (the page builds its DOM
    /// differently from run to run), the list is found again by these links.
    var links: [String]?
}

struct ScrapedArticle: Codable, Equatable {
    var title: String
    var link: String
    var desc: String?
    var image: String?
    var date: String?
}

/// One candidate article list found on the page (the user can pick between them).
struct SiteSection: Codable, Equatable {
    var label: String?
    var hint: SiteHint
    var items: [ScrapedArticle]
}

struct SiteScrape: Codable, Equatable {
    var pageTitle: String
    var items: [ScrapedArticle]
    var hint: SiteHint?
    /// Other article lists detected on the page, best first. Nil when a saved hint was reused.
    var sections: [SiteSection]?
    /// True when the saved/selected list was found again (by path or by its links).
    var matched: Bool?
    /// What the detector saw while looking for the selected list (shown in the error if it fails).
    var debug: String?
}

// MARK: - Stored record

struct GeneratedSiteFeed: Identifiable, Codable, Equatable {
    var id = UUID()
    var siteURL: String
    var title: String
    var hint: SiteHint?
    var createdAt = Date()
    var lastGenerated: Date?
    var articleCount = 0
    /// link -> first time we saw it. Gives articles without a date a stable, sensible date.
    var firstSeen: [String: Date] = [:]
}

enum SiteFeedFiles {
    static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GeneratedFeeds", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    static func xmlURL(_ id: UUID) -> URL { dir.appendingPathComponent(id.uuidString + ".xml") }
}

// MARK: - Store

@MainActor
final class SiteFeedStore: ObservableObject {
    static let shared = SiteFeedStore()

    @Published private(set) var feeds: [GeneratedSiteFeed] = []
    private let key = "site_feeds_v1"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([GeneratedSiteFeed].self, from: data) {
            feeds = decoded
        }
    }

    func feed(id: UUID) -> GeneratedSiteFeed? { feeds.first { $0.id == id } }

    func upsert(_ feed: GeneratedSiteFeed) {
        if let i = feeds.firstIndex(where: { $0.id == feed.id }) { feeds[i] = feed } else { feeds.append(feed) }
        save()
    }

    func remove(id: UUID) {
        feeds.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: SiteFeedFiles.xmlURL(id))
        save()
    }

    /// Called when an RSS feed is deleted; ignores URLs that aren't generated ones.
    func remove(feedURL: URL) {
        guard feedURL.scheme?.lowercased() == SiteFeedGenerator.scheme,
              let id = UUID(uuidString: feedURL.lastPathComponent) else { return }
        remove(id: id)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(feeds) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: - Generator

@MainActor
final class SiteFeedGenerator {
    static let shared = SiteFeedGenerator()

    nonisolated static let scheme = "generated"

    /// A feed generated this recently is served from disk instead of scraping again
    /// (stops "Add feed" from loading the page twice in a row).
    private let freshWindow: TimeInterval = 90
    private let maxFirstSeen = 600

    // One page load at a time: keeps WebKit stable when many feeds refresh together.
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    // MARK: URLs

    /// generated://example.com/<feed id>  (the host is the site's, so favicons just work).
    nonisolated static func feedURL(for feed: GeneratedSiteFeed) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = URL(string: feed.siteURL)?.host ?? "site"
        c.path = "/" + feed.id.uuidString
        return c.url ?? URL(string: "\(scheme)://site/\(feed.id.uuidString)")!
    }

    // MARK: Preview (before the feed is saved)

    /// With a `hint` (from Select mode) only that exact list is accepted; no fallback to auto-detect.
    func preview(url: URL, hint: SiteHint? = nil) async throws -> SiteScrape {
        await acquire()
        defer { release() }
        return try await SitePageScraper().scrape(url: url, hint: hint, strict: hint != nil)
    }

    // MARK: Create

    /// Saves the record and writes its first XML from a scrape the user already previewed.
    func create(siteURL: URL, title: String, scrape: SiteScrape) throws -> GeneratedSiteFeed {
        if SiteFeedStore.shared.feeds.contains(where: {
            $0.siteURL.caseInsensitiveCompare(siteURL.absoluteString) == .orderedSame
        }) { throw SiteFeedError.duplicate }

        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var record = GeneratedSiteFeed(
            siteURL: siteURL.absoluteString,
            title: name.isEmpty ? (siteURL.host ?? siteURL.absoluteString) : String(name.prefix(80))
        )
        _ = try materialize(&record, from: scrape)
        SiteFeedStore.shared.upsert(record)
        return record
    }

    // MARK: Regenerate (called by RSSFeedEngine on every refresh)

    static func regenerateXML(for feedURL: URL) async throws -> Data {
        try await shared.regenerate(feedURL: feedURL)
    }

    private func regenerate(feedURL: URL) async throws -> Data {
        guard let id = UUID(uuidString: feedURL.lastPathComponent),
              let known = SiteFeedStore.shared.feed(id: id),
              let siteURL = URL(string: known.siteURL) else { throw SiteFeedError.unknownFeed }

        if let last = known.lastGenerated, Date().timeIntervalSince(last) < freshWindow,
           let cached = try? Data(contentsOf: SiteFeedFiles.xmlURL(id)) {
            return cached
        }

        await acquire()
        defer { release() }

        let scrape = try await SitePageScraper().scrape(url: siteURL, hint: known.hint)

        // May have been renamed or deleted while waiting its turn.
        guard var record = SiteFeedStore.shared.feed(id: id) else { throw SiteFeedError.unknownFeed }
        let data = try materialize(&record, from: scrape)
        SiteFeedStore.shared.upsert(record)
        return data
    }

    // MARK: XML

    /// Updates the record from a scrape, writes the XML file, and returns its bytes.
    private func materialize(_ record: inout GeneratedSiteFeed, from scrape: SiteScrape) throws -> Data {
        let now = Date()
        var seen = record.firstSeen
        var rows: [(ScrapedArticle, Date)] = []
        var links = Set<String>()

        for (i, article) in scrape.items.enumerated() where links.insert(article.link).inserted {
            // Page order is newest-first, so an undated article gets "now minus its position".
            let first = seen[article.link] ?? now.addingTimeInterval(-Double(i))
            if seen[article.link] == nil { seen[article.link] = first }
            let date = article.date.flatMap(Self.parseDate) ?? first
            rows.append((article, min(date, now)))
        }

        if seen.count > maxFirstSeen {
            let keep = seen.sorted { $0.value > $1.value }.prefix(maxFirstSeen)
            seen = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }

        let xml = Self.buildXML(title: record.title, siteURL: record.siteURL, rows: rows, built: now)
        guard let data = xml.data(using: .utf8) else { throw SiteFeedError.noArticles }
        try data.write(to: SiteFeedFiles.xmlURL(record.id), options: .atomic)

        record.hint = scrape.hint ?? record.hint
        record.lastGenerated = now
        record.articleCount = rows.count
        record.firstSeen = seen
        return data
    }

    nonisolated static func buildXML(title: String, siteURL: String,
                                     rows: [(ScrapedArticle, Date)], built: Date) -> String {
        let rfc = DateFormatter()
        rfc.locale = Locale(identifier: "en_US_POSIX")
        rfc.timeZone = TimeZone(identifier: "UTC")
        rfc.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"

        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/">
        <channel>
        <title>\(esc(title))</title>
        <link>\(esc(siteURL))</link>
        <description>\(esc("Generated on this device from " + (URL(string: siteURL)?.host ?? siteURL)))</description>
        <lastBuildDate>\(rfc.string(from: built))</lastBuildDate>

        """
        for (a, date) in rows {
            out += "<item>\n"
            out += "<title>\(esc(a.title))</title>\n"
            out += "<link>\(esc(a.link))</link>\n"
            out += "<guid isPermaLink=\"true\">\(esc(a.link))</guid>\n"
            out += "<pubDate>\(rfc.string(from: date))</pubDate>\n"
            if let d = a.desc, !d.isEmpty { out += "<description>\(esc(d))</description>\n" }
            if let img = a.image, !img.isEmpty { out += "<media:thumbnail url=\"\(esc(img))\"/>\n" }
            out += "</item>\n"
        }
        out += "</channel>\n</rss>\n"
        return out
    }

    /// XML-escapes and drops control characters XML 1.0 can't carry.
    nonisolated static func esc(_ s: String) -> String {
        var cleaned = String.UnicodeScalarView()
        for u in s.unicodeScalars where u == "\t" || u == "\n" || u == "\r" || u.value >= 0x20 {
            cleaned.append(u)
        }
        return String(cleaned)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    // MARK: Helpers

    /// "Home | My Site" -> "Home"; trims to a feed-name-sized string.
    nonisolated static func cleanTitle(_ raw: String, fallback: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return fallback }
        for sep in [" | ", " – ", " — ", " - ", " · ", " :: "] {
            if let r = t.range(of: sep) {
                let first = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                if first.count >= 3 { return String(first.prefix(80)) }
            }
        }
        return String(t.prefix(80))
    }

    private static let isoPlain = ISO8601DateFormatter()
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let looseFormatters: [DateFormatter] = [
        "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd",
        "MMMM d, yyyy", "MMM d, yyyy", "MMMM d yyyy", "MMM d yyyy"
    ].map {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = $0
        return f
    }

    static func parseDate(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if let d = isoPlain.date(from: t) ?? isoFractional.date(from: t) { return d }
        for f in looseFormatters { if let d = f.date(from: t) { return d } }
        return nil
    }
}

// MARK: - Page scraper (WKWebView)

@MainActor
final class SitePageScraper: NSObject, WKNavigationDelegate {
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?

    /// Loads the page, then polls the detector until the article count stops changing.
    /// Polling covers pages that render their list with JavaScript after load.
    func scrape(url: URL, hint: SiteHint?, strict: Bool = false) async throws -> SiteScrape {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()   // clean session every time; nothing stored on disk
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        web.navigationDelegate = self
        web.isUserInteractionEnabled = false
        attach(web)
        defer {
            timeoutTask?.cancel()
            web.stopLoading()
            web.navigationDelegate = nil
            web.removeFromSuperview()
        }

        try await load(url, in: web)

        let script = Self.detectorJS(hint: hint)
        var best: SiteScrape?
        var lastCount = -1
        var lastDebug: String?
        for attempt in 0..<8 {
            try await Task.sleep(nanoseconds: attempt == 0 ? 600_000_000 : 1_000_000_000)
            guard let json = await evaluate(script, in: web),
                  let scrape = try? JSONDecoder().decode(SiteScrape.self, from: Data(json.utf8)) else { continue }
            if let d = scrape.debug { lastDebug = d }
            guard !scrape.items.isEmpty else { continue }
            // Select mode: ignore auto-detected fallbacks; the chosen list may just not have rendered yet.
            if strict, hint != nil, scrape.matched != true { continue }
            if scrape.items.count >= (best?.items.count ?? 0) { best = scrape }
            if scrape.items.count == lastCount && scrape.items.count >= 3 { break }   // settled
            lastCount = scrape.items.count
        }

        guard let best, !best.items.isEmpty else {
            throw strict ? SiteFeedError.badSelection(lastDebug) : SiteFeedError.noArticles
        }
        return best
    }

    // MARK: Loading

    /// The view sits *under* the app's root view so WebKit treats it as on screen
    /// (full layout and timers) without ever being visible.
    private func attach(_ web: WKWebView) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first else { return }
        web.frame = window.bounds
        window.insertSubview(web, at: 0)
    }

    private func load(_ url: URL, in web: WKWebView) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loadContinuation = c
            // Soft timeout: slow pages get scraped with whatever has rendered so far.
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                self?.resolveLoad(nil)
            }
            web.load(URLRequest(url: url, timeoutInterval: 20))
        }
        timeoutTask?.cancel()
    }

    private func resolveLoad(_ error: Error?) {
        guard let c = loadContinuation else { return }
        loadContinuation = nil
        if let error { c.resume(throwing: error) } else { c.resume() }
    }

    private func evaluate(_ js: String, in web: WKWebView) async -> String? {
        await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            web.evaluateJavaScript(js) { result, _ in c.resume(returning: result as? String) }
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        resolveLoad(nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    private func fail(_ error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        resolveLoad(SiteFeedError.loadFailed(error.localizedDescription))
    }

    // MARK: Detector

    private static func detectorJS(hint: SiteHint?) -> String {
        let hintJSON = hint.flatMap { try? JSONEncoder().encode($0) }
            .flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        return detector.replacingOccurrences(of: "__HINT__", with: hintJSON)
    }

    /// Finds the best repeating group of "cards" that each hold a link and a headline-like title.
    /// A group = children of one parent that share tag + class list. Scored by size, title length,
    /// and extras (image, date, summary); nav/header/footer/aside groups are heavily penalised.
    /// If `HINT` is set (from a previous run) and still matches, it is used first for stability.
    private static let detector = #"""
    (function () {
      var HINT = __HINT__;
      var MAXITEMS = 60;

      function txt(el) { return (el.textContent || '').replace(/\s+/g, ' ').trim(); }
      function shown(el) { return !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length); }
      function sig(el) {
        var cls = (el.getAttribute('class') || '').split(/\s+/).filter(function (c) {
          return c && !/\d{3,}/.test(c) && !/^(active|selected|first|last|odd|even|hover|open|show|hidden|current)$/i.test(c);
        }).sort().join('.');
        return el.tagName + (cls ? '.' + cls : '');
      }
      function okLink(a) {
        if (!a) return false;
        var raw = a.getAttribute('href') || '';
        if (!raw || raw.charAt(0) === '#' || /^javascript:/i.test(raw)) return false;
        if (!/^https?:/i.test(a.href)) return false;
        return a.href.split('#')[0] !== location.href.split('#')[0];
      }
      var HEAD = 'h1,h2,h3,h4,h5,h6';

      function hasLink(el) { return el.tagName === 'A' ? !!el.getAttribute('href') : !!el.querySelector('a[href]'); }
      // "~TAG" = looser group: any sibling with this tag that contains a link (cards styled differently).
      function matchSig(c, s) {
        return s.charAt(0) === '~' ? (c.tagName === s.slice(1) && hasLink(c)) : sig(c) === s;
      }

      // allowHidden: user-selected lists are read even when collapsed (accordions, "past notes" menus).
      function extract(el, allowHidden) {
        if (!allowHidden && !shown(el)) return null;
        var a = null, title = '';
        if (el.tagName === 'A') {
          a = el;
          title = txt(el.querySelector(HEAD) || el);
        } else {
          var h = el.querySelector(HEAD);
          if (h) {
            a = h.querySelector('a[href]') || h.closest('a[href]');
            if (okLink(a)) title = txt(h);   // the heading is the link: it is the title
            else a = null;                   // heading without a link (e.g. "Past notes"): choose from the links
          }
        }
        if (!a || !title) {
          var as = el.querySelectorAll('a[href]'), cand = [], maxLen = 0;
          for (var i = 0; i < as.length; i++) {
            if (!okLink(as[i])) continue;
            var t = txt(as[i]);
            cand.push({ a: as[i], t: t });
            if (t.length > maxLen) maxLen = t.length;
          }
          // First link nearly as long as the longest: the card's title, not a tag or a later link.
          for (var ci = 0; ci < cand.length; ci++) {
            if (cand[ci].t.length >= Math.max(8, maxLen * 0.5)) { a = cand[ci].a; title = cand[ci].t; break; }
          }
        }
        if (!okLink(a)) return null;
        if (title.length < 8 || title.length > 300) return null;

        var desc = '';
        var ps = el.querySelectorAll('p,[class*="summary"],[class*="excerpt"],[class*="desc"],[class*="teaser"],[class*="dek"]');
        for (var j = 0; j < ps.length; j++) {
          var d = txt(ps[j]);
          if (d.length >= 30 && d !== title && title.indexOf(d) < 0) { desc = d.slice(0, 400); break; }
        }

        var image = '';
        var imgs = el.querySelectorAll('img');
        for (var m = 0; m < imgs.length && !image; m++) {
          var im = imgs[m];
          var s = im.currentSrc || im.getAttribute('data-src') || im.getAttribute('data-lazy-src') || im.getAttribute('src') || '';
          if (!s && im.getAttribute('srcset')) s = im.getAttribute('srcset').split(',')[0].trim().split(/\s+/)[0];
          if (!s || /^data:/i.test(s) || /sprite|pixel|1x1|blank|spacer/i.test(s)) continue;
          var w = im.naturalWidth || im.width;
          if (w && w < 40) continue;
          try { s = new URL(s, location.href).href; } catch (e) { continue; }
          image = s;
        }

        var tm = el.querySelector('time');
        var date = tm ? (tm.getAttribute('datetime') || null) : null;
        if (!date) {
          // "… Patch Notes November 02, 2026": use the trailing date and drop it from the title.
          var dm = title.match(/\s*[-–—|·,]?\s*((?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.?\s+\d{1,2},?\s+\d{4})\s*$/i);
          if (dm) {
            var stripped = title.slice(0, title.length - dm[0].length).trim();
            if (stripped.length >= 8) { date = dm[1]; title = stripped; }
          }
        }

        return { title: title, link: a.href, desc: desc || null, image: image || null, date: date };
      }

      function collect(els, limit, allowHidden) {
        var seen = {}, out = [];
        for (var i = 0; i < els.length; i++) {
          var c = extract(els[i], allowHidden);
          if (!c || seen[c.link]) continue;
          seen[c.link] = 1;
          out.push(c);
          if (out.length >= limit) break;
        }
        return out;
      }

      function cssPath(el) {
        var parts = [], anchored = false;
        while (el && el.nodeType === 1 && el !== document.body) {
          var seg = el.tagName.toLowerCase();
          if (el.id && /^[A-Za-z][\w-]*$/.test(el.id)) { parts.unshift(seg + '#' + el.id); anchored = true; break; }
          var p = el.parentElement;
          if (p) seg += ':nth-child(' + (Array.prototype.indexOf.call(p.children, el) + 1) + ')';
          parts.unshift(seg);
          el = el.parentElement;
        }
        return (anchored ? '' : 'body > ') + parts.join(' > ');
      }

      // Name for a list: the nearest heading just above it (or an aria-label).
      function labelFor(p) {
        var el = p;
        for (var up = 0; up < 5 && el && el !== document.body; up++) {
          var sib = el.previousElementSibling, hops = 0;
          while (sib && hops < 3) {
            var h = /^H[1-6]$/.test(sib.tagName) ? sib : (sib.querySelector ? sib.querySelector(HEAD) : null);
            if (h) { var t = txt(h); if (t && t.length < 60) return t; }
            sib = sib.previousElementSibling; hops++;
          }
          var al = el.getAttribute && el.getAttribute('aria-label');
          if (al) return al.slice(0, 60);
          el = el.parentElement;
        }
        return null;
      }

      function done(items, hint, matched, debug) {
        return JSON.stringify({
          pageTitle: document.title || '', items: items, hint: hint,
          matched: !!matched, debug: debug || null
        });
      }

      function norm(u) { return String(u || '').split('#')[0].replace(/\/+$/, ''); }
      function linksOf(items) { return items.slice(0, 12).map(function (x) { return x.link; }); }

      // Finds the container whose children hold the remembered links (ignores paths and classes).
      function findByLinks(links) {
        var set = {};
        links.forEach(function (l) { set[norm(l)] = 1; });
        var best = null, bestN = 0;
        var all = document.body.getElementsByTagName('*');
        for (var i = 0; i < all.length; i++) {
          var p = all[i];
          if (p.children.length < 2) continue;
          var hit = [];
          for (var c = 0; c < p.children.length; c++) {
            var child = p.children[c];
            var as = child.tagName === 'A' ? [child] : child.querySelectorAll('a[href]');
            for (var k = 0; k < as.length; k++) {
              if (set[norm(as[k].href)]) { hit.push(child); break; }
            }
          }
          if (hit.length >= bestN && hit.length > 0) {      // ties go to the deeper element
            bestN = hit.length;
            best = { parent: p, group: hit };
          }
        }
        if (!best || bestN < Math.min(2, links.length)) return null;
        var first = best.group[0], s = sig(first), same = true, tag = first.tagName, sameTag = true;
        best.group.forEach(function (g) { if (sig(g) !== s) same = false; if (g.tagName !== tag) sameTag = false; });
        best.sig = same ? s : (sameTag ? '~' + tag : s);
        return best;
      }

      if (!document.body) return done([], null);

      // 1. Reuse the block found last time (selected by the user, or from the last refresh).
      var dbg = '';
      if (HINT) {
        try {
          var hp = document.querySelector(HINT.parent);
          if (!hp) {
            dbg = 'saved path not found on this load';
          } else {
            var same = Array.prototype.filter.call(hp.children, function (c) { return matchSig(c, HINT.sig); });
            var again = collect(same, MAXITEMS, true);
            dbg = 'path found, ' + same.length + ' matching, ' + again.length + ' readable';
            if (again.length >= 2) {
              return done(again, { parent: HINT.parent, sig: HINT.sig, links: linksOf(again) }, true, dbg);
            }
          }
        } catch (e) { dbg = 'path error'; }

        // The path can differ between loads of the same page; find the list again by its links.
        if (HINT.links && HINT.links.length) {
          var found = null;
          try { found = findByLinks(HINT.links); } catch (e2) {}
          if (found) {
            var rel = collect(found.group, MAXITEMS, true);
            dbg += '; by links: ' + found.group.length + ' found, ' + rel.length + ' readable';
            if (rel.length >= 2) {
              return done(rel, { parent: cssPath(found.parent), sig: found.sig, links: linksOf(rel) }, true, dbg);
            }
          } else {
            dbg += '; saved links not on page (' + document.querySelectorAll('a[href]').length + ' links total)';
          }
        }
      }

      // 2. Otherwise detect: score every group of same-looking siblings.
      var cands = [];
      var all = document.body.getElementsByTagName('*');
      var SKIP = { SCRIPT: 1, STYLE: 1, SELECT: 1, NOSCRIPT: 1, OPTION: 1, SVG: 1, HEAD: 1 };
      for (var i = 0; i < all.length; i++) {
        var p = all[i];
        if (p.children.length < 3 || SKIP[p.tagName.toUpperCase()]) continue;
        if (!p.querySelector('a[href]')) continue;
        var groups = {};
        for (var c = 0; c < p.children.length; c++) {
          var s = sig(p.children[c]);
          (groups[s] = groups[s] || []).push(p.children[c]);
        }
        for (var key in groups) {
          var g = groups[key];
          if (g.length < 3) continue;
          var sampleSrc = g.slice(0, 12);
          var cards = collect(sampleSrc, 12);
          if (cards.length < 3) continue;
          var ratio = cards.length / sampleSrc.length;
          if (ratio < 0.6) continue;                       // mostly not articles
          var tl = 0, imgs = 0, dates = 0, descs = 0;
          cards.forEach(function (x) { tl += x.title.length; if (x.image) imgs++; if (x.date) dates++; if (x.desc) descs++; });
          var avg = tl / cards.length;
          var n = cards.length;
          var score = Math.min(g.length, 60) * Math.min(avg, 90) * ratio *
                      (1 + 0.15 * imgs / n + 0.1 * dates / n + 0.1 * descs / n);
          if (avg < 12) score *= 0.5;
          if (g[0].tagName === 'ARTICLE') score *= 1.2;
          if (p.closest('nav,header,footer,aside,[role="navigation"],[role="banner"],[role="contentinfo"]')) score *= 0.2;
          cands.push({ parent: p, sig: key, group: g, score: score });
        }
      }

      // Keep the top few lists that don't mostly repeat each other's links.
      cands.sort(function (a, b) { return b.score - a.score; });
      var picked = [], used = {};
      for (var q = 0; q < cands.length && q < 40 && picked.length < 5; q++) {
        var cd = cands[q];
        var its = collect(cd.group, MAXITEMS);
        if (its.length < 3) continue;
        var shared = 0;
        its.forEach(function (x) { if (used[x.link]) shared++; });
        if (shared / its.length > 0.5) continue;
        its.forEach(function (x) { used[x.link] = 1; });
        picked.push({ label: labelFor(cd.parent), hint: { parent: cssPath(cd.parent), sig: cd.sig, links: linksOf(its) }, items: its });
      }
      if (!picked.length) return done([], null, false, dbg);
      return JSON.stringify({
        pageTitle: document.title || '',
        items: picked[0].items,
        hint: picked[0].hint,
        sections: picked,
        matched: false,
        debug: dbg || null
      });
    })();
    """#
}
