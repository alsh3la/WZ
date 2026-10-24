//
//  RecipeHTML.swift
//  Addon Playground — Stage 2 (task 2.4)
//
//  The ONLY file that imports SwiftSoup, so Stage 4.3 can swap it for a native
//  bridge without touching the rest.
//
//  Add the package: https://github.com/scinfu/SwiftSoup  (Xcode ▸ Add Package Dependencies)
//

import Foundation
import SwiftSoup

final class HTMLDoc {
    private let document: Document

    init(html: String, baseURL: URL?) throws {
        document = try SwiftSoup.parse(html, baseURL?.absoluteString ?? "")
    }

    func select(_ css: String) throws -> [Element] {
        do { return try document.select(css).array() }
        catch { throw RecipeError.badSelector("\(css) — \(error)") }
    }
}

enum HTMLReader {

    static func select(_ css: String, in element: Element) throws -> [Element] {
        do { return try element.select(css).array() }
        catch { throw RecipeError.badSelector("\(css) — \(error)") }
    }

    /// `attr`: nil/`text` · `ownText` · `html` · `outerHtml` · attribute name · `abs:<attr>`.
    static func read(_ el: Element, attr: String?) throws -> String {
        guard let attr, !attr.isEmpty else { return try el.text() }
        switch attr {
        case "text":      return try el.text()
        case "ownText":   return el.ownText()
        case "html":      return try el.html()
        case "outerHtml": return try el.outerHtml()
        default:
            if attr.hasPrefix("abs:") { return try el.absUrl(String(attr.dropFirst(4))) }
            return try el.attr(attr)
        }
    }

    /// Raw contents of a <script> / <style> element.
    static func scriptText(_ el: Element) -> String {
        (try? el.data()) ?? ""
    }
}
