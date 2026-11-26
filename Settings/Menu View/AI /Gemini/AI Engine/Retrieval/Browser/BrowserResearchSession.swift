//
//  BrowserResearchSession.swift
//  Retrieval / Browser — Grim's own WebKit browser engine, driven by the research agent.
//
//  One WKWebView, used one page at a time:
//  • Visible mode   the web view is shown in the chat's research panel; the user watches it
//                   search and read, and can stop it.
//  • Background     the same web view stays off-screen.
//
//  Safety: a non-persistent data store (no cookies, logins or history shared with the user's
//  browser tabs), every navigation checked by URLValidator, a content rule list that blocks
//  private-network requests (and images/media/fonts in background mode), no pop-ups, no downloads,
//  per-page timeout, and a stop at any CAPTCHA, consent or login page.
//

import Foundation
import WebKit
import SwiftUI

struct BrowserReadPage: Sendable, Equatable {
    var requestedURL: URL
    var finalURL: URL
    var title: String
    var text: String
    var published: String?
    var modified: String?
    var humanCheck: Bool
    var loginWall: Bool
}

enum BrowserResearchError: LocalizedError, Equatable {
    case blocked(String)
    case timeout
    case loadFailed(String)
    case humanCheck(String)
    case consentRequired(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .blocked(let m):          return m
        case .timeout:                 return "The page took too long to load."
        case .loadFailed(let m):       return "The page didn’t load (\(m))."
        case .humanCheck(let host):    return "\(host) asked for a human check (CAPTCHA). Grim doesn’t bypass these. Open it in the browser yourself if you want to continue."
        case .consentRequired(let h):  return "\(h) showed a cookie/consent page. Grim doesn’t accept it on your behalf (its research browser keeps no cookies), so it switched to DuckDuckGo."
        case .cancelled:               return "Stopped."
        }
    }
}

@MainActor
final class BrowserResearchSession: NSObject, ObservableObject, WKNavigationDelegate {
    static let shared = BrowserResearchSession()

    // What the research panel shows.
    @Published private(set) var isActive = false
    @Published private(set) var isVisibleMode = false
    @Published private(set) var currentURL: URL?
    @Published private(set) var currentTitle = ""
    @Published private(set) var statusText = ""
    @Published private(set) var pagesRead: [URL] = []

    private(set) var webView: WKWebView!
    private let validator = URLValidator()
    private var pending: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var ruleLists: [Bool: WKContentRuleList] = [:]     // key: blockHeavyResources
    private var offscreenHost: UIView?

    override init() {
        super.init()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.allowsInlineMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        webView.navigationDelegate = self
        webView.allowsLinkPreview = false
        webView.isOpaque = false
        webView.backgroundColor = .black
    }

    // MARK: Session

    func begin(visible: Bool) async {
        isActive = true
        isVisibleMode = visible
        pagesRead = []
        statusText = ""
        await installRules(blockHeavy: !visible)
        // Off-screen until the research panel (visible mode) moves it on screen. Callers without a
        // panel, such as Automation Lab, still get a web view that is in a window and renders normally.
        attachOffscreen()
    }

    func end() {
        cancelPending(BrowserResearchError.cancelled)
        webView.stopLoading()
        isActive = false
        statusText = ""
        currentTitle = ""
        currentURL = nil
        webView.loadHTMLString("<html><body style='background:#000'></body></html>", baseURL: nil)
    }

    func stop() { end() }

    // MARK: Loading

