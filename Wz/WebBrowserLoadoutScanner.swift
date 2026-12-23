//
//  WebBrowserLoadoutScanner.swift
//  Grim
//
//  Created by rs on 25/07/2026.
//


//
//  WebBrowserLoadoutScanner.swift
//  Grim
//
//  Opens each mode's live meta page (Resurgence, Multiplayer) in an
//  off-screen WKWebView, reads the first 10 "/best-loadouts/{slug}" links
//  in DOM order (== current rank order on that page), then reads each of
//  those weapons' pages once: by plain HTTP, or in the same WKWebView if
//  that doesn't work. Both modes' loadouts are on the one page.
//
//  Text parsing itself is shared with WarzoneMetaScraper — this file only
//  owns getting a rendered page's text out of a WKWebView. See that file
//  for the parsing rules/regex and its caveats.
//
//  Why WKWebView and not a raw URLSession GET: this project intentionally
//  drives it through a real webview so the discovery step (top 10 slugs)
//  reads live DOM order rather than depending on a hardcoded list — if
//  wzstats reorders the meta list, this follows it automatically.
//

import Foundation
import WebKit

@MainActor
final class WebBrowserLoadoutScanner: NSObject {

    enum ScanError: Error {
        case navigationFailed(URL, Error)
        case scriptFailed(String)
        case timedOut(URL)
    }

    private let topN = 10
    private let navigationTimeout: TimeInterval = 20
    private let politeDelayNanoseconds: UInt64 = 300_000_000 // 0.3s between page loads

    private lazy var webView: WKWebView = {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        return webView
    }()

    private var navigationContinuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?

    /// Result of a full scan. `order` is each mode's live top-10 slugs, in
    /// rank order exactly as discovered on its meta page (independent of
    /// which weapon pages parsed). A mode whose meta page couldn't be read
    /// is missing from it.
    struct ScanResult {
        var order: [MetaMode: [String]] = [:]
        /// How many loadouts this scan read, per mode.
        var parsed: [MetaMode: Int] = [:]
        /// slug -> "ar", "smg"... where the meta page said it.
        var classes: [String: String] = [:]
        /// e.g. "Season 1", read from the weapon pages' Resurgence header.
        /// nil if no page yielded one.
        var season: String?
    }

    /// Discovers each mode's top 10, then visits every weapon in either list
    /// once. `found` is called after each weapon page, so what was read is
    /// already saved if iOS stops the app half way. `lastScanned` puts the
    /// weapons read longest ago first, so scans cut short still get round to
    /// all of them. One page failing doesn't drop the rest, nor that slug
    /// from `order`.
    func scan(
        lastScanned: [String: Date],
        found: @escaping @Sendable (_ slug: String, _ loadouts: [MetaMode: [WeaponAttachment]]) async -> Void
    ) async -> ScanResult {
        var result = ScanResult()
        for mode in MetaMode.allCases {
            guard let top = try? await discoverTopSlugs(mode), !top.isEmpty else { continue }
            result.order[mode] = top.map(\.slug)
            for weapon in top { result.classes[weapon.slug] = weapon.category }
        }

        var seen = Set<String>()
        let slugs = MetaMode.allCases
            .flatMap { result.order[$0] ?? [] }
            .filter { seen.insert($0).inserted }
            .enumerated()
            .sorted { a, b in
                let x = lastScanned[a.element] ?? .distantPast, y = lastScanned[b.element] ?? .distantPast
                return x != y ? x < y : a.offset < b.offset
            }
            .map(\.element)

        // Plain HTTP first: many times faster than rendering the page. The
        // web view takes over for good the first time that doesn't work.
        var plainWorks = true
        for (index, slug) in slugs.enumerated() {
            if index > 0 { try? await Task.sleep(nanoseconds: politeDelayNanoseconds) }

            var html: String?
            var loadouts: [MetaMode: [WeaponAttachment]] = [:]
            if plainWorks {
                html = try? await WarzoneMetaScraper.shared.pageHTML(slug: slug)
                if let html { loadouts = WarzoneMetaScraper.parseLoadouts(fromHTML: html, slug: slug) }
                if loadouts.isEmpty { plainWorks = false }
            }
            if loadouts.isEmpty, let url = URL(string: "https://wzstats.gg/best-loadouts/\(slug)") {
                do {
                    try await navigate(to: url)
                    let rendered = try await pageHTML()
                    html = rendered
                    loadouts = WarzoneMetaScraper.parseLoadouts(fromHTML: rendered, slug: slug)
                } catch {
                    continue   // keep whatever's cached for it
                }
            }
            guard !loadouts.isEmpty else { continue }
            if result.season == nil, let html { result.season = WarzoneMetaScraper.parseSeasonLabel(fromHTML: html) }
            // Only the lists the weapon is in: its loadout elsewhere isn't news.
            let wanted = loadouts.filter { result.order[$0.key]?.contains(slug) == true }
            for mode in wanted.keys { result.parsed[mode, default: 0] += 1 }
            await found(slug, wanted)
        }
        return result
    }

