//
//  SelectorGenerator.swift
//  Addon Playground — Stage 3 (task 3.3, logic)
//
//  Tap an element in the DOM of a stored response → a stable CSS selector, a list
//  selector that covers all repeating siblings, and a selector RELATIVE to a list item.
//  Operates on SwiftSoup `Element`s of the HTML a scraper will actually receive.
//

import Foundation
import SwiftSoup

enum SelectorGenerator {

    struct ListSelection: Hashable {
        var selector: String
        var matchCount: Int
        /// The selector matches every element the user tapped.
        var coversAll: Bool
    }

    // MARK: Stability heuristics

    private static let stateClasses: Set<String> = [
        "active", "selected", "current", "open", "show", "hover", "focus", "first", "last",
        "odd", "even", "hidden", "visible", "loading", "loaded", "disabled", "checked", "slick-slide",
        "swiper-slide-active"
    ]

    /// Classes worth anchoring a selector on (not state flags, not generated hashes).
    static func stableClasses(_ el: Element) -> [String] {
        let raw = (try? el.className()) ?? ""
        return raw.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter(isStableClass)
    }

    static func isStableClass(_ c: String) -> Bool {
        if stateClasses.contains(c.lowercased()) { return false }
        if c.count > 28 || c.isEmpty { return false }
        let digits = c.filter(\.isNumber).count
        if digits >= 4 { return false }
        if c.count >= 8, digits >= 2, c.contains(where: \.isUppercase), c.contains(where: \.isLowercase) { return false }
        if c.hasPrefix("css-") || c.hasPrefix("sc-") || c.hasPrefix("jsx-") { return false }
        return c.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    static func isStableID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 30 && id.filter(\.isNumber).count < 4
            && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    // MARK: Single element

    /// The shortest selector that matches exactly `element` in its document.
    static func selector(for element: Element) -> String {
        guard let doc = element.ownerDocument() else { return (try? element.cssSelector()) ?? element.tagName() }

        let id = element.id()
        if isStableID(id), matchesOnly("#\(id)", element, in: doc) { return "#\(id)" }

        for candidate in selfCandidates(element) where matchesOnly(candidate, element, in: doc) { return candidate }

        // Climb until the chain is unique.
        var parts: [String] = [part(for: element)]
        var current = element
        while let parent = current.parent(), !(parent is Document) {
            if isStableID(parent.id()) {
                let anchored = "#\(parent.id()) " + parts.joined(separator: " > ")
                if matchesOnly(anchored, element, in: doc) { return anchored }
            }
            parts.insert(part(for: parent), at: 0)
            let chain = parts.joined(separator: " > ")
            if matchesOnly(chain, element, in: doc) { return chain }
            current = parent
        }
        return (try? element.cssSelector()) ?? parts.joined(separator: " > ")
    }

    // MARK: Lists

    /// A selector for the repeating element the user tapped (one or several instances).
    /// Prefers the narrowest selector that still covers every tapped element.
    static func listSelector(for elements: [Element]) -> ListSelection? {
        guard let first = elements.first, let doc = first.ownerDocument() else { return nil }
        let tag = first.tagName()
        guard elements.allSatisfy({ $0.tagName() == tag }) else { return nil }

        var common = Set(stableClasses(first))
        for e in elements.dropFirst() { common.formIntersection(stableClasses(e)) }
        let classPart = stableClasses(first).filter { common.contains($0) }.prefix(2).map { "." + $0 }.joined()
        let base = tag + classPart

        var candidates: [String] = []
        if let parent = first.parent(), !(parent is Document), elements.allSatisfy({ $0.parent() === parent }) {
            candidates.append(selector(for: parent) + " > " + base)
        }
        candidates.append(base)

        var best: ListSelection?
        for c in candidates {
            guard let found = try? doc.select(c).array() else { continue }
            guard elements.allSatisfy({ e in found.contains { $0 === e } }) else { continue }
            let sel = ListSelection(selector: c, matchCount: found.count, coversAll: true)
            if best == nil || sel.matchCount < best!.matchCount { best = sel }
        }
        if let best { return best }
        let count = (try? doc.select(base).array().count) ?? 0
        return ListSelection(selector: base, matchCount: count, coversAll: false)
    }

    // MARK: Lists inside one block (never gives up)

    struct ScopedSelection {
        var selection: ListSelection
        /// nil = a readable selector worked. Otherwise one line saying which fallback was used.
        var note: String?
    }

    /// A selector for `elements` (siblings under `parent`) that is valid and matches every one of them.
    /// Order: the normal builder → selectors anchored on the parent (readable, DOM path, structural path)
    /// → child positions. Every candidate is run on the real DOM before it is returned, so what comes back
    /// is proven. Only nil when the elements don't share one parent.
    static func scopedListSelector(for elements: [Element], parent: Element? = nil) -> ScopedSelection? {
        guard let first = elements.first, let doc = first.ownerDocument() else { return nil }

        if let sel = listSelector(for: elements), sel.coversAll { return ScopedSelection(selection: sel, note: nil) }

        guard let holder = parent ?? first.parent(), !(holder is Document),
              elements.allSatisfy({ $0.parent() === holder }) else { return nil }

        var anchors: [(css: String, label: String)] = []
        func addAnchor(_ css: String?, _ label: String) {
            guard let css, !css.isEmpty, !anchors.contains(where: { $0.css == css }) else { return }
            anchors.append((css, label))
        }
        addAnchor(selector(for: holder), "readable")
        addAnchor(try? holder.cssSelector(), "DOM path")
        addAnchor(structuralPath(holder), "structural path")

        // What the items look like under the anchor: tag + shared classes, then tag, then anything.
        var shapes: [String] = []
        let tags = Set(elements.map { $0.tagName() })
        if tags.count == 1, let tag = tags.first {
            var common = Set(stableClasses(first))
            for e in elements.dropFirst() { common.formIntersection(stableClasses(e)) }
            let classes = stableClasses(first).filter { common.contains($0) }
            if !classes.isEmpty {
                for k in stride(from: min(2, classes.count), through: 1, by: -1) {
                    shapes.append(tag + classes.prefix(k).map { "." + $0 }.joined())
                }
            }
            shapes.append(tag)
        }
        shapes.append("*")

        var best: ScopedSelection?
        for anchor in anchors {
            for shape in shapes {
                guard let sel = verified(anchor.css + " > " + shape, covering: elements, in: doc) else { continue }
                var note = anchor.label == "readable" ? nil : "The usual selector builder couldn't pin this block; used its \(anchor.label) instead."
                if sel.matchCount > elements.count {
                    note = (note.map { $0 + " " } ?? "") + "It also matches \(sel.matchCount - elements.count) other element(s) in the same block."
                }
                if sel.matchCount == elements.count { return ScopedSelection(selection: sel, note: note) }
                if best == nil || sel.matchCount < best!.selection.matchCount {
                    best = ScopedSelection(selection: sel, note: note)
                }
            }
        }
        if let best { return best }

        // Last resort: pin the items by position. Always valid; it just won't grow if the site adds items.
        guard elements.count <= 80 else { return nil }
        let kids = holder.children().array()
        for anchor in anchors {
            var parts: [String] = []
            for e in elements {
                guard let i = kids.firstIndex(where: { $0 === e }) else { break }
                parts.append("\(anchor.css) > \(e.tagName()):nth-child(\(i + 1))")
            }
            guard parts.count == elements.count,
                  let sel = verified(parts.joined(separator: ", "), covering: elements, in: doc) else { continue }
            return ScopedSelection(selection: sel,
                                   note: "Pinned by position (\(elements.count) items): it won't pick up items the site adds later.")
        }
        return nil
    }

    private static func verified(_ css: String, covering elements: [Element], in doc: Element) -> ListSelection? {
        guard let found = try? doc.select(css).array(), !found.isEmpty,
              elements.allSatisfy({ e in found.contains { $0 === e } }) else { return nil }
        return ListSelection(selector: css, matchCount: found.count, coversAll: true)
    }

    /// `html > body > div:nth-child(2) > div:nth-child(1)`: unique and valid by construction.
    private static func structuralPath(_ el: Element) -> String? {
        var parts: [String] = []
        var current: Element? = el
        while let c = current, !(c is Document) {
            let tag = c.tagName()
            guard !tag.isEmpty, tag.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
            if let p = c.parent(), !(p is Document) {
                let index = p.children().array().firstIndex(where: { $0 === c }) ?? 0
                parts.insert("\(tag):nth-child(\(index + 1))", at: 0)
            } else {
                parts.insert(tag, at: 0)
            }
            current = c.parent()
        }
        return parts.isEmpty ? nil : parts.joined(separator: " > ")
    }

    // MARK: Inside a list item

    /// Selector of `field` relative to `item` (`&` when they are the same element).
    static func relativeSelector(for field: Element, within item: Element) -> String {
        if field === item { return "&" }

        for candidate in selfCandidates(field) where matchesOnly(candidate, field, in: item) { return candidate }

        var parts: [String] = [part(for: field)]
        var current = field
        while let parent = current.parent(), parent !== item, !(parent is Document) {
            parts.insert(part(for: parent), at: 0)
            let chain = parts.joined(separator: " > ")
            if matchesOnly(chain, field, in: item) { return chain }
            current = parent
        }
        return parts.joined(separator: " > ")
    }

    // MARK: What to read from an element

    /// `abs:href` for links, `abs:src`/`abs:data-src` for images, `content` for <meta>, nil = text.
    static func suggestedAttr(for el: Element) -> String? {
        switch el.tagName() {
        case "a":
            return "abs:href"
        case "img":
            for lazy in ["data-src", "data-lazy-src", "data-original", "data-lazy", "data-img", "data-image", "data-echo", "data-thumb"] {
                if let v = try? el.attr(lazy), !v.isEmpty { return "abs:\(lazy)" }
            }
            return "abs:src"
        case "source", "iframe", "video", "audio", "embed":
            return "abs:src"
        case "meta":
            return "content"
        default:
            return nil
        }
    }

    // MARK: Internals

    private static func selfCandidates(_ el: Element) -> [String] {
        let tag = el.tagName()
        var out: [String] = []

        for attr in ["itemprop", "property", "name", "rel", "type", "role", "data-testid"] {
            if let v = try? el.attr(attr), !v.isEmpty, v.count <= 30, !v.contains("\"") {
                out.append("\(tag)[\(attr)=\"\(v)\"]")
            }
        }
        let classes = stableClasses(el)
        if !classes.isEmpty {
            for k in 1...min(3, classes.count) { out.append(tag + classes.prefix(k).map { "." + $0 }.joined()) }
        }
        out.append(tag)
        return out
    }

    /// One link of a selector chain: tag + up to two stable classes, plus :nth-of-type when its
    /// siblings look the same.
    private static func part(for el: Element) -> String {
        let tag = el.tagName()
        let classes = Array(stableClasses(el).prefix(2))
        let base = tag + classes.map { "." + $0 }.joined()
        guard let parent = el.parent() else { return base }

        let sameTag = parent.children().array().filter { $0.tagName() == tag }
        let lookAlike = sameTag.filter { sib in
            let sc = Set(stableClasses(sib))
            return classes.allSatisfy { sc.contains($0) }
        }
        guard lookAlike.count > 1, let index = sameTag.firstIndex(where: { $0 === el }) else { return base }
        return base + ":nth-of-type(\(index + 1))"
    }

    private static func matchesOnly(_ selector: String, _ element: Element, in scope: Element) -> Bool {
        guard let found = try? scope.select(selector).array(), found.count == 1 else { return false }
        return found[0] === element
    }
}

// MARK: - Which block belongs to THIS title?

/// An episode page repeats the same cards in several blocks: this title's episodes, "latest episodes",
/// "related series"… Only the right block mentions the page's own title, so score each block by how many of
/// the title's distinctive words its items contain.
enum BlockPicker {

