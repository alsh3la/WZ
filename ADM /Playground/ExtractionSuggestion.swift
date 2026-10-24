//
//  ExtractionSuggestion.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  ExtractionSuggester.swift
//  Addon Playground — Stage 3 helper ("Suggest rules")
//
//  Reads the recorded response of a step and proposes what the step editor would
//  otherwise make you tap by hand:
//
//    • Extraction  values / lists / item fields (JSON, HTML, JSON inside <script>)
//    • Variables   query / page parameters (from two recordings, or from one)
//    • Chain       "this request contains a value that another step extracts"
//
//  Every proposed rule is RUN through the real extraction engine before it is offered,
//  so what you see (count, sample) is exactly what the recipe will produce.
//

import Foundation
import SwiftSoup

// MARK: - Result types

struct ExtractionSuggestion: Identifiable, Sendable {
    enum Confidence: String, Sendable {
        case high = "High", medium = "Medium", low = "Low"
        init(score: Double) { self = score >= 0.7 ? .high : (score >= 0.45 ? .medium : .low) }
    }

    let id = UUID()
    var title: String
    var detail: String
    /// A list rule (with its item fields), or nil for a values-only suggestion.
    var items: ItemsRule?
    var values: [ValueRule] = []
    var score: Double
    /// Up to 3 extracted items, or one dictionary of values.
    var sample: [[String: String]]
    var warnings: [String] = []

    var confidence: Confidence { Confidence(score: score) }
}

struct ChainHint: Identifiable {
    let id = UUID()
    var title: String
    var detail: String
    var apply: @MainActor (RecipeEditorModel) -> Void
}

struct StepAdvice {
    var extraction: [ExtractionSuggestion] = []
    var variables: [VariableCandidate] = []
    var chain: [ChainHint] = []
    var isEmpty: Bool { extraction.isEmpty && variables.isEmpty && chain.isEmpty }
}

// MARK: - Suggester

enum ExtractionSuggester {

    // MARK: Entry point

    /// `body` is what a scraper receives; `rendered` (documents only) is the DOM after JS ran.
    static func suggest(role: StepRole, body: String, rendered: String?, url: URL) -> [ExtractionSuggestion] {
        var found = analyze(role: role, text: body, url: url)
        if found.isEmpty, let rendered, rendered != body {
            found = analyze(role: role, text: rendered, url: url).map { s in
                var s = s
                s.warnings.append("Only found in the rendered page, not in the plain HTML a scraper receives. Turn on “Load through WebView” for this step.")
                return s
            }
        }
        return Array(found.sorted { $0.score > $1.score }.prefix(6))
    }

    private static func analyze(role: StepRole, text: String, url: URL) -> [ExtractionSuggestion] {
        let doc = ResponseDoc(ResolvedResponse(status: 200, url: url, headers: [:], body: Data(text.utf8)))
        var out: [ExtractionSuggestion] = []
        if let root = doc.json(), root is [String: Any] || root is [Any] {
            out = jsonSuggestions(role: role, root: root, kind: .json, scope: nil, pattern: nil, doc: doc, origin: "")
        } else if let html = try? doc.html() {
            out = htmlSuggestions(role: role, doc: doc, html: html)
            out += scriptSuggestions(role: role, doc: doc, html: html)
        }
        return out
    }

    // MARK: - JSON

    private static func jsonSuggestions(role: StepRole, root: Any, kind: ExtractorKind, scope: String?, pattern: String?,
                                        doc: ResponseDoc, origin: String) -> [ExtractionSuggestion] {
        var out: [ExtractionSuggestion] = []
        switch role {
        case .helper:
            if let s = jsonTokens(root: root, kind: kind, scope: scope, pattern: pattern, doc: doc, origin: origin) { out.append(s) }
        case .meta:
            if let s = jsonMeta(root: root, kind: kind, scope: scope, pattern: pattern, doc: doc, origin: origin) { out.append(s) }
            out += jsonLists(role: role, root: root, kind: kind, scope: scope, pattern: pattern, doc: doc, origin: origin)
        default:
            out += jsonLists(role: role, root: root, kind: kind, scope: scope, pattern: pattern, doc: doc, origin: origin)
        }
        return out
    }

    private struct ArrayCandidate {
        var route: [JSONPathBuilder.Route]
        var elements: [[String: Any]]
    }

    /// Every array whose elements are all objects.
    private static func arrays(in root: Any) -> [ArrayCandidate] {
        var found: [ArrayCandidate] = []
        func walk(_ node: Any, _ route: [JSONPathBuilder.Route], _ depth: Int) {
            guard depth < 8 else { return }
            if let d = node as? [String: Any] {
                for k in d.keys.sorted() { if let v = d[k] { walk(v, route + [.key(k)], depth + 1) } }
            } else if let a = node as? [Any] {
                let dicts = a.compactMap { $0 as? [String: Any] }
                if !dicts.isEmpty, dicts.count == a.count {
                    found.append(ArrayCandidate(route: route, elements: dicts))
                } else if let first = a.first {
                    walk(first, route + [.index(0)], depth + 1)
                }
            }
        }
        walk(root, [], 0)
        return found
    }

    private static func jsonLists(role: StepRole, root: Any, kind: ExtractorKind, scope: String?, pattern: String?,
                                  doc: ResponseDoc, origin: String) -> [ExtractionSuggestion] {
        var out: [ExtractionSuggestion] = []
        let minCount = role == .streams ? 1 : 2
        for cand in arrays(in: root).prefix(40) where cand.elements.count >= minCount {
            let picks = fieldPicks(cand.elements, role: role)
            let fields = rules(from: picks, role: role)
            let names = fields.map(\.name)
            guard !fields.isEmpty, satisfies(role, names) else { continue }
            if role == .meta, !(names.contains("episode") || names.contains("season")) { continue }

            let path = JSONPathBuilder.path(for: cand.route)
            let rule = ItemsRule(list: Extractor(kind: kind, path: path, scope: scope, pattern: pattern),
                                 fields: fields, unique: uniqueKey(fields))
            guard let result = try? Extraction.items(rule, response: doc), !result.items.isEmpty else { continue }

            out.append(ExtractionSuggestion(
                title: "\(origin)\(listNoun(role)) — \(path)",
                detail: detail(items: result.items, fields: fields),
                items: rule,
                score: score(items: result.items, rule: rule, role: role, bonus: 0),
                sample: Array(result.items.prefix(3)),
                warnings: result.warnings))
        }
        return out
    }

