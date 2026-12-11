//
//  VariableDetector.swift
//  Addon Playground — Stage 3 (task 3.1)
//
//  Diff two recordings of the same request ("search a" vs "search b", "page 1" vs
//  "page 2") and turn what changed into `{{variables}}`.
//

import Foundation

struct VariableCandidate: Identifiable, Hashable {
    enum Location: Hashable {
        case query(String)
        case pathSegment(Int)
        case jsonBody([JSONPathBuilder.Route])
        case formBody(String)
    }

    var location: Location
    var name: String
    var sampleA: String
    var sampleB: String

    var id: String { "\(location)" }

    /// Human-readable place, for the UI.
    var locationLabel: String {
        switch location {
        case .query(let k):       return "query ?\(k)"
        case .pathSegment(let i): return "path segment \(i + 1)"
        case .jsonBody(let r):    return "body \(JSONPathBuilder.path(for: r))"
        case .formBody(let k):    return "form field \(k)"
        }
    }
}

enum VariableDetector {

    // MARK: Detect

    static func detect(_ a: RecordedExchange, _ b: RecordedExchange) -> [VariableCandidate] {
        detect(urlA: a.url, bodyA: a.requestBody, urlB: b.url, bodyB: b.requestBody)
    }

    /// Two steps are comparable when role, host and path depth match.
    static func comparablePairs(in draft: RecipeDraft) -> [(PinnedStep, PinnedStep)] {
        var pairs: [(PinnedStep, PinnedStep)] = []
        let steps = draft.steps
        for i in steps.indices {
            for j in steps.indices where j > i {
                let a = steps[i], b = steps[j]
                guard a.role == b.role,
                      let ca = URLComponents(string: a.exchange.url), let cb = URLComponents(string: b.exchange.url),
                      ca.host == cb.host, segments(ca).count == segments(cb).count else { continue }
                pairs.append((a, b))
            }
        }
        return pairs
    }

    static func detect(urlA: String, bodyA: String?, urlB: String, bodyB: String?) -> [VariableCandidate] {
        guard let ca = URLComponents(string: urlA), let cb = URLComponents(string: urlB),
              ca.host?.lowercased() == cb.host?.lowercased(), ca.scheme == cb.scheme else { return [] }

        var found: [(location: VariableCandidate.Location, a: String, b: String)] = []

        // Query
        let qa = queryDict(ca), qb = queryDict(cb)
        for key in Set(qa.keys).union(qb.keys).sorted() where (qa[key] ?? "") != (qb[key] ?? "") {
            found.append((.query(key), qa[key] ?? "", qb[key] ?? ""))
        }

        // Path segments (same depth only)
        let pa = segments(ca), pb = segments(cb)
        if pa.count == pb.count {
            for i in pa.indices where pa[i] != pb[i] { found.append((.pathSegment(i), pa[i], pb[i])) }
        }

        // Body
        if let ba = bodyA, let bb = bodyB, ba != bb {
            if let ja = JSONParse.parse(ba), let jb = JSONParse.parse(bb), (ja is [String: Any] || ja is [Any]) {
                let fa = leaves(ja), fb = leaves(jb)
                for key in Set(fa.keys).union(fb.keys).sorted() {
                    let va = fa[key]?.value ?? "", vb = fb[key]?.value ?? ""
                    if va != vb, let route = (fa[key] ?? fb[key])?.route { found.append((.jsonBody(route), va, vb)) }
                }
            } else {
                let fa = formDict(ba), fb = formDict(bb)
                for key in Set(fa.keys).union(fb.keys).sorted() where (fa[key] ?? "") != (fb[key] ?? "") {
                    found.append((.formBody(key), fa[key] ?? "", fb[key] ?? ""))
                }
            }
        }

        // Name them, keeping names unique.
        var used = Set<String>()
        return found.map { item in
            var name = suggestName(item.location, a: item.a, b: item.b, previousSegment: previousSegment(item.location, in: pa))
            var n = 2
            let base = name
            while !used.insert(name).inserted { name = "\(base)\(n)"; n += 1 }
            return VariableCandidate(location: item.location, name: name, sampleA: item.a, sampleB: item.b)
        }
    }

