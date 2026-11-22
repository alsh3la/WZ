//
//  APIKeyRedactor.swift
//  Grim · API Keys
//
//  Scrubs key values out of any text before it is shown or logged: every known secret
//  (plain + percent-encoded), `key=` / `api_key=` / `access_token=` / `x-api-key:` values,
//  and `Bearer` tokens. Rebuilt by the resolver whenever keys change.
//

import Foundation
import os

nonisolated struct APIKeyRedactor: Sendable {
    static let empty = APIKeyRedactor(secrets: [])

    private let needles: [String]

    init(secrets: [String]) {
        var set = Set<String>()
        for raw in secrets {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard s.count >= 6 else { continue }      // short strings would scrub ordinary words
            set.insert(s)
            if let encoded = s.addingPercentEncoding(withAllowedCharacters: .alphanumerics), encoded != s {
                set.insert(encoded)
            }
        }
        needles = set.sorted { $0.count > $1.count }  // longest first: an encoded form never leaves a tail
    }

    nonisolated(unsafe) private static let paramPattern = try! NSRegularExpression(
        pattern: #"(?i)((?:api[_-]?key|access_token|refresh_token|token|key|x-api-key)\s*[=:]\s*)[^&\s"',;}]+"#)
    nonisolated(unsafe) private static let bearerPattern = try! NSRegularExpression(
        pattern: #"(?i)(bearer\s+)[A-Za-z0-9._~+/=-]+"#)

    func scrub(_ text: String) -> String {
        var out = text
        for needle in needles { out = out.replacingOccurrences(of: needle, with: "•••") }
        out = Self.replace(Self.paramPattern, in: out)
        out = Self.replace(Self.bearerPattern, in: out)
        return out
    }

    private static func replace(_ re: NSRegularExpression, in s: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1•••")
    }
}

/// Process-wide redactor. `scrub` is safe from any thread.
nonisolated enum APIKeyRedaction {
    private static let state = OSAllocatedUnfairLock(initialState: APIKeyRedactor.empty)

    static func update(_ redactor: APIKeyRedactor) { state.withLock { $0 = redactor } }

    static func scrub(_ text: String) -> String { state.withLock { $0 }.scrub(text) }

    static func scrub(_ error: Error) -> String { scrub(error.localizedDescription) }
}

/// os.Logger for the engine. Interpolations default to `.private`; only ids and counts are
/// ever marked `.public`. Key values are never passed in, not even as `.private`.
nonisolated enum APIKeyLog {
    static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Grim", category: "apikeys")
}