    // MARK: JSON · item fields

    private struct Pick {
        var path: String
        var score: Double
        var filters: [String]?
    }

    private static let canonicalKeys: Set<String> = [
        "id", "name", "title", "poster", "year", "url", "description", "quality", "season", "episode"
    ]

    private static func fieldPicks(_ elements: [[String: Any]], role: StepRole) -> [String: Pick] {
        let sampleItems = Array(elements.prefix(20))
        var byPath: [String: (key: String, depth: Int, values: [String])] = [:]
        for item in sampleItems {
            var found: [(route: [JSONPathBuilder.Route], value: String)] = []
            collectLeaves(item, route: [], depth: 0, into: &found)
            for leaf in found {
                let path = JSONPathBuilder.path(for: leaf.route)
                var entry = byPath[path] ?? (key: lastKey(leaf.route), depth: leaf.route.count, values: [])
                entry.values.append(leaf.value)
                byPath[path] = entry
            }
        }

        var best: [String: Pick] = [:]
        for path in byPath.keys.sorted() {
            guard let entry = byPath[path], !entry.values.isEmpty else { continue }
            let coverage = Double(entry.values.count) / Double(sampleItems.count)
            guard coverage >= 0.5,
                  let g = guess(key: entry.key, values: entry.values, role: role, forItems: true) else { continue }
            let exact = canonicalKeys.contains(entry.key.lowercased())
            let s = coverage * 10 + (exact ? 4 : 0) - Double(entry.depth) * 1.5 - Double(entry.key.count) * 0.05
            if best[g.field] == nil || s > best[g.field]!.score {
                best[g.field] = Pick(path: path, score: s, filters: g.filters)
            }
        }
        return best
    }

    private static func rules(from picks: [String: Pick], role: StepRole) -> [ValueRule] {
        let order: [String]
        let required: Set<String>
        switch role {
        case .search, .catalog: order = ["id", "name", "poster", "year", "url"]; required = ["id", "name", "url"]
        case .meta:             order = ["season", "episode", "title", "id", "url"]; required = []
        case .streams:          order = ["url", "title", "quality"]; required = ["url"]
        case .helper:           order = []; required = []
        }
        return order.compactMap { field in
            picks[field].map { p in
                ValueRule(name: field, from: Extractor(kind: .json, path: p.path, filters: p.filters),
                          required: required.contains(field) ? true : nil)
            }
        }
    }

    /// Maps a JSON key (+ what its value looks like) to an addon field name.
    private static func guess(key: String, values: [String], role: StepRole, forItems: Bool) -> (field: String, filters: [String]?)? {
        let sample = values.first ?? ""
        let lower = key.lowercased()
        var field = FieldNaming.suggest(fromKey: key)
        if field == nil, lower.hasSuffix("_id") || key.hasSuffix("Id") { field = "id" }

        let linkish = sample.hasPrefix("http://") || sample.hasPrefix("https://") || sample.hasPrefix("//") || sample.hasPrefix("/")
        let image = looksLikeImage(sample)
        let media = looksLikeMedia(sample)

        if image, field == nil || field == "url" {
            field = (lower.contains("back") || lower.contains("banner") || lower.contains("fanart")) ? "background" : "poster"
        }
        if media, field == nil { field = "url" }
        guard var f = field else { return nil }

        var filters: [String]?
        switch f {
        case "url":
            guard linkish || media else { return nil }
        case "poster", "background":
            guard linkish || image else { return nil }
        case "id":
            guard sample.count <= 80 else { return nil }
        case "year":
            guard sample.range(of: "(19|20)\\d{2}", options: .regularExpression) != nil else { return nil }
            if !(sample.count == 4 && Int(sample) != nil) { filters = ["regex:((?:19|20)\\d{2})"] }
        case "season", "episode":
            if forItems && role != .meta { return nil }
            if Int(sample) == nil {
                guard sample.range(of: "\\d", options: .regularExpression) != nil else { return nil }
                filters = ["regex:(\\d+)"]
            }
        case "genres":
            if forItems { return nil }
        default:
            break
        }

        if forItems, role == .meta || role == .streams, f == "name" { f = "title" }
        if forItems, role == .meta, f == "year" { return nil }
        if !forItems, role == .meta, f == "year" { f = "releaseInfo" }
        return (f, filters)
    }

    private static func collectLeaves(_ node: Any, route: [JSONPathBuilder.Route], depth: Int,
                                      into out: inout [(route: [JSONPathBuilder.Route], value: String)]) {
        if let d = node as? [String: Any] {
            guard depth < 3 else { return }
            for k in d.keys.sorted() {
                if let v = d[k] { collectLeaves(v, route: route + [.key(k)], depth: depth + 1, into: &out) }
            }
        } else if node is [Any] || node is NSNull {
            return
        } else if let s = JSONValue.string(node), !s.isEmpty {
            out.append((route: route, value: s))
        }
    }

    private static func lastKey(_ route: [JSONPathBuilder.Route]) -> String {
        if case .key(let k)? = route.last { return k }
        return ""
    }

    // MARK: JSON · meta values

    private struct MetaLeaf {
        var field: String
        var route: [JSONPathBuilder.Route]
        var suffix: String
        var join: String?
        var filters: [String]?
        var score: Double
    }

    private static let metaFields = ["name", "poster", "background", "description", "releaseInfo", "genres"]