    // MARK: Apply

    /// Rewrites `spec` so the chosen locations become `{{name}}` templates.
    /// Query values move into `spec.query` (encoded automatically); path/body/form values use `urlencode`/`json`.
    static func apply(_ chosen: [VariableCandidate], to spec: RequestSpec) -> RequestSpec {
        var spec = spec
        guard var comps = URLComponents(string: spec.url) else { return spec }

        var segs = segments(comps, decoded: false)
        var segmentsChanged = false
        var movedQuery: [String: String] = [:]

        for c in chosen {
            switch c.location {
            case .query(let key):
                comps.queryItems = (comps.queryItems ?? []).filter { $0.name != key }
                movedQuery[key] = "{{\(c.name)}}"
            case .pathSegment(let i):
                if segs.indices.contains(i) { segs[i] = "{{ \(c.name) | urlencode }}"; segmentsChanged = true }
            case .jsonBody, .formBody:
                break   // handled below, all at once
            }
        }

        if !movedQuery.isEmpty {
            var q = spec.query ?? [:]
            q.merge(movedQuery) { _, new in new }
            spec.query = q
        }

        // URL
        let trailingSlash = comps.percentEncodedPath.hasSuffix("/") && comps.percentEncodedPath.count > 1
        var url = ""
        if let scheme = comps.scheme { url += scheme + "://" }
        if let host = comps.host { url += host }
        if let port = comps.port { url += ":\(port)" }
        url += segmentsChanged ? "/" + segs.joined(separator: "/") + (trailingSlash ? "/" : "") : comps.percentEncodedPath
        if let q = comps.percentEncodedQuery, !q.isEmpty { url += "?" + q }
        spec.url = url

        // Body
        if let body = spec.body {
            spec.body = rewriteBody(body, chosen: chosen)
        }
        return spec
    }

    /// `name → sampleA`: what the preview feeds the recipe so it matches the recorded request.
    static func samples(_ chosen: [VariableCandidate]) -> [String: String] {
        Dictionary(chosen.map { ($0.name, $0.sampleA) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Body rewriting

    private static func rewriteBody(_ body: String, chosen: [VariableCandidate]) -> String {
        var result = body

        let jsonRoutes = chosen.compactMap { c -> (c: VariableCandidate, route: [JSONPathBuilder.Route])? in
            if case .jsonBody(let r) = c.location { return (c, r) } else { return nil }
        }
        if !jsonRoutes.isEmpty, var root = JSONParse.parse(body) {
            var numeric: [String] = []
            for (c, route) in jsonRoutes {
                let original = value(at: route, in: root)
                if let n = original as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { numeric.append(c.name) }
                root = setting(route, to: "{{ \(c.name) | json }}", in: root) ?? root
            }
            if JSONSerialization.isValidJSONObject(root),
               let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes]),
               var text = String(data: data, encoding: .utf8) {
                // A numeric leaf must stay a number: unquote its placeholder.
                for name in numeric { text = text.replacingOccurrences(of: "\"{{ \(name) | json }}\"", with: "{{\(name)}}") }
                result = text
            }
            return result
        }

        let formKeys = chosen.compactMap { c -> (String, String)? in
            if case .formBody(let k) = c.location { return (k, c.name) } else { return nil }
        }
        if !formKeys.isEmpty {
            let map = Dictionary(formKeys, uniquingKeysWith: { first, _ in first })
            result = body.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, let name = map[String(parts[0]).removingPercentEncoding ?? String(parts[0])] else {
                    return String(pair)
                }
                return "\(parts[0])={{ \(name) | urlencode }}"
            }.joined(separator: "&")
        }
        return result
    }

    private static func value(at route: [JSONPathBuilder.Route], in node: Any) -> Any? {
        guard let first = route.first else { return node }
        let rest = Array(route.dropFirst())
        switch first {
        case .key(let k):   return (node as? [String: Any])?[k].flatMap { value(at: rest, in: $0) }
        case .index(let i): return ((node as? [Any]).flatMap { $0.indices.contains(i) ? $0[i] : nil }).flatMap { value(at: rest, in: $0) }
        }
    }

