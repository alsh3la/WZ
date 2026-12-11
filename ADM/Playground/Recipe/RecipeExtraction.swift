//
//  RecipeExtraction.swift
//  Addon Playground — Stage 2 (task 2.4)
//
//  Evaluates an `Extractor` against a response (or against one item of a list)
//  and applies its filters.
//

import Foundation
import SwiftSoup

// MARK: - Response wrapper (parse once, reuse)

final class ResponseDoc {
    let response: ResolvedResponse
    let text: String
    /// The variables of the step being run (`template` extractors render against them).
    var vars: [String: String] = [:]
    private var jsonLoaded = false
    private var jsonValue: Any?
    private var htmlValue: HTMLDoc?

    init(_ response: ResolvedResponse) {
        self.response = response
        self.text = response.text
    }

    var url: URL { response.url }

    func json() -> Any? {
        if !jsonLoaded { jsonLoaded = true; jsonValue = JSONParse.parse(text) }
        return jsonValue
    }

    func html() throws -> HTMLDoc {
        if let h = htmlValue { return h }
        let h = try HTMLDoc(html: text, baseURL: url)
        htmlValue = h
        return h
    }
}

/// What an extractor runs against.
enum ExtractionNode {
    case response(ResponseDoc)
    case json(Any, ResponseDoc)
    case element(Element, ResponseDoc)

    var doc: ResponseDoc {
        switch self {
        case .response(let d), .json(_, let d), .element(_, let d): return d
        }
    }
}

// MARK: - Extraction

enum Extraction {

    /// First match (or all matches joined, when `rule.join` is set). Nil when nothing matched.
    static func value(of rule: ValueRule, in node: ExtractionNode) throws -> String? {
        let all = try values(rule.from, in: node)
        if let sep = rule.join {
            let joined = all.joined(separator: sep)
            return joined.isEmpty ? nil : joined
        }
        return all.first
    }

    /// Every match, filters applied. Empty matches are dropped unless a `default:` filter supplies one.
    static func values(_ e: Extractor, in node: ExtractionNode) throws -> [String] {
        var raw = try rawValues(e, in: node)
        let filters = e.filters ?? []
        if raw.isEmpty, filters.contains(where: { $0.hasPrefix("default:") }) { raw = [""] }
        let base = node.doc.url
        var out: [String] = []
        for v in raw {
            var value = v
            for f in filters { value = try Filters.apply(f, to: value, base: base) }
            if !value.isEmpty { out.append(value) }
        }
        return out
    }

    // MARK: Raw matches

    private static func rawValues(_ e: Extractor, in node: ExtractionNode) throws -> [String] {
        switch e.kind {
        case .json, .scriptJSON:
            return try jsonMatches(e, node: node).flatMap(JSONValue.strings)

        case .css:
            let elements: [Element]
            switch node {
            case .response(let doc):
                elements = try doc.html().select(e.path)
            case .element(let el, _):
                elements = (e.path.isEmpty || e.path == "&") ? [el] : try HTMLReader.select(e.path, in: el)
            case .json:
                throw RecipeError.unsupported("css extractor inside a JSON item")
            }
            return try elements.map { try HTMLReader.read($0, attr: e.attr) }

        case .regex:
            return try Rx.matches(e.path, in: try text(of: node), group: e.group)

        case .template:
            return [try Template.render(e.path, vars: node.doc.vars, base: node.doc.url)]

        case .header:
            let wanted = e.path.lowercased()
            return node.doc.response.headers.first { $0.key.lowercased() == wanted }.map { [$0.value] } ?? []
        }
    }

    private static func text(of node: ExtractionNode) throws -> String {
        switch node {
        case .response(let d):     return d.text
        case .element(let el, _):  return try el.outerHtml()
        case .json(let any, _):    return JSONValue.string(any) ?? ""
        }
    }

    // MARK: JSON sources