    private static func metaLeaves(of d: [String: Any]) -> [String: MetaLeaf] {
        var best: [String: MetaLeaf] = [:]
        func consider(_ leaf: MetaLeaf) {
            if best[leaf.field] == nil || leaf.score > best[leaf.field]!.score { best[leaf.field] = leaf }
        }

        var found: [(route: [JSONPathBuilder.Route], value: String)] = []
        collectLeaves(d, route: [], depth: 1, into: &found)
        for leaf in found {
            let key = lastKey(leaf.route)
            guard let g = guess(key: key, values: [leaf.value], role: .meta, forItems: false),
                  metaFields.contains(g.field) else { continue }
            var s = (canonicalKeys.contains(key.lowercased()) ? 4.0 : 0) - Double(leaf.route.count) * 1.5
            if g.field == "description" { s += Double(min(leaf.value.count, 400)) / 100 }
            consider(MetaLeaf(field: g.field, route: leaf.route, suffix: "", join: nil, filters: g.filters, score: s))
        }

        // genres given as an array
        for k in d.keys.sorted() {
            guard FieldNaming.suggest(fromKey: k) == "genres", let a = d[k] as? [Any], !a.isEmpty else { continue }
            if a.allSatisfy({ $0 is String }) {
                consider(MetaLeaf(field: "genres", route: [.key(k)], suffix: "", join: ",", filters: nil, score: 6))
            } else if let sub = ["name", "title"].first(where: { key in a.allSatisfy { ($0 as? [String: Any])?[key] is String } }) {
                consider(MetaLeaf(field: "genres", route: [.key(k)], suffix: "[*].\(sub)", join: ",", filters: nil, score: 6))
            }
        }
        return best
    }

    private static func jsonMeta(root: Any, kind: ExtractorKind, scope: String?, pattern: String?,
                                 doc: ResponseDoc, origin: String) -> ExtractionSuggestion? {
        var bestNode: (route: [JSONPathBuilder.Route], leaves: [String: MetaLeaf])?
        func visit(_ node: Any, _ route: [JSONPathBuilder.Route], _ depth: Int) {
            if route.isEmpty, let a = node as? [Any], let first = a.first {
                visit(first, [.index(0)], 1)
                return
            }
            guard depth <= 5, let d = node as? [String: Any] else { return }
            let leaves = metaLeaves(of: d)
            if leaves["name"] != nil, leaves.count >= 2, bestNode == nil || leaves.count > bestNode!.leaves.count {
                bestNode = (route, leaves)
            }
            for k in d.keys.sorted() { if let v = d[k] { visit(v, route + [.key(k)], depth + 1) } }
        }
        visit(root, [], 0)
        guard let best = bestNode else { return nil }

        var rules: [ValueRule] = []
        var sample: [String: String] = [:]
        for field in metaFields {
            guard let leaf = best.leaves[field] else { continue }
            let path = JSONPathBuilder.path(for: best.route + leaf.route) + leaf.suffix
            let rule = ValueRule(name: field,
                                 from: Extractor(kind: kind, path: path, filters: leaf.filters, scope: scope, pattern: pattern),
                                 join: leaf.join, required: field == "name" ? true : nil)
            if let v = try? Extraction.value(of: rule, in: .response(doc)), !v.isEmpty {
                rules.append(rule)
                sample[field] = String(v.prefix(80))
            }
        }
        guard rules.contains(where: { $0.name == "name" }), rules.count >= 2 else { return nil }

        let names = rules.map(\.name)
        let s = 0.3 + min(Double(rules.count), 5) / 5 * 0.5 + (names.contains("description") ? 0.1 : 0) + (names.contains("poster") ? 0.1 : 0)
        return ExtractionSuggestion(
            title: "\(origin)Details — \(JSONPathBuilder.path(for: best.route))",
            detail: names.joined(separator: ", ") + (sample["name"].map { "\ne.g. \($0)" } ?? ""),
            items: nil, values: rules, score: min(1, s), sample: [sample])
    }

    // MARK: JSON · helper tokens

    private static func jsonTokens(root: Any, kind: ExtractorKind, scope: String?, pattern: String?,
                                   doc: ResponseDoc, origin: String) -> ExtractionSuggestion? {
        guard root is [String: Any] else { return nil }
        let words = ["token", "key", "hash", "sid", "nonce", "csrf", "signature", "secret", "session", "auth", "expires"]
        var found: [(route: [JSONPathBuilder.Route], value: String)] = []
        collectLeaves(root, route: [], depth: 0, into: &found)

        var rules: [ValueRule] = []
        var sample: [String: String] = [:]
        var used = Set<String>()
        for leaf in found where leaf.value.count >= 4 {
            let key = lastKey(leaf.route)
            guard words.contains(where: { key.lowercased().contains($0) }) else { continue }
            var name = sanitize(key)
            var n = 2
            let base = name
            while !used.insert(name).inserted { name = "\(base)\(n)"; n += 1 }
            let rule = ValueRule(name: name, from: Extractor(kind: kind, path: JSONPathBuilder.path(for: leaf.route), scope: scope, pattern: pattern))
            if let v = try? Extraction.value(of: rule, in: .response(doc)), !v.isEmpty {
                rules.append(rule)
                sample[name] = String(v.prefix(40))
            }
            if rules.count >= 6 { break }
        }
        guard !rules.isEmpty else { return nil }
        return ExtractionSuggestion(
            title: "\(origin)Token / session values",
            detail: rules.map(\.name).joined(separator: ", ") + "\nLater steps can use them as {{<stepID>.<name>}}",
            items: nil, values: rules, score: min(1, 0.55 + 0.1 * Double(rules.count)), sample: [sample])
    }

    // MARK: - HTML

    private static func htmlSuggestions(role: StepRole, doc: ResponseDoc, html: HTMLDoc) -> [ExtractionSuggestion] {
        switch role {
        case .search, .catalog: return htmlLists(role: role, doc: doc, html: html)
        case .meta:             return htmlMeta(doc: doc, html: html) + htmlLists(role: .meta, doc: doc, html: html)
        case .streams:          return htmlStreams(doc: doc, html: html)
        case .helper:           return htmlHelper(doc: doc, html: html)
        }
    }

    // MARK: HTML · repeating lists

    private struct RepeatGroup {
        var parent: Element
        var elements: [Element]
        var rough: Double
    }

