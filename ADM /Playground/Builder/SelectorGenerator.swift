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
