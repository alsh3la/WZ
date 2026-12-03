//
//  BrowserSettingsView.swift
//  Grim
//
//  Settings for the in-app browser: ad blocker (pop-ups, redirects, click
//  ads), history, bookmarks (with folders + HTML import), cleaner, desktop
//  mode, JavaScript, local media player. Opened by long-pressing the Browser
//  icon in the tab bar. Styled with AppHeaderTheme to match the app's Settings screen.
//
//  Screen order: Current Page · Page Export · Browsing · Media Player · Privacy ·
//  Trusted Sites · Hidden Elements · Library · Extension · Developer · Cleaner.
//
//  Page Export (capture visible / scrolling page, export PDF) lives in
//  BrowserPageExport.swift.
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

/// An element the person marked as an ad: hidden on that site (and its subdomains) with a CSS selector.
struct AdRule: Identifiable, Codable, Equatable {
    var id = UUID()
    var host: String        // lowercase, no "www."
    var selector: String
    var created = Date()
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
    /// Adds the "Playground" tab (record requests, pin them as addon steps) to the inspector.
    @Published var playgroundEnabled: Bool { didSet { defaults.set(playgroundEnabled, forKey: "bs.playground") } }
    @Published var webKitFirstDownloads: Bool { didSet { defaults.set(webKitFirstDownloads, forKey: "bs.webkitFirst") } }
    @Published var backgroundPlayback: Bool { didSet { defaults.set(backgroundPlayback, forKey: "bs.bgPlay") } }
    /// Touch-and-hold on a link shows a live preview of the page above the menu.
    @Published var linkPreviews: Bool { didSet { defaults.set(linkPreviews, forKey: "bs.linkPreviews") } }
    @Published var history: [BrowserHistoryEntry] { didSet { save(history, key: "bs.history") } }
    @Published var bookmarks: [BookmarkNode] { didSet { save(bookmarks, key: "bs.bookmarkTree") } }
    /// Sites whose pop-ups (sign-in windows, payment pages, ...) are allowed. Hosts, lowercase, no "www.".
    @Published var trustedSites: [String] { didSet { save(trustedSites, key: "bs.trustedSites") } }
    /// Elements marked with "Mark as Ad", hidden on every visit to that site.
    @Published var adRules: [AdRule] { didSet { save(adRules, key: "bs.adRules") } }