    private static func htmlLists(role: StepRole, doc: ResponseDoc, html: HTMLDoc) -> [ExtractionSuggestion] {
        guard let all = try? html.select("body *") else { return [] }
        let minCount = role == .meta ? 2 : 3
        let skipTags: Set<String> = ["br", "hr", "script", "style", "meta", "link", "option", "span", "i", "b", "em", "strong",
                                     "svg", "path", "td", "th", "source", "input", "button", "label", "p"]

        // 1. Find sibling groups that repeat (same tag + same stable classes).
        var groups: [RepeatGroup] = []
        for parent in all.prefix(20_000) {
            let kids = parent.children().array()
            guard kids.count >= minCount else { continue }
            var buckets: [String: [Element]] = [:]
            for kid in kids {
                let tag = kid.tagName()
                guard !skipTags.contains(tag) else { continue }
                let signature = tag + "." + SelectorGenerator.stableClasses(kid).sorted().joined(separator: ".")
                buckets[signature, default: []].append(kid)
            }
            for (_, els) in buckets where els.count >= minCount {
                let rough = roughScore(els)
                if rough > 0 { groups.append(RepeatGroup(parent: parent, elements: els, rough: rough)) }
            }
        }

        // 2. Turn the best groups into rules and VERIFY them with the real engine.
        var out: [ExtractionSuggestion] = []
        var seen = Set<String>()
        for g in groups.sorted(by: { $0.rough > $1.rough }).prefix(12) {
            guard let sel = SelectorGenerator.listSelector(for: g.elements), sel.coversAll,
                  seen.insert(sel.selector).inserted else { continue }
            var fields = htmlFields(for: g.elements, role: role)
            guard !fields.isEmpty, satisfies(role, fields.map(\.name)) else { continue }

            func build(_ f: [ValueRule]) -> ItemsRule {
                ItemsRule(list: Extractor(kind: .css, path: sel.selector, fingerprint: ElementFingerprint(g.elements[0])),
                          fields: f, unique: uniqueKey(f))
            }
            var rule = build(fields)
            guard var result = try? Extraction.items(rule, response: doc), result.items.count >= minCount else { continue }

            // An `id` that repeats (e.g. every link ends in "watch") is useless: drop it, keep the url.
            if fields.contains(where: { $0.name == "id" }) {
                let ids = result.items.compactMap { $0["id"] }
                if Double(Set(ids).count) < Double(result.items.count) * 0.8 {
                    fields.removeAll { $0.name == "id" }
                    rule = build(fields)
                    guard let again = try? Extraction.items(rule, response: doc), again.items.count >= minCount else { continue }
                    result = again
                }
            }

            var bonus = -ancestorPenalty(g.parent)
            if role == .meta {
                let episodes = result.items.filter { looksLikeEpisode(($0["title"] ?? "") + " " + ($0["url"] ?? "")) }.count
                guard Double(episodes) >= Double(result.items.count) * 0.5 else { continue }
                bonus += 0.2
            }

            var warnings = result.warnings
            if sel.matchCount > g.elements.count * 2 {
                warnings.append("The selector also matches \(sel.matchCount - g.elements.count) similar elements elsewhere on the page.")
            }
            out.append(ExtractionSuggestion(
                title: "\(listNoun(role)) — \(sel.selector)",
                detail: detail(items: result.items, fields: fields),
                items: rule,
                score: score(items: result.items, rule: rule, role: role, bonus: bonus),
                sample: Array(result.items.prefix(3)),
                warnings: warnings))
        }
        return out
    }

    /// Cheap pre-filter: repeating things that contain links (and ideally images).
    private static func roughScore(_ els: [Element]) -> Double {
        let sample = Array(els.prefix(12))
        var links = 0, images = 0
        for el in sample {
            if ((try? el.select("a[href]").array().count) ?? 0) > 0 { links += 1 }
            if ((try? el.select("img").array().count) ?? 0) > 0 { images += 1 }
        }
        let n = Double(sample.count)
        guard Double(links) / n >= 0.7 else { return 0 }
        return Double(links) / n * 0.5 + Double(images) / n * 0.3 + min(Double(els.count), 30) / 30 * 0.2
    }

    /// Menus, footers, sidebars and pagination are repeating links too, but rarely what we want.
    private static func ancestorPenalty(_ el: Element) -> Double {
        var current: Element? = el
        while let e = current {
            let hay = ((try? e.className()) ?? "").lowercased() + " " + e.id().lowercased()
            if ["nav", "footer", "header", "aside"].contains(e.tagName()) { return 0.35 }
            if ["menu", "navbar", "footer", "sidebar", "breadcrumb", "pagination", "widget"].contains(where: { hay.contains($0) }) { return 0.3 }
            current = e.parent()
        }
        return 0
    }