    /// Loads `url` and waits for it to finish (or fail / time out).
    func load(_ url: URL, timeout: TimeInterval = 14, status: String) async throws {
        guard isActive else { throw BrowserResearchError.cancelled }
        if case .failure(let r) = await validator.validateResolving(url) {
            throw BrowserResearchError.blocked(r.errorDescription ?? "Blocked address")
        }
        cancelPending(BrowserResearchError.cancelled)
        statusText = status
        currentURL = url
        currentTitle = url.host ?? ""
        if webView.window == nil { attachOffscreen() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                pending = c
                webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout))
                timeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    self?.webView.stopLoading()
                    self?.cancelPending(BrowserResearchError.timeout)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.webView.stopLoading(); self?.cancelPending(BrowserResearchError.cancelled) }
        }
        // Let client-side rendering settle a moment (news sites often fill content after load).
        try? await Task.sleep(nanoseconds: 700_000_000)
        currentTitle = webView.title ?? currentTitle
        currentURL = webView.url ?? url
    }

    func evaluate(_ script: String) async -> String? {
        await withCheckedContinuation { c in
            webView.evaluateJavaScript(script) { result, _ in c.resume(returning: result as? String) }
        }
    }

    /// Loads a page and extracts its readable text with the page-reader script.
    func read(_ url: URL, status: String) async throws -> BrowserReadPage {
        try await load(url, status: status)
        guard let json = await evaluate(Self.readerScript), let data = json.data(using: .utf8),
              let r = try? JSONDecoder().decode(ReaderResult.self, from: data) else {
            throw BrowserResearchError.loadFailed("couldn’t read the page")
        }
        let final = webView.url ?? url
        if SearchResultDecoder.looksLikeConsentWall(final) { throw BrowserResearchError.consentRequired(final.host ?? "The site") }
        let page = BrowserReadPage(requestedURL: url, finalURL: final, title: r.title, text: r.text,
                                   published: r.published, modified: r.modified,
                                   humanCheck: r.challenge || SearchResultDecoder.looksLikeHumanCheck(title: r.title, text: r.text, url: final),
                                   loginWall: r.login)
        if page.humanCheck { throw BrowserResearchError.humanCheck(final.host ?? "The site") }
        pagesRead.append(final)
        return page
    }

    private struct ReaderResult: Decodable {
        var title: String
        var text: String
        var published: String?
        var modified: String?
        var challenge: Bool
        var login: Bool
    }

    // MARK: Navigation policy

    // Async delegate variants (iOS 15+) avoid completion-handler signature drift between SDKs.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard let url = action.request.url else { return (.cancel, preferences) }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" { return (.allow, preferences) }
        // No pop-ups / new windows, only checked https destinations.
        guard action.targetFrame != nil, scheme == "https", validator.isAllowed(url) else { return (.cancel, preferences) }
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        // Never download files.
        response.canShowMIMEType ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishPending(nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishPending(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishPending(error)
    }

    private func finishPending(_ error: Error?) {
        guard let c = pending else { return }
        if let ns = error as NSError?, ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return } // superseded load
        pending = nil
        timeoutTask?.cancel()
        if let error { c.resume(throwing: BrowserResearchError.loadFailed(error.localizedDescription)) } else { c.resume() }
    }

    private func cancelPending(_ error: Error) {
        guard let c = pending else { return }
        pending = nil
        timeoutTask?.cancel()
        c.resume(throwing: error)
    }

    // MARK: Hosting

    /// Background mode keeps the web view in the window but off-screen, so pages lay out and render normally.
    private func attachOffscreen() {
        guard webView.window == nil || webView.superview === offscreenHost else { return }
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let host = offscreenHost ?? UIView(frame: CGRect(x: -10_000, y: 0, width: 390, height: 844))
        host.isUserInteractionEnabled = false
        host.clipsToBounds = true
        if host.superview == nil { window.addSubview(host) }
        offscreenHost = host
        if webView.superview !== host {
            webView.removeFromSuperview()
            webView.frame = host.bounds
            host.addSubview(webView)
        }
    }

    /// Called by the research panel to show the live web view on screen.
    func host(in container: UIView) {
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(webView)
    }

    // MARK: Content rules (block private-network requests; lighter pages in background)

    private func installRules(blockHeavy: Bool) async {
        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        if let cached = ruleLists[blockHeavy] { controller.add(cached); return }
        // WebKit's url-filter has no alternation, so each private range is its own rule.
        let privatePrefixes = [#"localhost"#, #"127\."#, #"10\."#, #"192\.168\."#, #"169\.254\."#, #"172\.1[6-9]\."#,
                               #"172\.2[0-9]\."#, #"172\.3[01]\."#, #"0\."#, #"\["#]
        var rules: [[String: Any]] = privatePrefixes.map {
            ["trigger": ["url-filter": "^https?://" + $0], "action": ["type": "block"]]
        }
        rules.append(["trigger": ["url-filter": "^http:"], "action": ["type": "block"]])
        if blockHeavy {
            rules.append(["trigger": ["url-filter": ".*", "resource-type": ["image", "media", "font"]], "action": ["type": "block"]])
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules), let json = String(data: data, encoding: .utf8) else { return }
        let id = "grim.research.\(blockHeavy ? "light" : "full")"
        let list: WKContentRuleList? = await withCheckedContinuation { c in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { list, _ in
                c.resume(returning: list)
            }
        }
        if let list {
            ruleLists[blockHeavy] = list
            controller.add(list)
        }
    }

    // MARK: Reader script

    /// Collects visible paragraph-level text (hidden elements are skipped, so text hidden from
    /// people can't be slipped to the model), plus stated dates and bot-check / login signals.
    static let readerScript = """
    (() => {
      const meta = n => { const m = document.querySelector(`meta[property="${n}"],meta[name="${n}"],meta[itemprop="${n}"]`); return m ? (m.content || null) : null; };
      let published = meta('article:published_time') || meta('og:published_time') || meta('datePublished') || meta('date')
        || meta('pubdate') || meta('parsely-pub-date') || meta('dc.date') || meta('publish-date');
      if (!published) { const t = document.querySelector('article time[datetime], time[pubdate], time[datetime]'); if (t) published = t.getAttribute('datetime'); }
      if (!published) {
        for (const s of document.querySelectorAll('script[type="application/ld+json"]')) {
          try { const j = JSON.parse(s.textContent); const arr = Array.isArray(j) ? j : (j['@graph'] || [j]);
                for (const o of arr) { if (o && o.datePublished) { published = o.datePublished; break; } } } catch (e) {}
          if (published) break;
        }
      }
      const modified = meta('article:modified_time') || meta('og:updated_time') || meta('dateModified');
      const visible = el => { if (!el.offsetParent && getComputedStyle(el).position !== 'fixed') return false;
        const cs = getComputedStyle(el); return cs.visibility !== 'hidden' && cs.display !== 'none' && parseFloat(cs.opacity || '1') > 0.05
          && parseFloat(cs.fontSize || '16') > 4; };
      const root = document.querySelector('article') || document.querySelector('main') || document.querySelector('[role=main]') || document.body;
      const skip = 'nav,footer,aside,header nav,form,[role=navigation],[role=banner],[role=contentinfo],[aria-hidden="true"],.ad,.ads,.advert,[class*="cookie"],[id*="cookie"],[class*="newsletter"]';
      const parts = [];
      let total = 0;
      root.querySelectorAll('h1,h2,h3,p,li,td,th,blockquote,pre,dd,figcaption').forEach(el => {
        if (total > 24000 || el.closest(skip) || !visible(el)) return;
        const t = (el.innerText || '').trim(); if (t.length < 2) return;
        parts.push(t); total += t.length;
      });
      let text = parts.join('\\n');
      if (text.length < 300 && document.body) text = (document.body.innerText || '').slice(0, 24000);
      const hay = (document.title + ' ' + text.slice(0, 2000)).toLowerCase();
      const challenge = !!document.querySelector('iframe[src*="captcha"], iframe[src*="challenge"], #challenge-form, .g-recaptcha, .h-captcha, #cf-challenge-running')
        || /captcha|unusual traffic|are you a robot|verify you are human|checking your browser|just a moment/.test(hay);
      const login = !!document.querySelector('input[type=password]') && text.length < 800;
      return JSON.stringify({ title: document.title || '', text, published, modified, challenge, login });
    })()
    """
}

// MARK: - Research panel host

struct ResearchWebViewHost: UIViewRepresentable {
    @ObservedObject var session: BrowserResearchSession

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        container.clipsToBounds = true
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        if session.webView.superview !== container { session.host(in: container) }
    }
}
