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
//  Opens the live Resurgence meta page in an off-screen WKWebView, reads
//  the first 10 "/best-loadouts/{slug}" links in DOM order (== current
//  rank order on that page), then navigates the same WKWebView to each
//  of those 10 pages in turn and scans the rendered text for the
//  Resurgence "Recommended" attachment block.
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

    private let metaURL = URL(string: "https://wzstats.gg/warzone/meta/resurgence")!
    private let topN = 10
    private let navigationTimeout: TimeInterval = 20
    private let politeDelayNanoseconds: UInt64 = 500_000_000 // 0.5s between page loads

    private lazy var webView: WKWebView = {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        return webView
    }()

    private var navigationContinuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?

    /// Result of a full scan: `order` is the live top-10 slugs in DOM/rank
    /// order exactly as discovered on the meta page (independent of which
    /// individual weapon pages successfully parsed); `attachments` is
    /// whatever loadout data was successfully scraped for those slugs.
    struct ScanResult {
        let order: [String]
        let attachments: [String: [WeaponAttachment]]
        /// e.g. "Season 1", read from the weapon pages' Resurgence header.
        /// nil if no page yielded one.
        let season: String?
    }

    /// Runs the full scan: discover top-10 slugs from the live meta page,
    /// then visit each and parse its Resurgence recommended loadout.
    /// Returns whatever succeeded — one page failing (timeout, markup
    /// change, offline mid-scan) doesn't drop the rest of the batch, and
    /// doesn't drop that slug from `order` either — a failed parse still
    /// occupies its real rank position, just with no attachment data.
    func scanTopTen() async -> ScanResult {
        let slugs: [String]
        do {
            slugs = try await discoverTopSlugs()
        } catch {
            return ScanResult(order: [], attachments: [:], season: nil)
        }

        var results: [String: [WeaponAttachment]] = [:]
        var season: String?
        for (index, slug) in slugs.enumerated() {
            if index > 0 {
                try? await Task.sleep(nanoseconds: politeDelayNanoseconds)
            }
            guard let url = URL(string: "https://wzstats.gg/best-loadouts/\(slug)") else { continue }
            do {
                try await navigate(to: url)
                let html = try await pageHTML()
                if season == nil { season = WarzoneMetaScraper.parseSeasonLabel(fromHTML: html) }
                let attachments = try WarzoneMetaScraper.parseResurgenceLoadout(fromHTML: html, gunName: slug)
                results[slug] = attachments
            } catch {
                // Skip this weapon this round; keep whatever's cached for it.
                continue
            }
        }
        return ScanResult(order: slugs, attachments: results, season: season)
    }

    // MARK: - Step 1: discover top-10 slugs from the meta page

    private func discoverTopSlugs() async throws -> [String] {
        try await navigate(to: metaURL)
        let script = """
        (function() {
            var seen = {};
            var out = [];
            var anchors = document.querySelectorAll('a[href*="/best-loadouts/"]');
            for (var i = 0; i < anchors.length && out.length < \(topN); i++) {
                var href = anchors[i].getAttribute('href') || '';
                var m = href.match(/\\/best-loadouts\\/([^\\/?#]+)/);
                if (m && !seen[m[1]]) {
                    seen[m[1]] = true;
                    out.push(m[1]);
                }
            }
            return out.join(',');
        })();
        """
        let raw = try await evaluate(script)
        guard let csv = raw as? String, !csv.isEmpty else {
            throw ScanError.scriptFailed("no slugs found on meta page")
        }
        return csv.split(separator: ",").map(String.init)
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