    private static func setting(_ route: [JSONPathBuilder.Route], to newValue: Any, in node: Any) -> Any? {
        guard let first = route.first else { return newValue }
        let rest = Array(route.dropFirst())
        switch first {
        case .key(let k):
            guard var d = node as? [String: Any], let child = d[k], let updated = setting(rest, to: newValue, in: child) else { return nil }
            d[k] = updated
            return d
        case .index(let i):
            guard var a = node as? [Any], a.indices.contains(i), let updated = setting(rest, to: newValue, in: a[i]) else { return nil }
            a[i] = updated
            return a
        }
    }

    // MARK: Helpers

    private static func segments(_ c: URLComponents, decoded: Bool = true) -> [String] {
        let raw = decoded ? c.path : c.percentEncodedPath
        return raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    private static func queryDict(_ c: URLComponents) -> [String: String] {
        var d: [String: String] = [:]
        for item in c.queryItems ?? [] { d[item.name] = item.value ?? "" }
        return d
    }

    private static func formDict(_ body: String) -> [String: String] {
        var d: [String: String] = [:]
        for pair in body.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let k = kv.first else { continue }
            let key = String(k).removingPercentEncoding ?? String(k)
            let value = kv.count > 1 ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[1])) : ""
            d[key] = value
        }
        return d
    }

    /// Every scalar leaf of a JSON document, keyed by its JSONPath string.
    private static func leaves(_ root: Any) -> [String: (route: [JSONPathBuilder.Route], value: String)] {
        var out: [String: (route: [JSONPathBuilder.Route], value: String)] = [:]
        func walk(_ node: Any, _ route: [JSONPathBuilder.Route]) {
            if let d = node as? [String: Any] {
                for (k, v) in d { walk(v, route + [.key(k)]) }
            } else if let a = node as? [Any] {
                for (i, v) in a.enumerated() { walk(v, route + [.index(i)]) }
            } else if let s = JSONValue.string(node) {
                out[JSONPathBuilder.path(for: route)] = (route, s)
            }
        }
        walk(root, [])
        return out
    }

    private static func previousSegment(_ location: VariableCandidate.Location, in segs: [String]) -> String? {
        if case .pathSegment(let i) = location, i > 0, segs.indices.contains(i - 1) { return segs[i - 1] }
        return nil
    }

    // MARK: Naming

    private static let queryWords = ["q", "query", "search", "s", "keyword", "keywords", "term", "text", "title", "name"]
    private static let pageWords  = ["page", "p", "pg", "pagenum", "page_no", "paged"]
    private static let skipWords  = ["offset", "skip", "start"]
    private static let limitWords = ["limit", "size", "per_page", "perpage", "count", "pagesize"]

    static func suggestName(_ location: VariableCandidate.Location, a: String, b: String, previousSegment: String?) -> String {
        func fromKey(_ key: String) -> String {
            let k = key.lowercased()
            if queryWords.contains(k) { return "query" }
            if pageWords.contains(k)  { return "page" }
            if skipWords.contains(k)  { return "skip" }
            if limitWords.contains(k) { return "limit" }
            if k.contains("season")   { return "season" }
            if k.contains("episode") || k == "ep" { return "episode" }
            if k == "id" || k.hasSuffix("_id") || k.hasSuffix("id") && k.count <= 6 { return "id" }
            let cleaned = k.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "_" }
            let name = String(String.UnicodeScalarView(cleaned))
            return name.isEmpty ? "value" : name
        }
        switch location {
        case .query(let key), .formBody(let key):
            return fromKey(key)
        case .jsonBody(let route):
            if case .key(let k)? = route.last { return fromKey(k) }
            return "value"
        case .pathSegment:
            let numeric = Int(a) != nil && Int(b) != nil
            if let prev = previousSegment?.lowercased() {
                if ["page", "p"].contains(prev) { return "page" }
                if prev.contains("season") { return "season" }
                if prev.contains("episode") { return "episode" }
            }
            return numeric ? "id" : "id"
        }
    }
}
