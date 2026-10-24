//
//  JSONPathBuilder.swift
//  Addon Playground — Stage 3 (task 3.2, logic)
//
//  Turns a tapped JSON node (a route from the root) into the JSONPath strings the
//  recipe needs, and builds the tree model the picker UI shows.
//

import Foundation

enum JSONPathBuilder {

    enum Route: Hashable {
        case key(String)
        case index(Int)
    }

    /// `[.key("a"), .index(0), .key("b-c")]` → `$.a[0].b-c`
    static func path(for route: [Route]) -> String {
        var s = "$"
        for r in route {
            switch r {
            case .index(let i): s += "[\(i)]"
            case .key(let k):   s += isPlainKey(k) ? ".\(k)" : "['\(k)']"
            }
        }
        return s
    }

    /// Splits a route at its LAST array index: the array is the list, the rest is the field
    /// path relative to one item.
    ///   `$.data.results[3].info.title` → list `$.data.results`, field `$.info.title`
    static func split(_ route: [Route]) -> (list: String, field: String)? {
        guard let i = route.lastIndex(where: { if case .index = $0 { return true } else { return false } })
        else { return nil }
        return (path(for: Array(route[..<i])), path(for: Array(route[(i + 1)...])))
    }

    private static func isPlainKey(_ k: String) -> Bool {
        !k.isEmpty && !k.contains(where: { ".[]'\" *$".contains($0) })
    }
}

// MARK: - Tree model for the picker

struct JSONNode: Identifiable {
    let id = UUID()
    var route: [JSONPathBuilder.Route]
    var label: String
    var preview: String
    var isContainer: Bool
    var children: [JSONNode]
    /// More elements existed than `maxChildren`.
    var truncated: Bool = false

    var path: String { JSONPathBuilder.path(for: route) }

    static func build(_ any: Any, route: [JSONPathBuilder.Route] = [], label: String = "$",
                      maxChildren: Int = 100, maxDepth: Int = 12) -> JSONNode {
        if maxDepth > 0, let dict = any as? [String: Any] {
            let keys = dict.keys.sorted()
            let kids = keys.prefix(maxChildren).compactMap { k in dict[k].map {
                build($0, route: route + [.key(k)], label: k, maxChildren: maxChildren, maxDepth: maxDepth - 1)
            } }
            return JSONNode(route: route, label: label, preview: "{\(keys.count)}", isContainer: true,
                            children: kids, truncated: keys.count > maxChildren)
        }
        if maxDepth > 0, let arr = any as? [Any] {
            let kids = arr.prefix(maxChildren).enumerated().map { i, v in
                build(v, route: route + [.index(i)], label: "[\(i)]", maxChildren: maxChildren, maxDepth: maxDepth - 1)
            }
            return JSONNode(route: route, label: label, preview: "[\(arr.count)]", isContainer: true,
                            children: kids, truncated: arr.count > maxChildren)
        }
        var text = JSONValue.string(any) ?? "null"
        if text.count > 80 { text = String(text.prefix(80)) + "…" }
        return JSONNode(route: route, label: label, preview: text, isContainer: false, children: [])
    }
}

// MARK: - Field naming

/// Suggests the addon field a JSON key / CSS class / tag most likely represents.
enum FieldNaming {

    private static let table: [(field: String, words: [String])] = [
        ("id",          ["id", "slug", "uid", "code"]),
        ("name",        ["name", "title", "heading", "h1", "h2", "h3"]),
        ("poster",      ["poster", "img", "image", "thumb", "thumbnail", "cover", "picture", "photo"]),
        ("background",  ["background", "backdrop", "banner", "fanart"]),
        ("year",        ["year", "released", "release", "date"]),
        ("description", ["desc", "description", "overview", "summary", "plot", "synopsis", "about"]),
        ("url",         ["url", "link", "href", "file", "src", "stream", "source", "m3u8", "embed"]),
        ("quality",     ["quality", "res", "resolution", "label"]),
        ("season",      ["season"]),
        ("episode",     ["episode", "ep"]),
        ("genres",      ["genre", "genres", "category", "categories", "tags"])
    ]

    static func suggest(fromKey key: String) -> String? {
        let k = key.lowercased()
        if let exact = table.first(where: { $0.words.contains(k) }) { return exact.field }
        if ["number", "num", "nr"].contains(k) { return "episode" }   // exact only: "phone_number" must not match
        // Substring match, only for words long enough not to match by accident ("ep" in "keep").
        return table.first { row in row.words.contains { $0.count >= 4 && k.contains($0) } }?.field
    }
}