    private static let stop: Set<String> = [
        "مسلسل", "الحلقة", "حلقة", "الحلقه", "مترجمة", "مترجم", "مدبلجة", "مدبلج", "كامل", "كاملة", "اون", "لاين",
        "الاخيرة", "الأخيرة", "والاخيرة", "والأخيرة", "جودة", "عالية", "مشاهدة", "تحميل", "فيلم", "برنامج",
        "episode", "episodes", "season", "watch", "online", "full", "series", "movie", "free", "subtitled", "dubbed",
        "bölüm", "sezon", "izle", "dizi"
    ]

    /// Distinctive words of a page title: "مسلسل ورود وذنوب الحلقة 113 مدبلجة - Site" → ["ورود", "وذنوب"].
    static func tokens(fromTitle title: String) -> [String] {
        var head = title
        for sep in [" - ", " | ", " – ", " — ", " :: ", " » "] {
            if let r = head.range(of: sep) { head = String(head[..<r.lowerBound]) }
        }
        var seen = Set<String>()
        return head.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isCombiningMark) })
            .map(String.init)
            .filter { $0.count > 2 && !stop.contains($0) && seen.insert($0).inserted }
    }

    /// 0…1: the average share of `tokens` found in each text.
    static func relevance(_ texts: [String], tokens: [String]) -> Double {
        guard !tokens.isEmpty, !texts.isEmpty else { return 0 }
        let total = texts.reduce(0.0) { acc, text in
            let lower = text.lowercased()
            return acc + Double(tokens.filter { lower.contains($0) }.count) / Double(tokens.count)
        }
        return total / Double(texts.count)
    }

    /// Index of the block that most likely holds this title's own items (relevance first, then how episode-like
    /// the items are, then size). nil only for an empty list.
    static func best(_ blocks: [[Element]], pageTitle: String) -> Int? {
        guard !blocks.isEmpty else { return nil }
        let words = tokens(fromTitle: pageTitle)
        var bestIndex = 0
        var bestScore = -1.0
        for (i, block) in blocks.enumerated() {
            let sample = Array(block.prefix(40))
            let texts = sample.map { ((try? $0.text()) ?? "") }
            let hrefs = sample.map { el -> String in
                let link: Element? = el.tagName() == "a" ? el : (try? el.select("a[href]").array())?.first
                return link.flatMap { try? $0.attr("href") } ?? ""
            }
            let episodeLike = zip(texts, hrefs).filter { EpisodePatterns.looksLikeEpisode($0.0 + " " + $0.1) }.count
            let share = Double(episodeLike) / Double(max(1, sample.count))
            let score = relevance(texts, tokens: words) * 100 + share * 10 + min(Double(block.count), 60) * 0.05
            if score > bestScore { bestScore = score; bestIndex = i }
        }
        return bestIndex
    }
}

private extension Character {
    /// Diacritics (Arabic tashkeel, accents stored as separate scalars…). `Character` has no `isMark`.
    var isCombiningMark: Bool {
        unicodeScalars.contains {
            switch $0.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: return true
            default: return false
            }
        }
    }
}
