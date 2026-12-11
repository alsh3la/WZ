//
//  MinimizeResult.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  HeaderMinimizer.swift
//  Addon Playground — Stage 5.3 (reconstructed)
//
//  Re-sends a request for real, dropping one header at a time (and the seed cookies as a
//  group, reported as "Cookie"). A header counts as unneeded when the response still looks
//  like the baseline. Removals accumulate, so the final set is one that works together.
//
//  User-Agent and Accept-Language are recipe-level (the step editor can't remove them),
//  so they are always kept and never tested.
//

import Foundation

struct MinimizeResult: Sendable {
    var baselineWorked: Bool
    var baselineStatus: Int?
    /// Safe to remove. "Cookie" means the recipe's seed cookies.
    var removable: [String]
    var required: [String]
    var requestCount: Int
}

enum HeaderMinimizer {

    private static let recipeLevel: Set<String> = ["user-agent", "accept-language"]
    private static let maxCandidates = 25
    private static let pauseNanos: UInt64 = 250_000_000     // polite to the site

    static func minimize(request: ResolvedRequest, seedCookies: [CookieSnapshot]) async -> MinimizeResult {
        var count = 0

        func attempt(_ headers: [String: String], _ cookies: [CookieSnapshot]) async -> ResolvedResponse? {
            count += 1
            var trial = request
            trial.headers = headers
            // Fresh transport per trial: a Set-Cookie from an earlier trial must not help this one.
            return try? await LiveTransport(seedCookies: cookies).send(trial)
        }

        guard let baseline = await attempt(request.headers, seedCookies), (200..<400).contains(baseline.status) else {
            return MinimizeResult(baselineWorked: false, baselineStatus: nil, removable: [], required: [], requestCount: count)
        }

        var headers = request.headers
        var cookies = seedCookies

        var names = headers.keys
            .filter { !recipeLevel.contains($0.lowercased()) && $0.lowercased() != "cookie" }
            .sorted()
        let hasCookies = !seedCookies.isEmpty || headers.keys.contains { $0.lowercased() == "cookie" }
        if hasCookies { names.append("Cookie") }
        names = Array(names.prefix(maxCandidates))

        var removable: [String] = []
        for name in names {
            var trialHeaders = headers
            var trialCookies = cookies
            if name == "Cookie" {
                trialHeaders = trialHeaders.filter { $0.key.lowercased() != "cookie" }
                trialCookies = []
            } else {
                trialHeaders.removeValue(forKey: name)
            }
            try? await Task.sleep(nanoseconds: pauseNanos)
            if let response = await attempt(trialHeaders, trialCookies), looksSame(response, as: baseline) {
                headers = trialHeaders
                cookies = trialCookies
                removable.append(name)
            }
        }

        return MinimizeResult(baselineWorked: true, baselineStatus: baseline.status,
                              removable: removable, required: names.filter { !removable.contains($0) },
                              requestCount: count)
    }

    /// Same kind of answer: success status, similar size, JSON stays JSON.
    private static func looksSame(_ r: ResolvedResponse, as baseline: ResolvedResponse) -> Bool {
        guard (200..<400).contains(r.status) else { return false }
        let b = baseline.body.count
        if b > 0 {
            let ratio = Double(r.body.count) / Double(b)
            guard ratio > 0.7, ratio < 1.4 else { return false }
        }
        if ResponsePickerLike.looksLikeJSON(baseline.text) { return JSONParse.parse(r.text) != nil }
        return true
    }
}

private enum ResponsePickerLike {
    static func looksLikeJSON(_ text: String) -> Bool {
        guard let first = text.drop(while: { $0.isWhitespace }).first, first == "{" || first == "[" else { return false }
        return JSONParse.parse(text) != nil
    }
}