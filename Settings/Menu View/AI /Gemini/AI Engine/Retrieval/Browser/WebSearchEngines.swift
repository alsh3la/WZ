//
//  WebSearchEngines.swift
//  Retrieval / Browser — search engines the browser agent can use, and how to read their results.
//
//  robots.txt (checked 2026-11-26):
//    • html.duckduckgo.com      "User-agent: * / Allow: /"   → readable in background AND visible mode
//    • www.google.com           "Disallow: /search"          → NOT fetched in the background
//    • www.bing.com             "Disallow: /search"          → NOT fetched in the background
//  Google and Bing are therefore used only in VISIBLE mode: the results page opens on screen,
//  exactly as if the user had searched, and Grim reads what is displayed. A consent page, CAPTCHA
//  or "unusual traffic" page is reported to the user; Grim never tries to get past it.
//

import Foundation

enum WebSearchEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    case duckDuckGo, google, bing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .duckDuckGo: return "DuckDuckGo"
        case .google:     return "Google"
        case .bing:       return "Bing"
        }
    }

    /// Whether robots.txt lets an automated, invisible client read the results page.
    var allowsBackgroundReading: Bool { self == .duckDuckGo }

    func searchURL(for query: String, visible: Bool) -> URL? {
        var comps: URLComponents
        switch self {
        case .duckDuckGo:
            // The HTML endpoint is plain, fast and explicitly allowed by robots.txt.
            comps = URLComponents(string: "https://html.duckduckgo.com/html/")!
            comps.queryItems = [URLQueryItem(name: "q", value: query)]
        case .google:
            comps = URLComponents(string: "https://www.google.com/search")!
            comps.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "hl", value: "en"),
                                URLQueryItem(name: "num", value: "10")]
        case .bing:
            comps = URLComponents(string: "https://www.bing.com/search")!
            comps.queryItems = [URLQueryItem(name: "q", value: query)]
        }
        return comps.url
    }

    /// Runs inside the results page and returns JSON: [{title, href, snippet}] — organic results only.
    var extractionScript: String {
        let body: String
        switch self {
        case .duckDuckGo:
            body = """
            return [...document.querySelectorAll('.result')]
              .filter(r => !r.classList.contains('result--ad') && !r.querySelector('.badge--ad'))
              .map(r => { const a = r.querySelector('a.result__a'); const s = r.querySelector('.result__snippet');
                          return a ? {title: a.innerText, href: a.href, snippet: s ? s.innerText : ''} : null; })
              .filter(Boolean);
            """
        case .google:
            body = """
            const out = [];
            document.querySelectorAll('#search a h3, #rso a h3').forEach(h => {
              const a = h.closest('a'); if (!a) return;
              if (a.closest('[data-text-ad], #tads, #bottomads')) return;
              const box = h.closest('div[data-hveid], div.g, div.MjjYud') || a.parentElement;
              let snip = '';
              if (box) { const s = box.querySelector('[data-sncf], .VwiC3b, [style*="-webkit-line-clamp"]'); if (s) snip = s.innerText; }
              out.push({title: h.innerText, href: a.href, snippet: snip});
            });
            return out;
            """
        case .bing:
            body = """
            return [...document.querySelectorAll('#b_results > li.b_algo')]
              .map(li => { const a = li.querySelector('h2 a'); const p = li.querySelector('.b_caption p, p');
                           return a ? {title: a.innerText, href: a.href, snippet: p ? p.innerText : ''} : null; })
              .filter(Boolean);
            """
        }
        return "(() => { try { const r = (() => { \(body) })(); return JSON.stringify(r.slice(0, 15)); } catch (e) { return '[]'; } })()"
    }
}

struct WebSearchHit: Codable, Equatable, Sendable {
    var title: String
    var url: URL
    var snippet: String
}

enum SearchResultDecoder {

    /// Turns raw hrefs into publisher URLs, drops ads, engine links and duplicates (max 2 per site).
    static func clean(_ raw: [(title: String, href: String, snippet: String)], engine: WebSearchEngine,
                      validator: URLValidator = URLValidator(), limit: Int = 10) -> [WebSearchHit] {
        var out: [WebSearchHit] = []
        var perHost: [String: Int] = [:]
        for item in raw {
            guard let url = unwrap(item.href), validator.isAllowed(url), let host = url.host?.lowercased() else { continue }
            let engineHosts = ["duckduckgo.com", "google.com", "bing.com", "microsoft.com/bing", "googleadservices.com",
                               "doubleclick.net", "googlesyndication.com"]
            if engineHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { continue }
            if ["pdf", "zip", "exe", "dmg", "apk"].contains(url.pathExtension.lowercased()) { continue }
            let site = DocumentationService.registrableDomain(host)
            guard perHost[site, default: 0] < 2, !out.contains(where: { $0.url == url }) else { continue }
            perHost[site, default: 0] += 1
            let title = ContentSanitizer.sanitizeText(item.title, limit: 200).text
            let snippet = ContentSanitizer.sanitizeText(item.snippet, limit: 400).text
            guard !title.isEmpty else { continue }
            out.append(WebSearchHit(title: title, url: url, snippet: snippet))
            if out.count >= limit { break }
        }
        return out
    }