    private static func jsonMatches(_ e: Extractor, node: ExtractionNode) throws -> [Any] {
        switch (e.kind, node) {
        case (.json, .response(let d)):
            guard let root = d.json() else { return [] }
            return JSONPath.evaluate(e.path, in: root)
        case (.json, .json(let any, _)):
            return JSONPath.evaluate(e.path, in: any)
        case (.scriptJSON, .response(let d)):
            for root in try scriptRoots(e, d) {
                let m = JSONPath.evaluate(e.path, in: root)
                if !m.isEmpty { return m }
            }
            return []
        case (.scriptJSON, .json(let any, _)):
            return JSONPath.evaluate(e.path, in: any)
        default:
            throw RecipeError.unsupported("\(e.kind.rawValue) extractor in this scope")
        }
    }

    /// JSON documents found in <script> blocks (optionally isolated with `pattern`).
    private static func scriptRoots(_ e: Extractor, _ doc: ResponseDoc) throws -> [Any] {
        var roots: [Any] = []
        for script in try doc.html().select(e.scope ?? "script") {
            var text = HTMLReader.scriptText(script)
            if text.isEmpty { text = (try? script.html()) ?? "" }
            if let pattern = e.pattern {
                guard let isolated = try Rx.matches(pattern, in: text, group: 1,
                                                    options: [.dotMatchesLineSeparators]).first else { continue }
                text = isolated
            }
            if let obj = JSONParse.parse(text) { roots.append(obj) }
        }
        return roots
    }

    // MARK: Lists

    /// The nodes a list extractor matches (one per repeating item).
    static func listNodes(_ list: Extractor, doc: ResponseDoc) throws -> [ExtractionNode] {
        switch list.kind {
        case .json, .scriptJSON:
            var matches = try jsonMatches(list, node: .response(doc))
            // One match that is itself an array → its elements are the items.
            if matches.count == 1, let arr = matches[0] as? [Any] { matches = arr }
            return matches.map { .json($0, doc) }
        case .css:
            return try doc.html().select(list.path).map { .element($0, doc) }
        case .regex:
            // Each match is one item (a string); read it with a json `$` field.
            return try Rx.matches(list.path, in: doc.text, group: list.group).map { .json($0, doc) }
        default:
            throw RecipeError.unsupported("a list of kind “\(list.kind.rawValue)”")
        }
    }

    /// Keep-rules: every listed field must match its regex.
    static func passes(_ item: [String: String], only: [String: String]) -> Bool {
        for (field, pattern) in only {
            let value = item[field] ?? ""
            guard let re = try? Rx.compile(pattern),
                  re.firstMatch(in: value, range: NSRange(location: 0, length: (value as NSString).length)) != nil
            else { return false }
        }
        return true
    }

    static func items(_ rule: ItemsRule, response doc: ResponseDoc) throws -> (items: [[String: String]], warnings: [String]) {
        var warnings: [String] = []
        let nodes = try listNodes(rule.list, doc: doc)

        if nodes.isEmpty { warnings.append("list “\(rule.list.path)” matched nothing") }

        var items: [[String: String]] = []
        var dropped = 0
        var filtered = 0
        for node in nodes {
            var item: [String: String] = [:]
            var valid = true
            for field in rule.fields {
                if let v = try value(of: field, in: node), !v.isEmpty {
                    item[field.name] = v
                } else if field.isRequired {
                    valid = false
                    break
                }
            }
            if valid {
                if let only = rule.only, !only.isEmpty, !passes(item, only: only) { filtered += 1 } else { items.append(item) }
            } else { dropped += 1 }
        }
        if dropped > 0 { warnings.append("\(dropped) item(s) dropped (required field missing)") }
        if filtered > 0 { warnings.append("\(filtered) item(s) filtered out by the keep-rules") }
        if rule.reverse == true { items.reverse() }

        if let key = rule.unique {
            var seen = Set<String>()
            items = items.filter { item in
                guard let v = item[key], !v.isEmpty else { return true }
                return seen.insert(v).inserted
            }
        }
        if let limit = rule.limit { items = Array(items.prefix(limit)) }
        return (items, warnings)
    }
}
