//
//  DocumentationService.swift
//  Retrieval — official-documentation registry (this is the OfficialDocumentationService).
//
//  Two jobs:
//  1. authority(of:) — tells SourceVerificationService whether a domain is the official or
//     primary publisher for a topic, so official docs outrank blogs and aggregators.
//  2. officialPages(for:) — direct entry points for well-known technical topics, fetched with
//     WebsiteFetchService when Google Search grounding is unavailable.
//

import Foundation

enum DocumentationService {

    struct Entry: Sendable {
        var topicWords: [String]
        var domains: [String]
        var entryPoints: [URL]
    }

    static let registry: [Entry] = [
        Entry(topicWords: ["swift", "swiftpm", "swift package", "concurrency", "async/await"],
              domains: ["swift.org", "docs.swift.org", "github.com/swiftlang", "forums.swift.org"],
              entryPoints: [URL(string: "https://www.swift.org/install/")!, URL(string: "https://www.swift.org/blog/")!]),
        Entry(topicWords: ["swiftui", "uikit", "xcode", "ios", "ipados", "macos", "watchos", "tvos", "visionos",
                           "apple developer", "app store connect", "testflight", "foundation models", "wwdc"],
              domains: ["developer.apple.com", "apple.com", "support.apple.com"],
              entryPoints: [URL(string: "https://developer.apple.com/news/")!, URL(string: "https://developer.apple.com/documentation/")!]),
        Entry(topicWords: ["gemini", "google ai studio", "generative language api"],
              domains: ["ai.google.dev", "developers.googleblog.com", "blog.google", "cloud.google.com"],
              entryPoints: [URL(string: "https://ai.google.dev/gemini-api/docs/changelog")!]),
        Entry(topicWords: ["openai", "chatgpt", "gpt-"],
              domains: ["openai.com", "platform.openai.com", "help.openai.com"],
              entryPoints: []),
        Entry(topicWords: ["claude", "anthropic"],
              domains: ["anthropic.com", "docs.anthropic.com", "docs.claude.com", "claude.com"],
              entryPoints: []),
        Entry(topicWords: ["python", "pip"],
              domains: ["python.org", "docs.python.org", "pypi.org"], entryPoints: []),
        Entry(topicWords: ["node.js", "nodejs", "npm"],
              domains: ["nodejs.org", "npmjs.com", "docs.npmjs.com"], entryPoints: []),
        Entry(topicWords: ["kotlin", "android"],
              domains: ["kotlinlang.org", "developer.android.com", "android.com"], entryPoints: []),
        Entry(topicWords: ["javascript", "css", "html", "web api", "mdn"],
              domains: ["developer.mozilla.org", "w3.org", "whatwg.org", "tc39.es"], entryPoints: []),
    ]

    /// Publishers that are primary sources in general (standards bodies, governments, statistics offices).
    static let primarySuffixes = [".gov", ".gov.uk", ".gouv.fr", ".gc.ca", ".gov.au", ".gov.bh", ".europa.eu", ".int",
                                  "who.int", "un.org", "worldbank.org", "imf.org", "oecd.org", "ietf.org", "rfc-editor.org",
                                  "w3.org", "iso.org", "github.com"]

    /// Established news / reference publishers (not exhaustive; unknown ≠ bad).
    static let reputable = ["reuters.com", "apnews.com", "bbc.co.uk", "bbc.com", "npr.org", "theguardian.com",
                            "nytimes.com", "ft.com", "bloomberg.com", "economist.com", "aljazeera.com", "wikipedia.org",
                            "britannica.com", "nature.com", "arstechnica.com", "theverge.com", "macrumors.com",
                            "9to5mac.com", "appleinsider.com", "techcrunch.com", "wired.com"]

    static let community = ["reddit.com", "stackoverflow.com", "medium.com", "news.ycombinator.com", "quora.com",
                            "x.com", "twitter.com", "facebook.com", "youtube.com", "dev.to", "substack.com"]

    /// Authority of `domain` for this question. "Official" requires the domain to belong to the
    /// topic the question is about — apple.com is official for SwiftUI, not for football scores.
    static func authority(domain rawDomain: String, path: String = "", question: String) -> SourceAuthority {
        let domain = rawDomain.lowercased().replacingOccurrences(of: "www.", with: "")
        let q = question.lowercased()
        let full = path.isEmpty ? domain : domain + path.lowercased()
        for entry in registry where entry.topicWords.contains(where: { q.contains($0) }) {
            if entry.domains.contains(where: { matches(full, $0) || matches(domain, $0) }) { return .official }
        }
        if primarySuffixes.contains(where: { domain == $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) || domain.hasSuffix($0) }) {
            return .primary
        }
        if reputable.contains(where: { matches(domain, $0) }) { return .reputable }
        if community.contains(where: { matches(domain, $0) }) { return .community }
        return .unknown
    }

    /// Entry points to read directly for a technical question (empty when none fit).
    static func officialPages(for question: String) -> [URL] {
        let q = question.lowercased()
        return registry.filter { e in e.topicWords.contains { q.contains($0) } }.flatMap(\.entryPoints)
    }

    private static func matches(_ value: String, _ pattern: String) -> Bool {
        if pattern.contains("/") { return value.hasPrefix(pattern) }
        return value == pattern || value.hasSuffix("." + pattern)
    }

    /// "news.bbc.co.uk" → "bbc.co.uk", "docs.swift.org" → "swift.org". Approximate (no full PSL).
    static func registrableDomain(_ host: String) -> String {
        let labels = host.lowercased().replacingOccurrences(of: "www.", with: "").split(separator: ".").map(String.init)
        guard labels.count > 2 else { return labels.joined(separator: ".") }
        let secondLevel: Set<String> = ["co", "com", "org", "net", "gov", "ac", "edu", "ne", "or"]
        if let tld = labels.last, tld.count == 2, secondLevel.contains(labels[labels.count - 2]) {
            return labels.suffix(3).joined(separator: ".")
        }
        return labels.suffix(2).joined(separator: ".")
    }
}