    private init() {
        let d = UserDefaults.standard
        adBlockEnabled = d.object(forKey: "bs.adBlock") as? Bool ?? true
        blockRedirects = d.object(forKey: "bs.blockRedirects") as? Bool ?? true
        desktopMode = d.object(forKey: "bs.desktop") as? Bool ?? false
        javaScriptEnabled = d.object(forKey: "bs.js") as? Bool ?? true
        saveHistory = d.object(forKey: "bs.saveHistory") as? Bool ?? true
        hideInspector = d.object(forKey: "bs.hideInspector") as? Bool ?? false
        playgroundEnabled = d.object(forKey: "bs.playground") as? Bool ?? true
        webKitFirstDownloads = d.object(forKey: "bs.webkitFirst") as? Bool ?? false
        backgroundPlayback = d.object(forKey: "bs.bgPlay") as? Bool ?? true
        linkPreviews = d.object(forKey: "bs.linkPreviews") as? Bool ?? true
        extensionEnabled = d.object(forKey: "bs.extension") as? Bool ?? false
        history = Self.load(key: "bs.history")
        trustedSites = Self.load(key: "bs.trustedSites")
        adRules = Self.load(key: "bs.adRules")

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

    // MARK: Marked ads

    /// Returns false when the same rule already exists.
    @discardableResult
    func addAdRule(host: String, selector: String) -> Bool {
        let h = PopupTrust.normalize(host)
        let sel = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, !sel.isEmpty, !adRules.contains(where: { $0.host == h && $0.selector == sel }) else { return false }
        adRules.insert(AdRule(host: h, selector: sel), at: 0)
        return true
    }

    func removeAdRule(_ id: UUID) { adRules.removeAll { $0.id == id } }

    // MARK: Trusted sites

    func isTrusted(host: String?) -> Bool {
        guard let host else { return false }
        let h = PopupTrust.normalize(host)
        return !h.isEmpty && trustedSites.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    func trust(host: String) {
        let h = PopupTrust.normalize(host)
        guard !h.isEmpty, !trustedSites.contains(h) else { return }
        trustedSites.append(h)
        trustedSites.sort()
    }

    func untrust(host: String) {
        let h = PopupTrust.normalize(host)
        trustedSites.removeAll { $0 == h }
    }

    func toggleTrust(host: String) {
        if trustedSites.contains(PopupTrust.normalize(host)) { untrust(host: host) } else { trust(host: host) }
    }
}

// MARK: - Pop-up trust

/// Decides which pop-up windows may open despite "Block Pop-ups & Redirects":
/// well-known sign-in providers, plus any site the person marked "Trust This Site".
enum PopupTrust {
    /// Hosts that only ever serve sign-in / consent screens.
    private static let authHosts: Set<String> = [
        "accounts.google.com", "accounts.youtube.com",
        "appleid.apple.com", "idmsa.apple.com", "id.apple.com",
        "login.microsoftonline.com", "login.live.com", "login.microsoft.com"
    ]
    /// Shared hosts where only the sign-in / OAuth paths count.
    private static let authPaths: [(host: String, fragment: String)] = [
        ("github.com", "/login"), ("facebook.com", "/dialog"), ("facebook.com", "/login"),
        ("discord.com", "/oauth2"), ("api.twitter.com", "/oauth"), ("twitter.com", "/i/oauth2"),
        ("x.com", "/i/oauth2"), ("linkedin.com", "/oauth"), ("slack.com", "/oauth")
    ]

    /// Exposed so the injected guard script can allow the same sign-in popups.
    static var scriptAuthHosts: [String] { Array(authHosts) }
    static var scriptAuthPaths: [[String]] { authPaths.map { [$0.host, $0.fragment] } }

    static func normalize(_ host: String) -> String {
        var h = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    private static func matches(_ host: String, _ target: String) -> Bool {
        host == target || host.hasSuffix("." + target)
    }

    /// `popupURL` is nil / about:blank for a bare `window.open()`; then only the opener's trust counts.
    static func isTrusted(popupURL: URL?, openerHost: String?) -> Bool {
        let store = BrowserSettingsStore.shared
        if store.isTrusted(host: openerHost) { return true }
        guard let url = popupURL, let rawHost = url.host, !rawHost.isEmpty else { return false }
        let host = normalize(rawHost)
        if authHosts.contains(where: { matches(host, $0) }) { return true }
        if authPaths.contains(where: { matches(host, $0.host) && url.path.lowercased().contains($0.fragment) }) { return true }
        return store.isTrusted(host: host)
    }
}

// MARK: - Ad Blocker

/// Compiles a WKContentRuleList (network blocks for common ad/tracker
/// hosts + cosmetic hiding of common ad containers) and attaches it to
/// the web view's content controller.
@MainActor
enum AdBlocker {
    private static let identifier = "RSAdBlockRules2"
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
        "googletagmanager.com", "hotjar.com", "adcolony.com", "unityads.unity3d.com",
        // More pop-up / push-style / native ad networks
        "adskeeper.com", "lentainform.com", "popadscdn.net", "exosrv.com",
        "trafficstars.com", "richads.com", "hilltopads.com", "adsco.re",
        "cpmrevenuegate.com", "highcpmrevenuegate.com", "effectiveratecpm.com",
        "profitableratecpm.com", "alwingulla.com", "iclickcdn.com",
        "onclickmega.com", "onclickprediction.com", "onclckmn.com",
        "adtng.com", "serving-sys.com", "adsrvr.org", "casalemedia.com",
        "bidswitch.net", "smaato.net", "inmobi.com", "mopub.com",
        "applovin.com", "vungle.com", "chartboost.com", "ironsrc.com"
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
    private static func json(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value))
            .map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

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
          var TRUSTED = __TRUSTED__, AUTH_HOSTS = __AUTH_HOSTS__, AUTH_PATHS = __AUTH_PATHS__;
          function norm(h) { h = (h || '').toLowerCase(); return h.indexOf('www.') === 0 ? h.slice(4) : h; }
          function m(h, t) { return h === t || h.endsWith('.' + t); }
          function openerTrusted() {
            var hs = [location.hostname];
            try { hs.push(top.location.hostname); } catch (e) {}
            return hs.some(function (h) { h = norm(h); return TRUSTED.some(function (t) { return m(h, t); }); });
          }
          function allowedURL(u) {
            try {
              var x = new URL(u, location.href), h = norm(x.hostname), p = x.pathname.toLowerCase();
              if (isAd(x.href)) return false;
              return AUTH_HOSTS.some(function (a) { return m(h, a); })
                || AUTH_PATHS.some(function (a) { return m(h, a[0]) && p.indexOf(a[1]) >= 0; })
                || TRUSTED.some(function (t) { return m(h, t); });
            } catch (e) { return false; }
          }
          var realOpen = window.open;
          window.open = function (u) {
            try {
              if (u && /^(blob|data):/i.test(String(u))) return realOpen.apply(window, arguments);
              if (u ? allowedURL(u) || (openerTrusted() && !isAd(u)) : openerTrusted()) return realOpen.apply(window, arguments);
            } catch (e) {}
            return null;
          };
          var realClick = HTMLAnchorElement.prototype.click;
          HTMLAnchorElement.prototype.click = function () {
            // <a download href=blob:...> (often with target=_blank) is a file save, not a pop-under.
            if (this.hasAttribute('download') || /^(blob|data):/i.test(this.href)) {
              if (this.target === '_blank') this.removeAttribute('target');
              return realClick.apply(this, arguments);
            }
            if (!isAd(this.href) && (openerTrusted() || allowedURL(this.href))) return realClick.apply(this, arguments);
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
        """#
        .replacingOccurrences(of: "__DOMAINS__", with: domains)
        .replacingOccurrences(of: "__TRUSTED__", with: json(BrowserSettingsStore.shared.trustedSites))
        .replacingOccurrences(of: "__AUTH_HOSTS__", with: json(PopupTrust.scriptAuthHosts))
        .replacingOccurrences(of: "__AUTH_PATHS__", with: json(PopupTrust.scriptAuthPaths))
    }

    /// Domain lists can't keep up with in-page "push notification" ads (the toast-style cards with a thumbnail,
    /// a headline, a close button and a small "Ad" tag): networks serve them from throwaway domains. This
    /// finds them by what they look like instead. Injected in every frame, document start.
    ///  - top frame: a fixed / sticky, toast-sized element that contains a leaf labelled "Ad" / "إعلان" / ... is removed
    ///  - ad iframe: if the label is inside a small frame, the frame blanks itself and asks its parent to remove it
    ///  - Shadow DOM (closed roots are forced open so they can be scanned)
    private static let toastKillerScript = #"""
    (function () {
      if (window.__rsToast) return; window.__rsToast = true;
      var LABEL = /^(ad|ads|advert|advertisement|sponsored|promoted|إعلان|اعلان|إعلانات|اعلانات|広告|anuncio|publicité|publicite|werbung|reklam|реклама)$/i;
      var SAFE_FRAME = /(^|\.)(youtube|youtube-nocookie|vimeo|dailymotion|twitch|facebook|netflix)\./i;
      var inFrame = false; try { inFrame = window.top !== window; } catch (e) { inFrame = true; }
      var seen = new WeakSet(), queue = [], timer = 0, observed = new WeakSet();

      function isLabel(el) {
        if (el.nodeType !== 1 || el.children.length) return false;
        var t = (el.textContent || '').trim();
        return t.length > 0 && t.length <= 14 && LABEL.test(t);
      }
      function up(n) { var p = n.parentNode; return p && p.host ? p.host : p; }   // crosses shadow roots
      function fixedChain(el) {
        var out = [], n = el;
        while (n && n.nodeType === 1 && n !== document.documentElement && n !== document.body) {
          try { var pos = getComputedStyle(n).position; if (pos === 'fixed' || pos === 'sticky') out.push(n); } catch (e) {}
          n = up(n);
        }
        return out;   // innermost -> outermost
      }
      function toastSized(el) {
        var r = el.getBoundingClientRect();
        return r.height >= 36 && r.height <= 320 && r.width >= 160 && r.width <= innerWidth * 1.02;
      }
      function kill(el) {
        try { el.style.setProperty('display', 'none', 'important'); } catch (e) {}
        try { el.remove(); } catch (e) {}
      }
      function handle(label) {
        if (seen.has(label)) return; seen.add(label);
        var chain = fixedChain(label);
        for (var i = chain.length - 1; i >= 0; i--) {            // prefer the outermost toast-sized fixed box
          if (toastSized(chain[i])) { kill(chain[i]); return; }
        }
        if (inFrame && !SAFE_FRAME.test(location.hostname) && !document.querySelector('video') &&
            innerHeight <= 340 && innerWidth >= 160) {
          document.documentElement.style.setProperty('display', 'none', 'important');
          try { parent.postMessage({ __rsAdKill: 1 }, '*'); } catch (e) {}
        }
      }
      function scan(root) {
        var list = root.querySelectorAll ? root.querySelectorAll('*') : [];
        var n = Math.min(list.length, 2000);
        for (var i = 0; i < n; i++) {
          var el = list[i];
          if (el.shadowRoot) { watch(el.shadowRoot); scan(el.shadowRoot); }
          if (isLabel(el)) handle(el);
        }
        if (root.nodeType === 1) {
          if (root.shadowRoot) { watch(root.shadowRoot); scan(root.shadowRoot); }
          if (isLabel(root)) handle(root);
        }
      }
      function flush() {
        timer = 0;
        var items = queue; queue = [];
        for (var i = 0; i < items.length; i++) { try { scan(items[i]); } catch (e) {} }
      }
      function schedule(node) {
        queue.push(node);
        if (!timer) timer = setTimeout(flush, 120);
      }
      function watch(root) {
        if (observed.has(root)) return; observed.add(root);
        new MutationObserver(function (muts) {
          for (var i = 0; i < muts.length; i++) {
            var m = muts[i];
            if (m.type === 'characterData') { if (m.target.parentNode) schedule(m.target.parentNode); continue; }
            for (var j = 0; j < m.addedNodes.length; j++) if (m.addedNodes[j].nodeType === 1) schedule(m.addedNodes[j]);
          }
        }).observe(root, { childList: true, subtree: true, characterData: true });
      }

      // Closed shadow roots can't be scanned: open them.
      try {
        var realAttach = Element.prototype.attachShadow;
        Element.prototype.attachShadow = function (init) {
          var r = realAttach.call(this, Object.assign({}, init, { mode: 'open' }));
          try { watch(r); } catch (e) {}
          return r;
        };
      } catch (e) {}

      // An ad iframe reports itself; find it here (or pass it further up) and remove it with its fixed wrapper.
      window.addEventListener('message', function (e) {
        if (!e.data || !e.data.__rsAdKill) return;
        var frames = document.querySelectorAll('iframe'), hit = null;
        for (var i = 0; i < frames.length; i++) if (frames[i].contentWindow === e.source) { hit = frames[i]; break; }
        if (hit) {
          var chain = fixedChain(hit);
          kill(chain.length ? chain[chain.length - 1] : hit);
        } else if (inFrame) {
          try { parent.postMessage({ __rsAdKill: 1 }, '*'); } catch (x) {}
        }
      });

      watch(document);
      if (document.readyState !== 'loading') schedule(document.documentElement);
      document.addEventListener('DOMContentLoaded', function () { schedule(document.documentElement); });
      setInterval(function () { if (document.body) schedule(document.body); }, 2500);   // catches text set after insertion
    })();
    """#

    /// Hides the elements marked with "Mark as Ad". Installed even when the ad blocker is off:
    /// the person asked for these explicitly. Main frame only; one <style> so a bad selector can't break the rest.
    private static func userRulesScript() -> String {
        let rules = BrowserSettingsStore.shared.adRules.map { ["host": $0.host, "selector": $0.selector] }
        guard !rules.isEmpty else { return "" }
        return #"""
        (function () {
          if (window.__rsUserRules) return; window.__rsUserRules = true;
          var RULES = __RULES__;
          function norm(h) { h = (h || '').toLowerCase(); return h.indexOf('www.') === 0 ? h.slice(4) : h; }
          var h = norm(location.hostname);
          var sels = RULES.filter(function (r) { return h === r.host || h.endsWith('.' + r.host); })
                          .map(function (r) { return r.selector; });
          if (!sels.length) return;
          var css = sels.map(function (s) { return s + '{display:none!important}'; }).join('\n');
          function inject() {
            if (document.getElementById('__rsUserCSS')) return;
            var st = document.createElement('style'); st.id = '__rsUserCSS'; st.textContent = css;
            (document.head || document.documentElement).appendChild(st);
          }
          inject();
          document.addEventListener('DOMContentLoaded', inject);
          try { new MutationObserver(inject).observe(document.documentElement, { childList: true }); } catch (e) {}
        })();
        """#.replacingOccurrences(of: "__RULES__", with: json(rules))
    }

    /// Element picker for "Mark as Ad". Run with callAsyncJavaScript: resolves with
    /// { selector, host, tag, preview } when the person taps Hide, or null when they cancel.
    /// Tap an element to highlight it (a fixed pop-up card is selected as a whole), "Larger" widens
    /// the selection to its parent, "Hide" confirms.
    static let pickerScript = #"""
    if (window.__rsPickerActive) { return null; }
    window.__rsPickerActive = true;
    return new Promise(function (resolve) {
      var target = null, raf = 0;
      var box = document.createElement('div');
      box.style.cssText = 'position:fixed;display:none;pointer-events:none;box-sizing:border-box;z-index:2147483646;' +
        'border:2px solid #ff3b30;background:rgba(255,59,48,.18);border-radius:4px;';
      var bar = document.createElement('div');
      bar.style.cssText = 'position:fixed;left:12px;right:12px;bottom:calc(env(safe-area-inset-bottom,0px) + 14px);' +
        'z-index:2147483647;display:flex;gap:8px;align-items:center;justify-content:center;padding:10px;border-radius:18px;' +
        'background:rgba(20,20,24,.95);color:#fff;font:600 14px -apple-system,system-ui,sans-serif;' +
        'box-shadow:0 6px 24px rgba(0,0,0,.5);';
      var label = document.createElement('div');
      label.textContent = 'Tap the ad';
      label.style.cssText = 'flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;opacity:.85;';
      function btn(text, bg) {
        var b = document.createElement('button');
        b.textContent = text;
        b.style.cssText = 'all:unset;box-sizing:border-box;padding:9px 14px;border-radius:12px;font:600 14px -apple-system,system-ui,sans-serif;' +
          'color:#fff;background:' + bg + ';';
        return b;
      }
      var up = btn('Larger', 'rgba(255,255,255,.16)'), hide = btn('Hide', '#ff3b30'), cancel = btn('Cancel', 'rgba(255,255,255,.16)');
      bar.appendChild(label); bar.appendChild(up); bar.appendChild(hide); bar.appendChild(cancel);
      document.documentElement.appendChild(box);
      document.documentElement.appendChild(bar);

      function esc(s) { return (window.CSS && CSS.escape) ? CSS.escape(s) : String(s).replace(/[^\w-]/g, '\\$&'); }
      function stableClass(c) { return /^[A-Za-z_-][\w-]{1,30}$/.test(c) && !/\d{3,}/.test(c) && !/^(active|hover|focus|open|show|hide|visible|ng-|css-)/.test(c); }
      function unique(sel) { try { return document.querySelectorAll(sel).length === 1; } catch (e) { return false; } }
      function simple(el) {
        var tag = el.tagName.toLowerCase();
        if (el.id && /^[A-Za-z][\w-]{2,40}$/.test(el.id) && !/\d{4,}/.test(el.id)) {
          var byId = '#' + esc(el.id); if (unique(byId)) return byId;
        }
        if (tag === 'iframe') {
          try { var u = new URL(el.getAttribute('src') || '', location.href);
            if (u.hostname && u.hostname !== location.hostname) return 'iframe[src*="' + u.hostname + '"]';
          } catch (e) {}
        }
        var cls = [].slice.call(el.classList).filter(stableClass).slice(0, 3);
        return tag + cls.map(function (c) { return '.' + esc(c); }).join('');
      }
      function selectorFor(el) {
        var first = simple(el);
        if (unique(first) || first.indexOf('iframe[src*=') === 0) return first;
        var path = [], n = el;
        for (var depth = 0; n && n.nodeType === 1 && n !== document.body && depth < 6; depth++) {
          var part = simple(n), parent = n.parentElement;
          if (parent && part.charAt(0) !== '#') {
            var same = [].filter.call(parent.children, function (c) { return c.tagName === n.tagName; });
            if (same.length > 1) part += ':nth-of-type(' + (same.indexOf(n) + 1) + ')';
          }
          path.unshift(part);
          var sel = path.join(' > ');
          if (unique(sel)) return sel;
          n = parent;
        }
        return path.join(' > ');
      }
      function pickBest(el) {   // a fixed pop-up card is hidden as a whole, not just the picture inside it
        var best = null, n = el;
        while (n && n.nodeType === 1 && n !== document.body && n !== document.documentElement) {
          try {
            var pos = getComputedStyle(n).position;
            if (pos === 'fixed' || pos === 'sticky') {
              var r = n.getBoundingClientRect();
              if (r.width <= innerWidth * 1.02 && r.height <= innerHeight * 0.6) best = n;
            }
          } catch (e) {}
          n = n.parentElement;
        }
        return best || el;
      }
      function draw() {
        if (target && target.isConnected) {
          var r = target.getBoundingClientRect();
          box.style.display = 'block';
          box.style.left = r.left + 'px'; box.style.top = r.top + 'px';
          box.style.width = r.width + 'px'; box.style.height = r.height + 'px';
        } else { box.style.display = 'none'; }
        raf = requestAnimationFrame(draw);
      }
      function describe() {
        if (!target) { label.textContent = 'Tap the ad'; return; }
        var t = target.tagName.toLowerCase(), txt = (target.textContent || '').trim().replace(/\s+/g, ' ').slice(0, 24);
        label.textContent = '<' + t + '>' + (txt ? ' ' + txt : '');
      }
      function inBar(el) { return el === bar || (el && bar.contains(el)); }
      function finish(value) {
        cancelAnimationFrame(raf);
        ['click', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'touchstart', 'touchend', 'auxclick'].forEach(function (n) {
          window.removeEventListener(n, onEvent, true);
        });
        box.remove(); bar.remove();
        window.__rsPickerActive = false;
        resolve(value);
      }
      function onEvent(e) {
        if (inBar(e.target)) return;
        e.stopImmediatePropagation();                       // the page must not react to the tap
        if (e.type === 'click' || e.type === 'auxclick') {
          e.preventDefault();                               // no navigation; scrolling still works
          var el = document.elementFromPoint(e.clientX, e.clientY);
          if (!el || inBar(el) || el === document.documentElement || el === document.body) return;
          target = pickBest(el); describe();
        }
      }
      ['click', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'touchstart', 'touchend', 'auxclick'].forEach(function (n) {
        window.addEventListener(n, onEvent, { capture: true, passive: false });
      });
      up.addEventListener('click', function (e) {
        e.preventDefault(); e.stopPropagation();
        if (target && target.parentElement && target.parentElement !== document.body && target.parentElement !== document.documentElement) {
          target = target.parentElement; describe();
        }
      });
      hide.addEventListener('click', function (e) {
        e.preventDefault(); e.stopPropagation();
        if (!target) { label.textContent = 'Tap the ad first'; return; }
        var sel = selectorFor(target), tag = target.tagName.toLowerCase();
        var preview = (target.textContent || '').trim().replace(/\s+/g, ' ').slice(0, 60);
        target.style.setProperty('display', 'none', 'important');
        finish({ selector: sel, host: location.hostname, tag: tag, preview: preview });
      });
      cancel.addEventListener('click', function (e) { e.preventDefault(); e.stopPropagation(); finish(null); });
      draw();
    });
    """#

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

    /// Makes pages believe they are always visible, so sites don't pause media
    /// on `visibilitychange` when the app goes to the background.
    private static let backgroundMediaScript = #"""
    (function () {
      if (window.__rsBgMedia) return; window.__rsBgMedia = true;
      try {
        Object.defineProperty(document, 'hidden', { get: function () { return false; }, configurable: true });
        Object.defineProperty(document, 'visibilityState', { get: function () { return 'visible'; }, configurable: true });
        Object.defineProperty(document, 'webkitHidden', { get: function () { return false; }, configurable: true });
        Object.defineProperty(document, 'webkitVisibilityState', { get: function () { return 'visible'; }, configurable: true });
      } catch (e) {}
      ['visibilitychange', 'webkitvisibilitychange', 'pagehide', 'freeze'].forEach(function (n) {
        window.addEventListener(n, function (e) { e.stopImmediatePropagation(); }, true);
        document.addEventListener(n, function (e) { e.stopImmediatePropagation(); }, true);
      });
    })();
    """#

    static func apply(to controller: WKUserContentController, enabled: Bool) async {
        controller.removeAllContentRuleLists()
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: blobKeepAliveScript,
                                              injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false))
        if BrowserSettingsStore.shared.backgroundPlayback {
            controller.addUserScript(WKUserScript(source: backgroundMediaScript,
                                                  injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false))
        }
        UserScriptManager.shared.injectScripts(into: controller)
        let marked = userRulesScript()
        if !marked.isEmpty {
            controller.addUserScript(WKUserScript(source: marked,
                                                  injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true))
        }
        guard enabled else { return }
        controller.addUserScript(WKUserScript(source: guardScript(),
                                              injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false))
        controller.addUserScript(WKUserScript(source: toastKillerScript,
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
enum BS {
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

struct BSRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background(configuration.isPressed ? Color.white.opacity(0.06) : Color.clear)
    }
}

struct BSCard<Content: View>: View {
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

struct BSDivider: View {
    var body: some View {
        Rectangle().fill(BS.divider).frame(height: 1).padding(.leading, 14)
    }
}

struct BSSection<Content: View>: View {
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
struct BSScreen<Trailing: View, Content: View>: View {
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
    init(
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

struct BSIconTile: View {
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
struct BSLetterTile: View {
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

struct BSToggleRow: View {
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

struct BSNavRow: View {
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

struct BSActionRow: View {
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

struct BSEmpty: View {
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
    /// Export currently running (spinner on its row).
    @State private var exporting: PageExportKind?
    /// Finished capture / PDF, shown in PageExportResultView.
    @State private var exportResult: PageExportOutput?
    @State private var exportError: String?
    @State private var choosePDFStyle = false

    private var nothingToClean: Bool {
        !(options.cache || options.cookies || options.siteData || options.history)
    }

    var body: some View {
        NavigationStack {
            BSScreen(
                eyebrow: "SETTINGS · BROWSER",
                title: "Browser",
                backLabel: "Done",
                backSymbol: "chevron.down",
                onBack: { isPresented = false }
            ) {
                // What you're looking at right now
                currentPageSection
                pageExportSection
                // How pages load and play
                browsingSection
                BrowserLocalPlayerSection()          // Media Player (BrowserLocalPlayer.swift)
                // Blocking
                privacySection
                trustedSection
                adRulesSection
                // Your stuff
                librarySection
                extensionSection
                // Tools + housekeeping
                developerSection
                cleanerSection
            }
            .confirmationDialog("Clean selected browser data?", isPresented: $confirmClean, titleVisibility: .visible) {
                Button("Clean", role: .destructive) { runClean() }
                Button("Cancel", role: .cancel) {}
            }
            .bookmarkImporter(isPresented: $showImport)
            .confirmationDialog("Export Page as PDF", isPresented: $choosePDFStyle, titleVisibility: .visible) {
                Button("Single Page (as on screen)") { runExport(.pdfSingle) }
                Button(Locale.current.measurementSystem == .us ? "Printable Pages (Letter)" : "Printable Pages (A4)") {
                    runExport(.pdfPaged)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("One long page keeps the layout exactly as you see it. Printable pages split it for printing.")
            }
            .alert("Export Failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportError ?? "")
            }
            .sheet(item: $exportResult) { result in
                PageExportResultView(fileURL: result.url, kind: result.kind)
            }
        }
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
    }

    // MARK: Sections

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

            BSActionRow(
                title: store.isTrusted(host: url?.host) ? "Remove Trust" : "Trust This Site",
                color: store.isTrusted(host: url?.host) ? BS.red : BS.link,
                isDisabled: url?.host == nil
            ) {
                if let host = url?.host {
                    store.toggleTrust(host: host)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }

            BSDivider()

            BSActionRow(title: "Find on Page", isDisabled: url == nil) {
                isPresented = false
                // After the sheet is gone, so the find field can take the keyboard.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { viewModel.showFindOnPage() }
            }

            BSDivider()

            BSActionRow(title: "New Tab") {
                viewModel.newTab()
                isPresented = false
            }
        }
    }

    private var pageExportSection: some View {
        let ready = viewModel.canExportPage
        let busy = exporting != nil
        return BSSection(
            title: "Page Export",
            footer: ready
                ? "Captures are saved to Library › Downloads. Share or save them to Photos from the preview."
                : "Open a web page to capture or export it."
        ) {
            BSExportRow(
                symbol: "camera.viewfinder",
                title: "Capture Current Page",
                subtitle: "Screenshot of what's on screen",
                isBusy: exporting == .visible,
                isDisabled: !ready || busy
            ) { runExport(.visible) }

            BSDivider()

            BSExportRow(
                symbol: "arrow.up.and.down.text.horizontal",
                color: BS.purple,
                title: "Capture Scrolling",
                subtitle: "The whole page as one tall image",
                isBusy: exporting == .scrolling,
                isDisabled: !ready || busy
            ) { runExport(.scrolling) }

            BSDivider()

            BSExportRow(
                symbol: "doc.richtext.fill",
                color: BS.red,
                title: "Export Page as PDF",
                subtitle: "One long page or printable pages",
                isBusy: exporting == .pdfSingle || exporting == .pdfPaged,
                isDisabled: !ready || busy
            ) { choosePDFStyle = true }
        }
    }

    private var browsingSection: some View {
        BSSection(title: "Browsing") {
            BSToggleRow(title: "Request Desktop Site", isOn: $store.desktopMode)
            BSDivider()
            BSToggleRow(title: "JavaScript", isOn: $store.javaScriptEnabled)
            BSDivider()
            BSToggleRow(
                title: "Link Previews",
                detail: "Touch and hold a link to preview the page",
                isOn: $store.linkPreviews
            )
            BSDivider()
            BSToggleRow(
                title: "Background Playback",
                detail: "Keep audio and video playing when you leave the app",
                isOn: $store.backgroundPlayback
            )
            BSDivider()
            BSToggleRow(
                title: "Compatible Downloads",
                detail: "Use the browser's own download. Fixes blocked links, but no 4-part speedup",
                isOn: $store.webKitFirstDownloads
            )
        }
    }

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

    private var trustedSection: some View {
        BSSection(
            title: "Trusted Sites",
            footer: "Pop-ups from these sites open in a window instead of being blocked. Google, Apple and Microsoft sign-in windows are always allowed."
        ) {
            if store.trustedSites.isEmpty {
                Text("No trusted sites yet. Use \"Trust This Site\" under Current Page.")
                    .font(.system(size: 14))
                    .foregroundColor(BS.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(Array(store.trustedSites.enumerated()), id: \.element) { index, site in
                    if index > 0 { BSDivider() }
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 15))
                            .foregroundColor(BS.link)
                        Text(site)
                            .font(.system(size: 17))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            store.untrust(host: site)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.system(size: 20))
                                .foregroundColor(BS.red)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
            }
        }
    }

    private var adRulesSection: some View {
        BSSection(
            title: "Hidden Elements",
            footer: "Elements you marked with More › Mark as Ad. They stay hidden every time you visit that site."
        ) {
            if store.adRules.isEmpty {
                Text("Nothing hidden yet. Open a page and use More › Mark as Ad.")
                    .font(.system(size: 14))
                    .foregroundColor(BS.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(Array(store.adRules.enumerated()), id: \.element.id) { index, rule in
                    if index > 0 { BSDivider() }
                    HStack(spacing: 12) {
                        Image(systemName: "eye.slash.fill")
                            .font(.system(size: 15))
                            .foregroundColor(BS.purple)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rule.host)
                                .font(.system(size: 17))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Text(rule.selector)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(BS.tertiary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            store.removeAdRule(rule.id)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.system(size: 20))
                                .foregroundColor(BS.red)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
            }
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

            BSToggleRow(title: "Save History", isOn: $store.saveHistory)

            BSDivider()

            NavigationLink {
                BrowserBookmarksPage(folderID: nil, onOpen: open)
            } label: {
                BSNavRow(symbol: "bookmark.fill", color: BS.purple, title: "Bookmarks",
                         subtitle: "\(marks) bookmark\(marks == 1 ? "" : "s") · \(folders) folder\(folders == 1 ? "" : "s")")
            }
            .buttonStyle(BSRowButtonStyle())

            BSDivider()

            Button { showImport = true } label: {
                BSNavRow(symbol: "square.and.arrow.down.fill", title: "Import Bookmarks",
                         subtitle: "HTML file · folders supported")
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

            NavigationLink {
                UserScriptsPage()
            } label: {
                let scripts = UserScriptManager.shared.scripts
                BSNavRow(symbol: "curlybraces", color: BS.purple, title: "User Scripts",
                         subtitle: "\(scripts.filter(\.enabled).count) of \(scripts.count) enabled")
            }
            .buttonStyle(BSRowButtonStyle())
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

    private var developerSection: some View {
        BSSection(title: "Developer") {
            BSToggleRow(
                title: "Hide Inspector",
                detail: "Hides the floating DevTools button and turns inspection off",
                isOn: $store.hideInspector
            )
            BSDivider()
            BSToggleRow(
                title: "Addon Playground",
                detail: "Adds a Playground tab to the inspector: record requests and pin them as addon steps",
                isOn: $store.playgroundEnabled
            )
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

    private func runExport(_ kind: PageExportKind) {
        guard exporting == nil else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        exporting = kind
        Task { @MainActor in
            defer { exporting = nil }
            do {
                let url = try await viewModel.exportPage(kind)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                exportResult = PageExportOutput(url: url, kind: kind)
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                exportError = error.localizedDescription
            }
        }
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