    /// Field rules from the first item of the group (the engine then validates them on all items).
    private static func htmlFields(for elements: [Element], role: StepRole) -> [ValueRule] {
        guard let item = elements.first else { return [] }

        func rel(_ el: Element) -> String { SelectorGenerator.relativeSelector(for: el, within: item) }
        func css(_ el: Element, attr: String? = nil, filters: [String]? = nil) -> Extractor {
            Extractor(kind: .css, path: rel(el), attr: attr, filters: filters, fingerprint: ElementFingerprint(el))
        }
        func cleanText(_ el: Element) -> String {
            ((try? el.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func firstElement(_ selector: String, where ok: (Element) -> Bool = { _ in true }) -> Element? {
            ((try? item.select(selector).array()) ?? []).first(where: ok)
        }

        let link = firstElement("a[href]") { el in
            let h = ((try? el.attr("href")) ?? "").lowercased()
            return !h.isEmpty && !h.hasPrefix("#") && !h.hasPrefix("javascript")
        }

        // Name: heading → title/name class → link title → link text → image alt.
        var nameEl: Element?
        var nameAttr: String?
        let textFits: (Element) -> Bool = { (2...120).contains(cleanText($0).count) }
        if let h = firstElement("h1, h2, h3, h4, h5, h6", where: textFits) {
            nameEl = h
        } else if let t = firstElement("[class*=title], [class*=name]", where: textFits) {
            nameEl = t
        } else if let l = link, let title = try? l.attr("title"), !title.isEmpty {
            nameEl = l; nameAttr = "title"
        } else if let l = link, textFits(l) {
            nameEl = l
        } else if let img = firstElement("img", where: { !(((try? $0.attr("alt")) ?? "").isEmpty) }) {
            nameEl = img; nameAttr = "alt"
        }

        let urlRule = link.map { ValueRule(name: "url", from: css($0, attr: "abs:href"), required: true) }
        let idRule = link.map {
            ValueRule(name: "id", from: css($0, attr: "abs:href", filters: ["regex:([^/?#]+)/?(?:[?#].*)?$"]), required: true)
        }
        let nameRule = nameEl.map { ValueRule(name: role == .meta ? "title" : "name", from: css($0, attr: nameAttr), required: role == .meta ? nil : true) }

        switch role {
        case .meta:
            var rules: [ValueRule] = []
            if let urlRule { rules.append(urlRule) }
            if let nameRule { rules.append(nameRule) }
            if let el = nameEl, nameAttr == nil, cleanText(el).range(of: "\\d", options: .regularExpression) != nil {
                rules.append(ValueRule(name: "episode", from: css(el, filters: ["regex:(\\d+)"])))
            } else if let l = link, cleanText(l).range(of: "\\d", options: .regularExpression) != nil {
                rules.append(ValueRule(name: "episode", from: css(l, filters: ["regex:(\\d+)"])))
            }
            return rules
        default:
            var rules: [ValueRule] = []
            if let idRule { rules.append(idRule) }
            if let nameRule { rules.append(nameRule) }
            if let img = firstElement("img"), let attr = SelectorGenerator.suggestedAttr(for: img) {
                rules.append(ValueRule(name: "poster", from: css(img, attr: attr)))
            }
            if let y = firstElement("[class*=year], [class*=date], [itemprop=datePublished], time",
                                    where: { cleanText($0).range(of: "(19|20)\\d{2}", options: .regularExpression) != nil }) {
                rules.append(ValueRule(name: "year", from: css(y, filters: ["regex:((?:19|20)\\d{2})"])))
            }
            if let urlRule { rules.append(urlRule) }
            return rules
        }
    }

    // MARK: HTML · single values (meta)

    private static func firstValue(_ e: Extractor, in doc: ResponseDoc) -> String? {
        (try? Extraction.values(e, in: .response(doc)))?.first
    }

    private static func htmlMeta(doc: ResponseDoc, html: HTMLDoc) -> [ExtractionSuggestion] {
        var rules: [ValueRule] = []
        var sample: [String: String] = [:]

        func css(_ path: String, attr: String? = nil, filters: [String]? = nil) -> Extractor {
            Extractor(kind: .css, path: path, attr: attr, filters: filters)
        }
        func tryRule(_ name: String, _ candidates: [Extractor], join: String? = nil, required: Bool? = nil) {
            for e in candidates {
                let rule = ValueRule(name: name, from: e, join: join, required: required)
                if let v = try? Extraction.value(of: rule, in: .response(doc)), !v.isEmpty {
                    rules.append(rule)
                    sample[name] = String(v.prefix(80))
                    return
                }
            }
        }
        let year = ["regex:((?:19|20)\\d{2})"]

        // Name: prefer the <h1> that matches og:title / <title> (many sites put the logo in an <h1>).
        let og = firstValue(css("meta[property=\"og:title\"]", attr: "content"), in: doc) ?? firstValue(css("title"), in: doc) ?? ""
        var names: [Extractor] = []
        for h in (try? html.select("h1")) ?? [] {
            let t = ((try? h.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if t.count >= 2, og.localizedCaseInsensitiveContains(t) {
                names.append(Extractor(kind: .css, path: SelectorGenerator.selector(for: h), fingerprint: ElementFingerprint(h)))
                break
            }
        }
        names += [css("meta[property=\"og:title\"]", attr: "content"), css("h1"), css("title")]
        tryRule("name", names, required: true)
        guard rules.contains(where: { $0.name == "name" }) else { return [] }

        tryRule("poster", [
            css("meta[property=\"og:image\"]", attr: "content", filters: ["absurl"]),
            css("[class*=poster] img, [class*=cover] img", attr: "abs:src"),
            css("[itemprop=image]", attr: "abs:src")
        ])
        tryRule("description", [
            css("meta[property=\"og:description\"]", attr: "content"),
            css("meta[name=\"description\"]", attr: "content"),
            css("[itemprop=description]"),
            css("[class*=desc], [class*=plot], [class*=synopsis], [class*=summary], [class*=story]")
        ])
        tryRule("releaseInfo", [
            css("[itemprop=datePublished]", filters: year),
            css("[class*=year]", filters: year),
            css("a[href*=\"/year/\"], a[href*=\"release-year\"]", filters: year)
        ])
        tryRule("genres", [
            css("a[href*=\"genre\"]"), css("[class*=genre] a"), css("a[rel=\"tag\"]"), css("[class*=categor] a")
        ], join: ",")

        guard rules.count >= 2 else { return [] }
        let present = rules.map(\.name)
        let s = 0.3 + min(Double(rules.count), 5) / 5 * 0.5 + (present.contains("description") ? 0.1 : 0) + (present.contains("poster") ? 0.1 : 0)
        return [ExtractionSuggestion(
            title: "Details — headings & meta tags",
            detail: present.joined(separator: ", ") + (sample["name"].map { "\ne.g. \($0)" } ?? ""),
            items: nil, values: rules, score: min(1, s), sample: [sample])]
    }

    // MARK: HTML · streams

    private static func htmlStreams(doc: ResponseDoc, html: HTMLDoc) -> [ExtractionSuggestion] {
        let specs: [(sel: String, attr: String)] = [
            ("iframe[src]", "abs:src"), ("iframe[data-src]", "abs:data-src"),
            ("video source[src]", "abs:src"), ("video[src]", "abs:src"),
            ("a[href*=\".m3u8\"]", "abs:href"), ("a[href*=\".mp4\"]", "abs:href"),
            ("[data-embed]", "data-embed"), ("[data-url]", "data-url"), ("[data-link]", "data-link"),
            ("[data-video]", "data-video"), ("[data-src]:not(img):not(iframe)", "abs:data-src")
        ]
        var out: [ExtractionSuggestion] = []
        for spec in specs {
            guard let els = try? html.select(spec.sel), let first = els.first else { continue }
            var hasText = false
            for el in els where !(((try? el.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)).isEmpty {
                hasText = true
                break
            }
            var fields = [ValueRule(name: "url", from: Extractor(kind: .css, path: "&", attr: spec.attr), required: true)]
            if hasText { fields.append(ValueRule(name: "title", from: Extractor(kind: .css, path: "&"))) }
            let rule = ItemsRule(list: Extractor(kind: .css, path: spec.sel, fingerprint: ElementFingerprint(first)),
                                 fields: fields, unique: "url")
            guard let result = try? Extraction.items(rule, response: doc), !result.items.isEmpty else { continue }

            let hints = ["embed", "player", "stream", "m3u8", "mp4", "vid", "play"]
            let hinted = result.items.filter { item in
                let u = (item["url"] ?? "").lowercased()
                return hints.contains { u.contains($0) }
            }.count
            var s = 0.45 + min(Double(result.items.count), 4) / 4 * 0.2 + (hasText ? 0.05 : 0)
            if Double(hinted) >= Double(result.items.count) * 0.5 { s += 0.2 }

            var warnings = result.warnings
            if result.items.contains(where: { !($0["url"] ?? "").hasPrefix("http") }) {
                warnings.append("Some URLs are not absolute (data attributes may hold ids or encoded values).")
            }
            out.append(ExtractionSuggestion(
                title: "Stream links — \(spec.sel)",
                detail: detail(items: result.items, fields: fields),
                items: rule, score: min(1, s), sample: Array(result.items.prefix(3)), warnings: warnings))
        }
        // Media URLs sitting in scripts / JSON inside the page.
        if SmartScan.regexStreams(body: doc.text) != nil {
            let rule = ItemsRule(list: Extractor(kind: .regex, path: SmartScan.mediaRegex),
                                 fields: [ValueRule(name: "url", from: Extractor(kind: .json, path: "$",
                                                                                 filters: ["replace:\\/=>/", "replace:\\u0026=>&"]),
                                                    required: true)],
                                 unique: "url")
            if let result = try? Extraction.items(rule, response: doc), !result.items.isEmpty {
                out.append(ExtractionSuggestion(
                    title: "Stream links — media URLs in the page source",
                    detail: detail(items: result.items, fields: rule.fields),
                    items: rule, score: min(1, 0.6 + min(Double(result.items.count), 4) / 4 * 0.2),
                    sample: Array(result.items.prefix(3)), warnings: result.warnings))
            }
        }
        return out
    }

    // MARK: HTML · helper values

    private static func htmlHelper(doc: ResponseDoc, html: HTMLDoc) -> [ExtractionSuggestion] {
        var rules: [ValueRule] = []
        var sample: [String: String] = [:]
        var used = Set<String>()

        func add(_ rawName: String, _ extractor: Extractor) {
            var name = sanitize(rawName)
            var n = 2
            let base = name
            while !used.insert(name).inserted { name = "\(base)\(n)"; n += 1 }
            let rule = ValueRule(name: name, from: extractor)
            if let v = try? Extraction.value(of: rule, in: .response(doc)), !v.isEmpty {
                rules.append(rule)
                sample[name] = String(v.prefix(40))
            }
        }
        for input in ((try? html.select("input[type=hidden][name]")) ?? []).prefix(8) {
            let name = (try? input.attr("name")) ?? ""
            guard !name.isEmpty, !name.contains("\""), !(((try? input.attr("value")) ?? "").isEmpty) else { continue }
            add(name, Extractor(kind: .css, path: "input[name=\"\(name)\"]", attr: "value"))
        }
        for sel in ["meta[name=\"csrf-token\"]", "meta[name=\"_token\"]"] {
            add("csrf", Extractor(kind: .css, path: sel, attr: "content"))
        }
        guard !rules.isEmpty else { return [] }
        return [ExtractionSuggestion(
            title: "Hidden form fields / CSRF tokens",
            detail: rules.map(\.name).joined(separator: ", ") + "\nLater steps can use them as {{<stepID>.<name>}}",
            items: nil, values: rules, score: min(1, 0.5 + 0.1 * Double(rules.count)), sample: [sample])]
    }

    // MARK: - JSON embedded in <script>

    private static func scriptSuggestions(role: StepRole, doc: ResponseDoc, html: HTMLDoc) -> [ExtractionSuggestion] {
        guard let scripts = try? html.select("script") else { return [] }
        var out: [ExtractionSuggestion] = []
        var analyzed = 0
        for script in scripts {
            guard analyzed < 6 else { break }
            let type = ((try? script.attr("type")) ?? "").lowercased()
            let id = script.id()
            var text = HTMLReader.scriptText(script)
            if text.isEmpty { text = (try? script.html()) ?? "" }
            guard text.count > 120, text.count < 3_000_000 else { continue }

            var scope = "script"
            var pattern: String?
            var parsedRoot: Any?
            if type.contains("json") || id == "__NEXT_DATA__" {
                scope = id.isEmpty ? "script[type=\"\(type)\"]" : "script#\(id)"
                parsedRoot = JSONParse.parse(text)
            } else if let found = assignment(in: text) {
                pattern = found.pattern
                parsedRoot = found.root
            }
            guard let root = parsedRoot, root is [String: Any] || root is [Any] else { continue }
            analyzed += 1

            let label = id.isEmpty ? (type.isEmpty ? "script" : "script[\(type)]") : "script#\(id)"
            out += jsonSuggestions(role: role, root: root, kind: .scriptJSON, scope: scope, pattern: pattern,
                                   doc: doc, origin: "In \(label) · ")
        }
        return out
    }

    /// `window.__STATE__ = {...};` → (regex whose group 1 isolates the JSON, parsed JSON).
    private static func assignment(in text: String) -> (pattern: String, root: Any)? {
        guard let re = try? NSRegularExpression(pattern: "([A-Za-z_$][\\w$.]*)\\s*=\\s*(?=[\\{\\[])") else { return nil }
        let ns = text as NSString
        let window = NSRange(location: 0, length: min(ns.length, 400))
        guard let m = re.firstMatch(in: text, range: window) else { return nil }
        let name = ns.substring(with: m.range(at: 1))
        let pattern = NSRegularExpression.escapedPattern(for: name) + "\\s*=\\s*([\\{\\[].*[\\}\\]])\\s*;?"
        guard let json = try? Rx.matches(pattern, in: text, group: 1, options: [.dotMatchesLineSeparators]).first,
              let root = JSONParse.parse(json), root is [String: Any] || root is [Any] else { return nil }
        return (pattern, root)
    }

    // MARK: - Shared helpers

    private static func satisfies(_ role: StepRole, _ names: [String]) -> Bool {
        func has(_ n: String) -> Bool { names.contains(n) }
        switch role {
        case .search, .catalog: return has("name") && (has("id") || has("url"))
        case .meta:             return has("episode") || has("season") || has("url")
        case .streams:          return has("url")
        case .helper:           return false
        }
    }

    private static func uniqueKey(_ fields: [ValueRule]) -> String? {
        if fields.contains(where: { $0.name == "id" }) { return "id" }
        if fields.contains(where: { $0.name == "url" }) { return "url" }
        return nil
    }

    private static func listNoun(_ role: StepRole) -> String {
        switch role {
        case .search, .catalog: return "Results list"
        case .meta:             return "Episodes list"
        case .streams:          return "Stream list"
        case .helper:           return "List"
        }
    }

    private static func detail(items: [[String: String]], fields: [ValueRule]) -> String {
        let first = items.first
        let label = String((first?["name"] ?? first?["title"] ?? first?["url"] ?? first?["id"] ?? "").prefix(48))
        var s = "\(items.count) items · " + fields.map(\.name).joined(separator: ", ")
        if !label.isEmpty { s += "\ne.g. \(label)" }
        return s
    }

    /// 0…1 from what the real engine extracted: enough items, fields filled in, values distinct.
    private static func score(items: [[String: String]], rule: ItemsRule, role: StepRole, bonus: Double) -> Double {
        let n = Double(max(items.count, 1))
        let target: Double = role == .streams ? 3 : (role == .meta ? 6 : 20)
        let countScore = min(n, target) / target * 0.3

        let names = rule.fields.map(\.name)
        var coverage = 0.0
        if !names.isEmpty {
            let sum = names.reduce(0.0) { acc, f in acc + Double(items.filter { $0[f] != nil }.count) / n }
            coverage = sum / Double(names.count)
        }
        let breadth = min(Double(names.count), 4) / 4 * 0.25

        var distinct = 1.0
        if let key = ["id", "url", "name", "title"].first(where: { names.contains($0) }) {
            distinct = Double(Set(items.compactMap { $0[key] }).count) / n
        }
        return max(0, min(1, countScore + coverage * 0.3 + breadth + distinct * 0.15 + bonus))
    }

    private static func looksLikeImage(_ s: String) -> Bool {
        let path = s.lowercased().split(separator: "?").first.map(String.init) ?? ""
        return [".jpg", ".jpeg", ".png", ".webp", ".gif", ".avif"].contains { path.hasSuffix($0) }
    }

    private static func looksLikeMedia(_ s: String) -> Bool {
        let l = s.lowercased()
        return [".m3u8", ".mp4", ".mpd", ".mkv"].contains { l.contains($0) }
    }

    private static func looksLikeEpisode(_ s: String) -> Bool {
        let pattern = "(episode|\\bep[ _-]?\\d|season|\\bs\\d+e\\d+|حلقة|الحلقة|موسم|bölüm|sezon|capitulo|épisode)"
        return s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func sanitize(_ s: String) -> String {
        let cleaned = s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "_" }
        let name = String(String.UnicodeScalarView(cleaned))
        return name.isEmpty ? "value" : name
    }
}

// MARK: - Model integration (variables · chain · apply · auto-fill)

@MainActor
extension RecipeEditorModel {

    // MARK: Advice

    func extractionSuggestions(for stepID: String) async -> [ExtractionSuggestion] {
        guard let me = step(stepID), let src = await pickerSource(for: stepID) else { return [] }
        let role = me.role, body = src.body, rendered = src.rendered, url = src.url
        return await Task.detached(priority: .userInitiated) {
            ExtractionSuggester.suggest(role: role, body: body, rendered: rendered, url: url)
        }.value
    }

    func advice(for stepID: String) async -> StepAdvice {
        var advice = StepAdvice()
        advice.extraction = await extractionSuggestions(for: stepID)
        advice.variables = variableCandidates(for: stepID)
        advice.chain = await chainHints(for: stepID)
        return advice
    }

    // MARK: Apply

    /// Replaces the step's list (with its fields) and/or sets its values.
    func apply(_ suggestion: ExtractionSuggestion, to stepID: String) {
        if let items = suggestion.items {
            clearItems(step: stepID)
            setItemsList(step: stepID, list: items.list, unique: items.unique)
            for field in items.fields { setItemField(step: stepID, rule: field) }
        }
        for value in suggestion.values { setValue(step: stepID, rule: value) }
    }

    /// Everything the helper is confident about, for every step. Returns how many things it applied.
    @discardableResult
    func autoFill() async -> Int {
        var applied = 0
        let ids = recipe.steps.map(\.id)

        // Pass 1: variables + extraction rules (steps that have none yet).
        for id in ids {
            guard let s = step(id) else { continue }
            let vars = variableCandidates(for: id)
            if !vars.isEmpty { applyVariables(step: id, chosen: vars); applied += vars.count }
            if (s.values ?? []).isEmpty, s.items == nil {
                let found = await extractionSuggestions(for: id).filter { $0.confidence != .low }
                if s.role == .meta {
                    // A meta page needs BOTH its details (name, poster…) and its episode list. Applying only the
                    // top suggestion left meta without a `name`, so the addon always answered with a fallback.
                    let picks = [found.first { $0.items != nil },
                                 found.first { $0.items == nil && !$0.values.isEmpty }].compactMap { $0 }
                    for pick in picks { apply(pick, to: id); applied += 1 }
                } else if let best = found.first {
                    apply(best, to: id)
                    applied += 1
                }
            }
        }
        // Pass 2: chaining needs every step's rules to exist first.
        for id in ids {
            for hint in await chainHints(for: id) {
                hint.apply(self)
                applied += 1
            }
        }
        return applied
    }

    // MARK: Variables

    func variableCandidates(for stepID: String) -> [VariableCandidate] {
        guard let me = step(stepID) else { return [] }
        var existing = Set<String>()
        for text in requestTexts(me.request) { existing.formUnion(Template.variables(in: text)) }

        var found: [VariableCandidate] = []

        // Two recordings of the same request: what differs is a variable.
        if let draft, let mine = exchanges[stepID] {
            for pair in VariableDetector.comparablePairs(in: draft)
            where pair.0.exchange.id == mine.id || pair.1.exchange.id == mine.id {
                let other = pair.0.exchange.id == mine.id ? pair.1.exchange : pair.0.exchange
                found = VariableDetector.detect(mine, other)   // mine first, so the sample matches the recorded request
                break
            }
        }
        // One recording: well-known query parameters (q, s, page, skip …).
        if found.isEmpty, let comps = URLComponents(string: me.request.url) {
            for item in comps.queryItems ?? [] {
                guard let value = item.value, !value.isEmpty, !value.contains("{{") else { continue }
                let name = VariableDetector.suggestName(.query(item.name), a: value, b: value, previousSegment: nil)
                guard ["query", "page", "skip"].contains(name) else { continue }
                found.append(VariableCandidate(location: .query(item.name), name: name, sampleA: value, sampleB: value))
            }
        }
        return found.filter { !existing.contains($0.name) }
    }

    // MARK: Chain

    /// "This request contains a value another step extracts" → make it a `{{variable}}` / `for each` / `depends on`.
    func chainHints(for stepID: String) async -> [ChainHint] {
        guard let me = step(stepID), let myIndex = recipe.steps.firstIndex(where: { $0.id == stepID }) else { return [] }
        let texts = requestTexts(me.request)
        var hints: [ChainHint] = []

        for (srcIndex, src) in recipe.steps.enumerated() where src.id != stepID {
            guard src.items != nil || !(src.values ?? []).isEmpty,
                  let source = await pickerSource(for: src.id) else { continue }
            let sdoc = ResponseDoc(ResolvedResponse(status: 200, url: source.url, headers: [:], body: Data(source.body.utf8)))

            // — items → {{id}} (catalog/search) or for-each (anything else)
            if let rule = src.items, let parsed = try? Extraction.items(rule, response: sdoc) {
                let names = rule.fields.map(\.name)
                let viaInput = src.role == .search || src.role == .catalog
                let field: String? = viaInput
                    ? (names.contains("id") ? "id" : (names.contains("url") ? "url" : nil))
                    : (names.contains("url") ? "url" : (names.contains("id") ? "id" : nil))
                let allowed = viaInput ? (me.role == .meta || me.role == .streams || me.role == .helper)
                                       : (srcIndex < myIndex && me.foreach == nil)

                if let field, allowed {
                    for item in parsed.items.prefix(40) {
                        guard let value = item[field], value.count >= 4,
                              parsed.items.filter({ $0[field] == value }).count == 1,
                              let needle = findNeedle(value, in: texts) else { continue }

                        if viaInput {
                            if texts.contains(where: { $0.contains("{{ id") || $0.contains("{{id") }) { break }
                            let token = me.request.url == needle ? "{{id}}" : "{{ id | urlencode }}"
                            hints.append(ChainHint(
                                title: "Use {{id}} instead of “\(value.prefix(28))”",
                                detail: "This request contains the \(field) of an item from “\(src.id)”. As a variable, the addon fills in whatever item it is asked for.",
                                apply: { model in
                                    model.setRequest(step: stepID) { spec in RecipeEditorModel.replace(needle, with: token, in: &spec) }
                                    if model.samples["id"] == nil { model.samples["id"] = value }
                                }))
                        } else {
                            let token = me.request.url == needle ? "{{item.\(field)}}" : "{{ item.\(field) | urlencode }}"
                            var match: [String: String]?
                            if names.contains("season"), names.contains("episode") {
                                match = ["season": "{{season?}}", "episode": "{{episode?}}"]
                            }
                            let fan = ForEachRule(source: "\(src.id).items", alias: nil, limit: nil, match: match)
                            hints.append(ChainHint(
                                title: "For each item of “\(src.id)”",
                                detail: "This request contains the \(field) of one of its items (“\(value.prefix(28))”). Run it once per item" + (match == nil ? "." : ", filtered to the requested season/episode."),
                                apply: { model in
                                    model.setRequest(step: stepID) { spec in RecipeEditorModel.replace(needle, with: token, in: &spec) }
                                    model.setForEach(step: stepID, fan)
                                }))
                        }
                        break
                    }
                }
            }

            // — values → {{step.name}} + depends on
            guard srcIndex < myIndex else { continue }
            for rule in src.values ?? [] {
                guard let value = try? Extraction.value(of: rule, in: .response(sdoc)), value.count >= 6,
                      let needle = findNeedle(value, in: texts) else { continue }
                let token = "{{\(src.id).\(rule.name)}}"
                hints.append(ChainHint(
                    title: "Use \(token) from “\(src.id)”",
                    detail: "This request contains a value that “\(src.id)” extracts (\(rule.name) = \(value.prefix(24))…). Chain them so it stays fresh.",
                    apply: { model in
                        model.setRequest(step: stepID) { spec in RecipeEditorModel.replace(needle, with: token, in: &spec) }
                        var deps = model.step(stepID)?.dependsOn ?? []
                        if !deps.contains(src.id) { deps.append(src.id) }
                        model.setDependsOn(step: stepID, deps)
                    }))
            }
        }
        return hints
    }

    // MARK: Helpers

    fileprivate func requestTexts(_ spec: RequestSpec) -> [String] {
        [spec.url, spec.body ?? ""] + Array((spec.headers ?? [:]).values) + Array((spec.query ?? [:]).values)
    }

    /// The form of `value` (raw or percent-encoded) that appears in the request, if any.
    fileprivate func findNeedle(_ value: String, in texts: [String]) -> String? {
        let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
        for candidate in [value, encoded] where texts.contains(where: { $0.contains(candidate) }) { return candidate }
        return nil
    }

    fileprivate static func replace(_ old: String, with new: String, in spec: inout RequestSpec) {
        spec.url = spec.url.replacingOccurrences(of: old, with: new)
        spec.body = spec.body?.replacingOccurrences(of: old, with: new)
        spec.headers = spec.headers?.mapValues { $0.replacingOccurrences(of: old, with: new) }
        spec.query = spec.query?.mapValues { $0.replacingOccurrences(of: old, with: new) }
    }
}