    /// DuckDuckGo `/l/?uddg=`, Google `/url?q=`, Bing `/ck/a?…&u=a1<base64url>` → the real link.
    static func unwrap(_ href: String) -> URL? {
        var s = href.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("//") { s = "https:" + s }
        guard let url = URL(string: s), let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let host = url.host?.lowercased() ?? ""
        let items = comps.queryItems ?? []
        if host.hasSuffix("duckduckgo.com"), url.path.hasPrefix("/l"),
           let target = items.first(where: { $0.name == "uddg" })?.value, let u = URL(string: target) { return u }
        if host.hasSuffix("google.com"), url.path == "/url",
           let target = items.first(where: { $0.name == "q" || $0.name == "url" })?.value, let u = URL(string: target) { return u }
        if host.hasSuffix("bing.com"), url.path.hasPrefix("/ck/"),
           var encoded = items.first(where: { $0.name == "u" })?.value, encoded.hasPrefix("a1") {
            encoded.removeFirst(2)
            encoded = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while encoded.count % 4 != 0 { encoded += "=" }
            if let data = Data(base64Encoded: encoded), let target = String(data: data, encoding: .utf8), let u = URL(string: target) { return u }
            return nil
        }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    /// Background mode: parse html.duckduckgo.com without a browser.
    static func parseDuckDuckGoHTML(_ html: String) -> [(title: String, href: String, snippet: String)] {
        var out: [(title: String, href: String, snippet: String)] = []
        let blocks = html.components(separatedBy: "<div class=\"result ").dropFirst()
        let link = try? NSRegularExpression(pattern: #"<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#,
                                            options: [.caseInsensitive, .dotMatchesLineSeparators])
        let linkAlt = try? NSRegularExpression(pattern: #"<a[^>]*href="([^"]+)"[^>]*class="result__a"[^>]*>(.*?)</a>"#,
                                               options: [.caseInsensitive, .dotMatchesLineSeparators])
        let snippet = try? NSRegularExpression(pattern: #"class="result__snippet"[^>]*>(.*?)</(?:a|div|td)>"#,
                                               options: [.caseInsensitive, .dotMatchesLineSeparators])
        for block in blocks {
            if block.prefix(160).contains("result--ad") { continue }      // sponsored result
            let ns = block as NSString
            let range = NSRange(location: 0, length: ns.length)
            guard let m = link?.firstMatch(in: block, range: range) ?? linkAlt?.firstMatch(in: block, range: range) else { continue }
            let href = ContentSanitizer.decodeEntities(ns.substring(with: m.range(at: 1)))
            let title = ContentSanitizer.htmlToText(ns.substring(with: m.range(at: 2)))
            var snip = ""
            if let s = snippet?.firstMatch(in: block, range: range) { snip = ContentSanitizer.htmlToText(ns.substring(with: s.range(at: 1))) }
            out.append((title: title, href: href, snippet: snip))
        }
        return out
    }

    /// Bot checks and consent walls. Grim stops and tells the user; it never tries to get past them.
    static func looksLikeHumanCheck(title: String, text: String, url: URL?) -> Bool {
        let hay = (title + " " + text.prefix(3_000)).lowercased()
        let path = url?.absoluteString.lowercased() ?? ""
        let markers = ["captcha", "unusual traffic", "are you a robot", "not a robot", "verify you are human", "verify you're human",
                       "just a moment", "attention required", "checking your browser", "bots use duckduckgo", "anomaly",
                       "please confirm you are a human", "press and hold"]
        return markers.contains { hay.contains($0) } || path.contains("/sorry/") || path.contains("captcha") || path.contains("challenge")
    }

    static func looksLikeConsentWall(_ url: URL?) -> Bool {
        let host = url?.host?.lowercased() ?? ""
        return host.hasPrefix("consent.") || host.contains("consent.google") || host.contains("consent.youtube")
    }
}
