//
//  PlaygroundExport.swift
//  Grim
//
//  Created by rs on 25/10/2026.
//


//
//  PlaygroundExport.swift
//  Addon Playground — readable exports of a draft / a recording session
//
//  Plain Markdown you can read or paste into a chat: every request with its headers and (truncated) response
//  body. Cookie / Authorization values are redacted; cookies are listed by name only.
//  A draft export also carries the recipe JSON (seed cookies removed).
//

import UIKit

@MainActor
enum PlaygroundExport {

    /// Characters kept per response body (documents' rendered DOM gets half of this).
    static var bodyLimit = 6_000
    /// Sessions can hold thousands of requests: only this many non-asset ones get bodies.
    static var sessionBodyCap = 120

    private static let secretHeaders: Set<String> = ["cookie", "authorization", "set-cookie", "proxy-authorization", "x-csrf-token"]

    // MARK: Draft

    static func draftText(_ d: RecipeDraft) -> String {
        var o = "# Draft: \(d.name)\n\n"
        o += "- steps: \(d.steps.count)\n- created: \(iso(d.created))\n- updated: \(iso(d.updated))\n\n"
        for (i, s) in d.steps.enumerated() {
            o += "## \(i + 1). [\(s.role.rawValue)] \(s.title)\n\n"
            o += exchangeText(s.exchange, withBody: true)
        }
        if let saved = PlaygroundStore.shared.loadRecipe(d.id) {
            let recipe = PlaygroundImport.scrub(saved)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let data = try? enc.encode(recipe), let json = String(data: data, encoding: .utf8) {
                o += "## Recipe JSON\n\n~~~~json\n\(json)\n~~~~\n"
            }
        }
        return o
    }

    // MARK: Session

    static func sessionText(_ s: RecordingSession) -> String {
        var o = "# Session: \(s.name)\n\n"
        o += "- requests: \(s.exchanges.count)\n- started: \(iso(s.created))\n"
        if let e = s.ended { o += "- ended: \(iso(e))\n" }
        if let h = s.host { o += "- host: \(h)\n" }
        if !s.userAgent.isEmpty { o += "- user-agent: \(s.userAgent)\n" }
        if !s.acceptLanguage.isEmpty { o += "- accept-language: \(s.acceptLanguage)\n" }

        o += "\n## Index\n\n"
        for (i, ex) in s.exchanges.enumerated() {
            o += "\(i + 1). \(ex.method) \(ex.kind) \(ex.status.map(String.init) ?? "—") \(ex.url)\n"
        }
        o += "\n## Details\n\n"
        var withBodies = 0
        for (i, ex) in s.exchanges.enumerated() {
            guard ex.kind != "resource" else { continue }
            let body = withBodies < sessionBodyCap
            if body { withBodies += 1 }
            o += "### \(i + 1). \(ex.method) \(ex.displayName)\n\n" + exchangeText(ex, withBody: body)
        }
        if withBodies >= sessionBodyCap { o += "_Bodies kept for the first \(sessionBodyCap) non-asset requests only._\n" }
        return o
    }

    // MARK: One exchange

    private static func exchangeText(_ ex: RecordedExchange, withBody: Bool) -> String {
        var o = "- url: \(ex.url)\n- kind: \(ex.kind) · method: \(ex.method) · status: \(ex.status.map(String.init) ?? "—")"
        if let m = ex.mimeType, !m.isEmpty { o += " · type: \(m)" }
        if let size = ex.size { o += " · size: \(size) B" }
        o += "\n"
        if let p = ex.pageURL { o += "- page: \(p)\n" }
        if let i = ex.initiator { o += "- initiator: \(i)\n" }
        if let src = ex.bodySource { o += "- body source: \(src.rawValue)\n" }
        if let e = ex.error { o += "- error: \(e)\n" }
        for n in ex.notes { o += "- note: \(n)\n" }
        if !ex.cookies.isEmpty { o += "- cookies sent (names only): " + ex.cookies.map(\.name).joined(separator: ", ") + "\n" }

        let req = ex.effectiveHeaders
        if !req.isEmpty { o += "\nRequest headers:\n" + headerLines(req) }
        if let b = ex.requestBody, !b.isEmpty { o += "\nRequest body:\n" + fenced(b) }
        if !ex.responseHeaders.isEmpty { o += "\nResponse headers:\n" + headerLines(ex.responseHeaders) }

        if withBody {
            let rec = PlaygroundRecorder.shared
            if let body = rec.body(of: ex), !body.isEmpty { o += "\nResponse body:\n" + fenced(body) }
            if let rendered = rec.renderedBody(of: ex), !rendered.isEmpty {
                o += "\nRendered DOM:\n" + fenced(rendered, limit: bodyLimit / 2)
            }
        }
        return o + "\n"
    }

    private static func headerLines(_ h: [String: String]) -> String {
        "~~~~\n" + h.sorted { $0.key.lowercased() < $1.key.lowercased() }.map { k, v in
            "\(k): " + (secretHeaders.contains(k.lowercased()) ? "‹redacted›" : v)
        }.joined(separator: "\n") + "\n~~~~\n"
    }

    private static func fenced(_ text: String, limit: Int? = nil) -> String {
        let max = limit ?? bodyLimit
        let cut = text.count > max ? String(text.prefix(max)) + "\n… (\(text.count - max) more chars)" : text
        return "~~~~\n\(cut)\n~~~~\n"
    }

    private static func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }

    // MARK: Share

    static func share(_ text: String, name: String, from vc: UIViewController, source: UIView) {
        let slug = String(name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(40))
        let stamp = Int(Date().timeIntervalSince1970)
        InspectorExport.share(data: Data(text.utf8), filename: "\(slug)-\(stamp).md", from: vc, source: source)
    }
}