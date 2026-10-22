//
//  PerkTierListWebScanner.swift
//  Grim
//
//  Created by rs on 25/07/2026.
//


//
//  PerkTierListWebScanner.swift
//  Grim
//
//  Loads the live Resurgence perks tier list page and parses it. Unlike
//  WebBrowserLoadoutScanner there's no discovery step and no per-item
//  loop needed — Perk 1/2/3 is a client-side filter over one flat list,
//  and the whole list is already in the DOM on first load. One page
//  fetch is enough.
//
//  Same outerHTML-not-innerText lesson as the weapon scanner applies
//  here too, so this uses it from the start.
//

import Foundation
import WebKit

@MainActor
final class PerkTierListWebScanner: NSObject {

    enum ScanError: Error {
        case navigationFailed(Error)
        case scriptFailed(String)
    }

    private let pageURL = URL(string: "https://wzstats.gg/warzone-2/loadouts/best-perks-tier-list/resurgence")!

    private lazy var webView: WKWebView = {
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.navigationDelegate = self
        return webView
    }()

    private var navigationContinuation: CheckedContinuation<Void, Error>?

    func scan() async throws -> [PerkTierEntry] {
        try await navigate(to: pageURL)
        let html = try await evaluateString("document.documentElement.outerHTML")
        let strippedText = WarzoneMetaScraper.htmlToText(html)
        let iconURLs = PerksTierListParser.extractIconURLs(fromRawHTML: html)
        return try PerksTierListParser.parseEntries(from: strippedText, iconURLs: iconURLs)
    }

    // MARK: - WKWebView plumbing

    private func navigate(to url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.navigationContinuation = continuation
            self.webView.load(URLRequest(url: url))
        }
    }

    private func evaluateString(_ script: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script) { result, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let string = result as? String {
                    continuation.resume(returning: string)
                } else {
                    continuation.resume(throwing: ScanError.scriptFailed("outerHTML was not a string"))
                }
            }
        }
    }
}

extension PerkTierListWebScanner: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationContinuation?.resume(returning: ())
        navigationContinuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationContinuation?.resume(throwing: error)
        navigationContinuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationContinuation?.resume(throwing: error)
        navigationContinuation = nil
    }
}
