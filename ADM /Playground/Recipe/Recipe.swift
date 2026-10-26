//
//  Recipe.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  RecipeModel.swift
//  Addon Playground — Stage 2 (recipe schema)
//
//  RECONSTRUCTED from call sites (the original file was lost). Property names are the
//  ones the engine / editor use; decoding is lenient so older saved recipes still load.
//

import Foundation
import SwiftSoup

// MARK: - Recipe

struct Recipe: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    /// Stremio content type: "movie" · "series" …
    var contentType: String = "movie"
    var baseURL: String?
    var userAgent: String?
    var acceptLanguage: String?
    var variables: [String: String]?
    var allowedHosts: [String]?
    var seedCookies: [CookieSnapshot]?
    var healthSamples: [String: String]?
    /// Items one catalog page returns: Stremio's skip ÷ pageSize = {{page}}. nil = 20.
    var pageSize: Int?
    var steps: [RecipeStep] = []

    /// Alias used by the interpreter.
    var type: String { contentType }

    init(name: String) { self.name = name }

    private enum CodingKeys: String, CodingKey {
        case id, name, contentType, baseURL, userAgent, acceptLanguage
        case variables, allowedHosts, seedCookies, healthSamples, pageSize, steps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id             = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name           = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled"
        contentType    = try c.decodeIfPresent(String.self, forKey: .contentType) ?? "movie"
        baseURL        = try c.decodeIfPresent(String.self, forKey: .baseURL)
        userAgent      = try c.decodeIfPresent(String.self, forKey: .userAgent)
        acceptLanguage = try c.decodeIfPresent(String.self, forKey: .acceptLanguage)
        variables      = try c.decodeIfPresent([String: String].self, forKey: .variables)
        allowedHosts   = try c.decodeIfPresent([String].self, forKey: .allowedHosts)
        seedCookies    = try c.decodeIfPresent([CookieSnapshot].self, forKey: .seedCookies)
        healthSamples  = try c.decodeIfPresent([String: String].self, forKey: .healthSamples)
        pageSize       = try c.decodeIfPresent(Int.self, forKey: .pageSize)
        steps          = try c.decodeIfPresent([RecipeStep].self, forKey: .steps) ?? []
    }

    /// Host allow-list. No list → everything is allowed. The base URL's host is always allowed.
    func allows(_ url: URL) -> Bool {
        guard let hosts = allowedHosts, !hosts.isEmpty else { return true }
        guard let host = url.host?.lowercased() else { return false }
        if let base = baseURL.flatMap({ URL(string: $0)?.host?.lowercased() }), base == host { return true }
        return hosts.contains { h in
            let h = h.lowercased()
            return host == h || host.hasSuffix("." + h)
        }
    }
}

// MARK: - Step

struct RecipeStep: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var role: StepRole
    var title: String?
    var request: RequestSpec
    /// Single results (title, description, …) → `{{stepID.name}}` for later steps.
    var values: [ValueRule]?
    /// Repeating results (search hits, episodes, streams).
    var items: ItemsRule?
    var dependsOn: [String]?
    var foreach: ForEachRule?
    /// Accepted HTTP statuses (default 200..<400).
    var expectStatus: [Int]?

    init(id: String, role: StepRole, title: String? = nil, request: RequestSpec,
         values: [ValueRule]? = nil, items: ItemsRule? = nil, dependsOn: [String]? = nil,
         foreach: ForEachRule? = nil, expectStatus: [Int]? = nil) {
        self.id = id; self.role = role; self.title = title; self.request = request
        self.values = values; self.items = items; self.dependsOn = dependsOn
        self.foreach = foreach; self.expectStatus = expectStatus
    }
}

// MARK: - Request

enum BodyType: String, Codable, Hashable, Sendable { case json, form, raw }

struct RequestSpec: Codable, Hashable, Sendable {
    var url: String
    /// nil = GET.
    var method: String?
    var query: [String: String]?
    var headers: [String: String]?
    var body: String?
    var bodyType: BodyType?
    var timeout: TimeInterval?
    /// Load through the WebView (JS challenges / script-built tokens). GET only.
    var viaWebView: Bool?

    init(url: String) { self.url = url }

    var verb: String { (method ?? "GET").uppercased() }
}

// MARK: - Extraction rules

enum ExtractorKind: String, Codable, Hashable, Sendable {
    case json, scriptJSON, css, regex, header
    /// A constant built from the step's variables, e.g. `{{embed.url}}` (a Referer header for a stream).
    case template
}

