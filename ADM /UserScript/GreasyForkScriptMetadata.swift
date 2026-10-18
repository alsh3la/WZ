//
//  GreasyForkScriptMetadata.swift
//  Grim
//
//  Userscript header parsing, raw .user.js / GreasyFork page detection and
//  the shared fetcher used by the install sheet and the Import page.
//

import Foundation

// MARK: - Metadata

/// Parsed `// ==UserScript== ... // ==/UserScript==` header.
struct GreasyForkScriptMetadata: Sendable {
    var name: String
    var namespace: String?
    var version: String?
    var description: String?
    var author: String?
    var iconURLString: String?
    var matches: [String] = []
    var includes: [String] = []
    var excludes: [String] = []
    var noFrames = false
    var runAt: String?

    static func parse(from code: String, fallbackName: String) -> GreasyForkScriptMetadata {
        var meta = GreasyForkScriptMetadata(name: fallbackName)

        guard let headerRange = code.range(of: "==UserScript=="),
              let endRange = code.range(of: "==/UserScript=="),
              headerRange.upperBound <= endRange.lowerBound else {
            return meta
        }
        let header = code[headerRange.upperBound..<endRange.lowerBound]

        for rawLine in header.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("//"), line.contains("@") else { continue }
            let stripped = line.replacingOccurrences(of: "//", with: "").trimmingCharacters(in: .whitespaces)
            guard let atRange = stripped.range(of: "@") else { continue }
            let afterAt = stripped[atRange.upperBound...]
            guard let spaceIdx = afterAt.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
                if afterAt.trimmingCharacters(in: .whitespaces) == "noframes" { meta.noFrames = true }
                continue
            }
            let key = afterAt[afterAt.startIndex..<spaceIdx]
            let value = afterAt[afterAt.index(after: spaceIdx)...].trimmingCharacters(in: .whitespaces)
            if key == "noframes" { meta.noFrames = true; continue }
            guard !value.isEmpty else { continue }

            switch key {
            case "name":                                   meta.name = value
            case "namespace":                              meta.namespace = value
            case "version":                                meta.version = value
            case "description":                            meta.description = value
            case "author":                                 meta.author = value
            case "icon", "iconURL", "icon64", "icon64URL": meta.iconURLString = value
            case "match":                                  meta.matches.append(value)
            case "include":                                meta.includes.append(value)
            case "exclude", "exclude-match":               meta.excludes.append(value)
            case "run-at":                                 meta.runAt = value
            default: break
            }
        }
        return meta
    }

    /// `@match` / `@include` patterns as a short, readable host list.
    var domainsSummary: String {
        let all = matches + includes
        guard !all.isEmpty else { return "All sites" }
        var seen = Set<String>()
        var hosts: [String] = []
        for pattern in all.prefix(8) {
            var p = pattern
            for scheme in ["*://", "https://", "http://"] where p.hasPrefix(scheme) {
                p.removeFirst(scheme.count)
                break
            }
            p = p.replacingOccurrences(of: "*.", with: "")
            if let slashIdx = p.firstIndex(of: "/") { p = String(p[..<slashIdx]) }
            guard !p.isEmpty, !seen.contains(p) else { continue }
            seen.insert(p)
            hosts.append(p)
        }
        return hosts.isEmpty ? "All sites" : hosts.joined(separator: ", ")
    }
}

// MARK: - Detection

enum GreasyForkDetector {
    /// Direct raw userscript URL, e.g. `https://update.greasyfork.org/scripts/1234/Name.user.js`.
    static func isRawUserScriptURL(_ url: URL) -> Bool {
        url.lastPathComponent.lowercased().hasSuffix(".user.js")
    }

    /// GreasyFork / Sleazyfork script page (used only for the "tap Install" hint).
    static func isScriptListingPage(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let isGF = host.hasSuffix("greasyfork.org") || host.hasSuffix("sleazyfork.org")
        return isGF && url.path.contains("/scripts/")
    }

    static func looksLikeUserScript(_ code: String) -> Bool {
        code.contains("==UserScript==") && code.contains("==/UserScript==")
    }
}

// MARK: - Fetching

/// A fetched, validated script waiting for the person to confirm.
struct PendingUserScript: Identifiable, Sendable {
    let id = UUID()
    let metadata: GreasyForkScriptMetadata
    let code: String
    let sourceURL: URL

    /// Honors `@run-at document-start`.
    var atStart: Bool { metadata.runAt?.lowercased() == "document-start" }
}

enum UserScriptFetchError: LocalizedError {
    case unreadable
    case notUserScript

    var errorDescription: String? {
        switch self {
        case .unreadable:    return "Couldn't read that URL."
        case .notUserScript: return "That doesn't look like a userscript (no ==UserScript== header)."
        }
    }
}

enum UserScriptFetcher {
    static func fetch(_ url: URL, referer: String? = nil, ephemeral: Bool = false) async throws -> PendingUserScript {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        if let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
        let session = ephemeral ? URLSession(configuration: .ephemeral) : URLSession.shared
        let (data, _) = try await session.data(for: request)
        guard let code = String(data: data, encoding: .utf8) else { throw UserScriptFetchError.unreadable }
        guard GreasyForkDetector.looksLikeUserScript(code) else { throw UserScriptFetchError.notUserScript }
        let fallback = url.deletingPathExtension().deletingPathExtension().lastPathComponent
        let meta = GreasyForkScriptMetadata.parse(from: code, fallbackName: fallback)
        return PendingUserScript(metadata: meta, code: code, sourceURL: url)
    }
}
