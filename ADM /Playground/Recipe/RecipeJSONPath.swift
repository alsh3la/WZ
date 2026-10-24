//
//  RecipeJSONPath.swift
//  Addon Playground — Stage 2 (task 2.4)
//
//  JSONPath-lite over Foundation JSON (`Any`):
//      $.a.b      a.b          dotted keys
//      $['a-b']   $["a b"]     quoted keys
//      $.items[0] [-1]         index, negative from the end
//      $.items[*]  $.map.*     wildcard (array elements / object values)
//      $..title                recursive descent for a key
//

import Foundation

enum JSONPath {

    private enum Segment {
        case key(String)
        case index(Int)
        case wildcard
        case recursive(String)
    }

    static func evaluate(_ path: String, in root: Any) -> [Any] {
        guard let segments = parse(path) else { return [] }
        var current: [Any] = [root]
        for segment in segments {
            var next: [Any] = []
            for node in current {
                switch segment {
                case .key(let k):
                    if let d = node as? [String: Any], let v = d[k] { next.append(v) }
                case .index(let i):
                    if let a = node as? [Any] {
                        let idx = i >= 0 ? i : a.count + i
                        if a.indices.contains(idx) { next.append(a[idx]) }
                    }
                case .wildcard:
                    if let a = node as? [Any] { next += a }
                    else if let d = node as? [String: Any] { next += d.keys.sorted().compactMap { d[$0] } }
                case .recursive(let k):
                    collect(key: k, in: node, into: &next)
                }
            }
            current = next
        }
        return current
    }

    private static func collect(key: String, in node: Any, into out: inout [Any]) {
        if let d = node as? [String: Any] {
            if let v = d[key] { out.append(v) }
            for k in d.keys.sorted() { if let child = d[k] { collect(key: key, in: child, into: &out) } }
        } else if let a = node as? [Any] {
            for child in a { collect(key: key, in: child, into: &out) }
        }
    }

    private static func parse(_ raw: String) -> [Segment]? {
        let chars = Array(raw.trimmingCharacters(in: .whitespaces))
        var i = 0
        var segments: [Segment] = []
        if i < chars.count, chars[i] == "$" { i += 1 }

        func readName() -> String {
            var name = ""
            while i < chars.count, chars[i] != ".", chars[i] != "[" { name.append(chars[i]); i += 1 }
            return name
        }

        while i < chars.count {
            let c = chars[i]
            if c == "." {
                if i + 1 < chars.count, chars[i + 1] == "." {
                    i += 2
                    let name = readName()
                    if name.isEmpty { return nil }
                    segments.append(.recursive(name))
                } else {
                    i += 1
                    let name = readName()
                    if name.isEmpty { return nil }
                    segments.append(name == "*" ? .wildcard : .key(name))
                }
            } else if c == "[" {
                guard let close = chars[i...].firstIndex(of: "]") else { return nil }
                let inner = String(chars[(i + 1)..<close]).trimmingCharacters(in: .whitespaces)
                i = close + 1
                if inner == "*" {
                    segments.append(.wildcard)
                } else if let n = Int(inner) {
                    segments.append(.index(n))
                } else if inner.count >= 2,
                          (inner.hasPrefix("'") && inner.hasSuffix("'")) || (inner.hasPrefix("\"") && inner.hasSuffix("\"")) {
                    segments.append(.key(String(inner.dropFirst().dropLast())))
                } else if !inner.isEmpty {
                    segments.append(.key(inner))
                } else {
                    return nil
                }
            } else {
                let name = readName()          // path written without a leading "$." (e.g. "a.b")
                if name.isEmpty { return nil }
                segments.append(.key(name))
            }
        }
        return segments
    }
}

// MARK: - Value → string

enum JSONValue {
    static func string(_ any: Any) -> String? {
        switch any {
        case is NSNull:
            return nil
        case let s as String:
            return s
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            let d = n.doubleValue
            if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
            return n.stringValue
        default:
            guard JSONSerialization.isValidJSONObject(any),
                  let data = try? JSONSerialization.data(withJSONObject: any, options: [.sortedKeys, .withoutEscapingSlashes])
            else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }

    /// Arrays expand to their elements; everything else is one value.
    static func strings(_ any: Any) -> [String] {
        if let a = any as? [Any] { return a.compactMap(string) }
        return string(any).map { [$0] } ?? []
    }
}

enum JSONParse {
    static func parse(_ text: String) -> Any? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        guard !t.isEmpty else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(t.utf8), options: [.fragmentsAllowed])
    }
}