    // MARK: - Step 1: discover top-10 slugs from a meta page

    private struct TopWeapon: Decodable {
        let slug: String
        let label: String

        var category: String? {
            switch label {
            case "Assault Rifle": return "ar"
            case "SMG":           return "smg"
            case "LMG":           return "lmg"
            case "Shotgun":       return "shotgun"
            case "Sniper", "Sniper Rifle", "Marksman", "Marksman Rifle": return "sniper"
            case "Pistol":        return "pistol"
            case "Melee":         return "melee"
            default:              return nil
            }
        }
    }

    private func discoverTopSlugs(_ mode: MetaMode) async throws -> [TopWeapon] {
        try await navigate(to: mode.metaURL)
        // The class is the label nearest to the link, looked for only as far
        // up as the element that still holds this one weapon.
        let script = """
        (function() {
            var kinds = /(Assault Rifle|Marksman Rifle|Sniper Rifle|Marksman|Sniper|Shotgun|SMG|LMG|Pistol|Melee)/;
            var slugOf = function(a) {
                var m = (a.getAttribute('href') || '').match(/\\/best-loadouts\\/([^\\/?#]+)/);
                return m ? m[1] : null;
            };
            var seen = {}, out = [];
            var anchors = document.querySelectorAll('a[href*="/best-loadouts/"]');
            for (var i = 0; i < anchors.length && out.length < \(topN); i++) {
                var slug = slugOf(anchors[i]);
                if (!slug || seen[slug]) { continue; }
                seen[slug] = true;
                var label = '';
                for (var e = anchors[i], up = 0; e && up < 6 && !label; e = e.parentElement, up++) {
                    var others = Array.prototype.some.call(e.querySelectorAll('a[href*="/best-loadouts/"]'), function(a) {
                        return slugOf(a) !== slug;
                    });
                    if (others) { break; }
                    var m = (e.textContent || '').match(kinds);
                    if (m) { label = m[1]; }
                }
                out.push({ slug: slug, label: label });
            }
            return JSON.stringify(out);
        })();
        """
        guard let json = try await evaluate(script) as? String else {
            throw ScanError.scriptFailed("no slugs found on \(mode.rawValue) meta page")
        }
        return try JSONDecoder().decode([TopWeapon].self, from: Data(json.utf8))
    }

    // MARK: - Step 2: per-weapon page text

    private func pageHTML() async throws -> String {
        let result = try await evaluate("document.documentElement.outerHTML")
        guard let html = result as? String else {
            throw ScanError.scriptFailed("document.documentElement.outerHTML was not a string")
        }
        return html
    }

    // MARK: - WKWebView plumbing

    private func navigate(to url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.navigationContinuation = continuation
            self.webView.load(URLRequest(url: url))

            // One stalled page must not hang the whole scan (or a
            // BGAppRefreshTask's limited window): give up after
            // `navigationTimeout`, resume the continuation, then stop the load.
            let timeout = navigationTimeout
            self.timeoutTask?.cancel()
            self.timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.finishNavigation(.failure(ScanError.timedOut(url)))
                self.webView.stopLoading()
            }
        }
    }

    /// Resumes the pending navigation exactly once and cancels its timeout.
    fileprivate func finishNavigation(_ result: Result<Void, Error>) {
        timeoutTask?.cancel()
        timeoutTask = nil
        guard let continuation = navigationContinuation else { return }
        navigationContinuation = nil
        continuation.resume(with: result)
    }

    private func evaluate(_ script: String) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script) { result, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: result)
                }
            }
        }
    }
}

extension WebBrowserLoadoutScanner: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishNavigation(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        // -999 = a load we cancelled ourselves (timeout, or superseded by the
        // next navigate). The continuation was already resumed / replaced.
        if (error as NSError).code == NSURLErrorCancelled { return }
        finishNavigation(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        finishNavigation(.failure(error))
    }
}