struct Extractor: Codable, Hashable, Sendable {
    var kind: ExtractorKind
    /// JSONPath · CSS selector ("&" / empty = the item itself) · regex · header name · template (`{{…}}` text).
    var path: String
    /// css: `text` · `ownText` · `html` · `outerHtml` · attribute · `abs:<attr>`.
    var attr: String?
    /// regex capture group.
    var group: Int?
    /// Applied in order, e.g. `trim`, `absurl`, `regex:(\d+)`.
    var filters: [String]?
    /// scriptJSON: CSS selector of the <script> blocks (default `script`).
    var scope: String?
    /// scriptJSON: regex whose group 1 isolates the JSON inside the script.
    var pattern: String?
    /// css: what the picked element looked like (for self-healing).
    var fingerprint: ElementFingerprint?

    init(kind: ExtractorKind, path: String, attr: String? = nil, group: Int? = nil,
         filters: [String]? = nil, scope: String? = nil, pattern: String? = nil,
         fingerprint: ElementFingerprint? = nil) {
        self.kind = kind; self.path = path; self.attr = attr; self.group = group
        self.filters = filters; self.scope = scope; self.pattern = pattern
        self.fingerprint = fingerprint
    }
}

struct ValueRule: Codable, Hashable, Sendable {
    var name: String
    var from: Extractor
    /// Join all matches with this separator (nil = first match only).
    var join: String?
    var required: Bool?

    init(name: String, from: Extractor, join: String? = nil, required: Bool? = nil) {
        self.name = name; self.from = from; self.join = join; self.required = required
    }

    var isRequired: Bool { required ?? false }
}

struct ItemsRule: Codable, Hashable, Sendable {
    var list: Extractor
    var fields: [ValueRule]
    /// Drop later items whose value for this field repeats.
    var unique: String?
    var limit: Int?
    /// Keep-rules: item field → regex. An item is kept only when EVERY listed field matches (e.g. url ~ "/episode/").
    var only: [String: String]?
    /// Reverse the kept items (sites that list the newest episode first).
    var reverse: Bool?

    init(list: Extractor, fields: [ValueRule] = [], unique: String? = nil, limit: Int? = nil,
         only: [String: String]? = nil, reverse: Bool? = nil) {
        self.list = list; self.fields = fields; self.unique = unique; self.limit = limit
        self.only = only; self.reverse = reverse
    }

    private enum CodingKeys: String, CodingKey { case list, fields, unique, limit, only, reverse }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        list   = try c.decode(Extractor.self, forKey: .list)
        fields = try c.decodeIfPresent([ValueRule].self, forKey: .fields) ?? []
        unique = try c.decodeIfPresent(String.self, forKey: .unique)
        limit  = try c.decodeIfPresent(Int.self, forKey: .limit)
        only   = try c.decodeIfPresent([String: String].self, forKey: .only)
        reverse = try c.decodeIfPresent(Bool.self, forKey: .reverse)
    }
}

// MARK: - Fan-out

struct ForEachRule: Codable, Hashable, Sendable {
    /// "<stepID>.items"
    var source: String
    /// Items are exposed as `{{alias.field}}` (default `item`).
    var alias: String?
    var limit: Int?
    /// Only items whose field equals the rendered template run (empty rendering = no constraint).
    var match: [String: String]?

    init(source: String, alias: String? = nil, limit: Int? = nil, match: [String: String]? = nil) {
        self.source = source; self.alias = alias; self.limit = limit; self.match = match
    }

    var sourceStepID: String {
        if let r = source.range(of: ".items", options: .backwards), r.upperBound == source.endIndex {
            return String(source[..<r.lowerBound])
        }
        return source
    }

    var aliasName: String { alias ?? "item" }
}

// MARK: - Element fingerprint

struct ElementFingerprint: Codable, Hashable, Sendable {
    var tag: String
    var id: String?
    var classes: [String]
    var text: String?
    var parentTag: String?
    var parentClasses: [String]

    init(_ el: Element) {
        func classes(_ e: Element) -> [String] {
            ((try? e.attr("class")) ?? "").split(whereSeparator: { $0.isWhitespace }).map(String.init)
        }
        tag = el.tagName()
        let elementID = el.id()
        id = elementID.isEmpty ? nil : elementID
        self.classes = classes(el)
        let t = ((try? el.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        text = t.isEmpty ? nil : String(t.prefix(60))
        let parent = el.parent()
        parentTag = parent?.tagName()
        parentClasses = parent.map(classes) ?? []
    }
}
