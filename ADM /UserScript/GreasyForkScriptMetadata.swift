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
    /// `@grant` values (GM_getValue, GM.setValue, none, ...). Decides the sandbox (UserScriptGM.swift).
    var grants: [String] = []
    /// `@require` URLs: fetched at install / update and run before the script.
    var requires: [String] = []
    /// `@connect` hosts GM_xmlhttpRequest may reach ("*" = any, "self" = the page's own site).
    var connects: [String] = []
    var updateURL: String?
    var downloadURL: String?
    var homepageURL: String?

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
            // Only the leading "//": replacing every "//" broke URLs ("https://x" → "https:x").
            let stripped = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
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
            case "grant":                                  meta.grants.append(value)
            case "require":                                meta.requires.append(value)
            case "connect":                                meta.connects.append(value.lowercased())
            case "updateURL":                              meta.updateURL = value
            case "downloadURL", "installURL":              meta.downloadURL = value
            case "homepage", "homepageURL", "website", "source": meta.homepageURL = value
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

    /// Readable list of what the script asks for ("Storage, Menu commands, Cross-site requests").
    var permissionsSummary: String? {
        let g = Set(grants.map { $0.lowercased() })
        guard !g.isEmpty, g != ["none"] else { return nil }
        var out: [String] = []
        if g.contains(where: { $0.contains("value") }) { out.append("Storage") }
        if g.contains(where: { $0.contains("menucommand") }) { out.append("Menu commands") }
        if g.contains(where: { $0.contains("xmlhttprequest") }) { out.append("Cross-site requests") }
        if g.contains(where: { $0.contains("openintab") }) { out.append("Open tabs") }
        if g.contains(where: { $0.contains("clipboard") }) { out.append("Clipboard") }
        if g.contains(where: { $0.contains("notification") }) { out.append("Notifications") }
        if g.contains(where: { $0.contains("addstyle") }) { out.append("Styles") }
        return out.isEmpty ? nil : out.joined(separator: ", ")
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
    /// The `@require` libraries, fetched and joined (nil = none).
    var requireCode: String? = nil

    /// Honors `@run-at document-start`.
    var atStart: Bool { metadata.runAt?.lowercased() == "document-start" }
}

enum UserScriptFetchError: LocalizedError {
    case unreadable
    case notUserScript
    case requireFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadable:    return "Couldn't read that URL."
        case .notUserScript: return "That doesn't look like a userscript (no ==UserScript== header)."
        case .requireFailed(let name): return "Couldn't download the library “\(name)” this script needs (@require)."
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
        let requires = try await fetchRequires(meta.requires, base: url, session: session)
        return PendingUserScript(metadata: meta, code: code, sourceURL: url, requireCode: requires)
    }

    /// Downloads every `@require` (in order) so the script works offline and never re-fetches at page load.
    static func fetchRequires(_ list: [String], base: URL, session: URLSession = .shared) async throws -> String? {
        guard !list.isEmpty else { return nil }
        var parts: [String] = []
        for raw in list.prefix(12) {
            guard let url = URL(string: raw, relativeTo: base)?.absoluteURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw UserScriptFetchError.requireFailed(url.lastPathComponent)
            }
            guard data.count <= 3_000_000, let text = String(data: data, encoding: .utf8) else {
                throw UserScriptFetchError.requireFailed(url.lastPathComponent)
            }
            parts.append("// @require \(url.absoluteString)\n" + text)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n;\n")
    }
}
