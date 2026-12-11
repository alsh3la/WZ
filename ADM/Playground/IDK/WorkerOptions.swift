//
//  WorkerOptions.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  WorkerGenerator.swift
//  Addon Playground — Generate JS (step 2)
//
//  Recipe  →  Cloudflare Worker (a Stremio addon that runs the recipe).
//
//      worker.js = preamble (this file) + WorkerRuntime.source (runtime.js, tested in Node)
//
//  The preamble defines the globals runtime.js expects:
//      cheerio  RECIPE  manifest  TYPE  BASE  UA  PFX  CATALOG_ID  PAGE_SIZE  CACHE_TTL  MAX_FANOUT
//
//  The text layout is mirrored 1:1 by the Node reference generator (gen.mjs) the runtime was tested with.
//  Never exported: seed cookies (use `wrangler secret put COOKIE`), health samples, element fingerprints.
//

import Foundation

// MARK: - Options / result

struct WorkerOptions {
    var version = "1.0.0"
    /// Items per catalog page (`skip` ÷ pageSize → `{{page}}`).
    var pageSize = 20
    /// Edge-cache TTL (seconds) for GET steps. 0 = off.
    var cacheTTL = 300
    /// Hard cap for any fan-out step.
    var maxFanOut = 30
    /// Manifest `logo` (default: the site's favicon).
    var logo: String?
    /// Manifest `description` (default: "<name> — from <site>").
    var description: String?
    var userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
}

struct WorkerBundle {
    var workerName: String
    var manifestID: String
    var idPrefix: String
    var workerJS: String
    var wranglerToml: String
    var packageJSON: String
    /// Things the Worker cannot do exactly like the app (WebView steps, cookies, …).
    var warnings: [String]

    /// Writes `<parent>/<workerName>/{worker.js, wrangler.toml, package.json}` and returns that folder.
    /// Deploy: `npm install && npx wrangler deploy`.
    @discardableResult
    func write(to parent: URL) throws -> URL {
        let dir = parent.appendingPathComponent(workerName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try workerJS.write(to: dir.appendingPathComponent("worker.js"), atomically: true, encoding: .utf8)
        try wranglerToml.write(to: dir.appendingPathComponent("wrangler.toml"), atomically: true, encoding: .utf8)
        try packageJSON.write(to: dir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        return dir
    }
}

// MARK: - Generator

enum WorkerGenerator {

    static func generate(_ recipe: Recipe, options: WorkerOptions = WorkerOptions()) throws -> WorkerBundle {
        let roles = Set(recipe.steps.map(\.role))
        let served: [StepRole] = [.search, .catalog, .meta, .streams].filter(roles.contains)
        guard !served.isEmpty else {
            throw RecipeError.unsupported("a Worker needs at least one search, catalog, meta or streams step")
        }

        // Fail here (unknown step ids in dependsOn / foreach) instead of at request time.
        let checker = RecipeInterpreter(recipe: recipe, transport: FixtureTransport(entries: []))
        for role in served { _ = try checker.plan(for: role) }

        let exported = stripped(recipe)
        let type = recipe.contentType.isEmpty ? "movie" : recipe.contentType
        let short = String(recipe.id.uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))
        var slug = asciiSlug(recipe.name)
        if slug.isEmpty { slug = "addon" }
        slug = String(slug.prefix(40))
        if slug.hasSuffix("-") { slug.removeLast() }

        let base = recipe.baseURL?.trimmingCharacters(in: .whitespaces).nonEmpty ?? inferredBase(recipe)

        // Manifest naming like a hand-written addon: com.stremio.<site>, "<site>_" ids, "<site>_<type>" catalog.
        let host = (URLComponents(string: base)?.host ?? "").lowercased()
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let label = asciiSlug(String(site.split(separator: ".").first ?? "")).replacingOccurrences(of: "-", with: "_")
        let named = !label.isEmpty
        let prefix = named ? "\(label)_" : "pg\(short)_"
        let catalogID = named ? "\(label)_\(type)" : "\(slug)-\(short)"
        let manifestID = named ? "com.stremio.\(site)" : "community.pg.\(slug).\(short)"
        let hasCatalog = roles.contains(.catalog), hasSearch = roles.contains(.search)

        var extra: [Manifest.Extra] = []
        if hasCatalog {
            extra.append(.init(name: "skip", isRequired: nil))
            if hasSearch { extra.append(.init(name: "search", isRequired: false)) }
        } else {
            extra.append(.init(name: "search", isRequired: true))   // search-only addon
        }
        var resources: [String] = []
        if hasCatalog || hasSearch { resources.append("catalog") }
        if roles.contains(.meta) { resources.append("meta") }
        if roles.contains(.streams) { resources.append("stream") }

        let manifest = Manifest(
            id: manifestID, version: options.version, name: recipe.name,
            description: options.description ?? (site.isEmpty ? "\(recipe.name) — generated by Addon Playground" : "\(recipe.name) — from \(site)"),
            logo: options.logo ?? (site.isEmpty ? nil : "https://a.favicon.im/\(site)"),
            resources: resources, types: [type],
            catalogs: [.init(type: type, id: catalogID, name: recipe.name, extra: extra,
                             extraSupported: extra.map(\.name), extraRequired: extra.filter { $0.isRequired == true }.map(\.name))],
            idPrefixes: [prefix])

        let comment = recipe.name.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        let recipeJS = try literal(exported)
        let manifestJS = try literal(manifest, pretty: true)
        let typeJS = try literal(type)
        let baseJS = try literal(base)
        let uaJS = try literal(options.userAgent)
        let prefixJS = try literal(prefix)
        let catalogJS = try literal(catalogID)

        var js = """
        // \(comment) — generated by Addon Playground. Do not edit: regenerate from the recipe.
        import * as cheerio from "cheerio";

        const RECIPE = \(recipeJS);
        const manifest = \(manifestJS);
        const TYPE = \(typeJS);
        const BASE = \(baseJS);
        const UA = \(uaJS);
        const PFX = \(prefixJS);
        const CATALOG_ID = \(catalogJS);
        const PAGE_SIZE = \(max(1, recipe.pageSize ?? options.pageSize));
        const CACHE_TTL = \(max(0, options.cacheTTL));
        const MAX_FANOUT = \(max(1, options.maxFanOut));

        """
        js += WorkerRuntime.source
        if !js.hasSuffix("\n") { js += "\n" }

        let workerName = "\(slug)-\(short)"
        return WorkerBundle(
            workerName: workerName, manifestID: manifest.id, idPrefix: prefix,
            workerJS: js,
            wranglerToml: wrangler(name: workerName),
            packageJSON: try packageJSON(name: workerName),
            warnings: warnings(for: recipe, base: base, hasCatalog: hasCatalog) + extractionWarnings(for: recipe, type: type))
    }

    // MARK: Pieces

    private struct Manifest: Encodable {
        struct Extra: Encodable { var name: String; var isRequired: Bool? }
        struct Catalog: Encodable {
            var type: String; var id: String; var name: String; var extra: [Extra]
            /// Older manifest dialect, read by some clients (Nuvio) instead of `extra`.
            var extraSupported: [String]; var extraRequired: [String]
        }
        struct Hints: Encodable { var configurable = false; var configurationRequired = false }

        var id: String
        var version: String
        var name: String
        var description: String
        var logo: String?
        var resources: [String]
        var types: [String]
        var catalogs: [Catalog]
        var idPrefixes: [String]
        var behaviorHints = Hints()
    }

    private struct PackageManifest: Encodable {
        var name: String
        var version = "1.0.0"
        var `private` = true
        var type = "module"
        var scripts = ["dev": "wrangler dev", "deploy": "wrangler deploy"]
        var dependencies = ["cheerio": "1.0.0"]
        var devDependencies = ["wrangler": "^4"]
    }

    private static func wrangler(name: String) -> String {
        """
        name = "\(name)"
        main = "worker.js"
        compatibility_date = "2025-01-01"
        compatibility_flags = ["nodejs_compat"]

        # Sites that need cookies: wrangler secret put COOKIE
        """ + "\n"
    }

    private static func packageJSON(name: String) throws -> String {
        try literal(PackageManifest(name: name), pretty: true) + "\n"
    }

    /// What the app does that a Worker cannot.
    private static func warnings(for recipe: Recipe, base: String, hasCatalog: Bool) -> [String] {
        var out: [String] = []
        for s in recipe.steps where s.request.viaWebView == true {
            out.append("Step “\(s.id)” loads through the WebView; the Worker fetches it directly, so JS challenges / script-built tokens will fail.")
        }
        if let cookies = recipe.seedCookies, !cookies.isEmpty {
            out.append("Cookies are not exported. If the site needs them: wrangler secret put COOKIE")
        }
        let secretSteps = recipe.steps.filter { s in
            (s.request.headers ?? [:]).keys.contains { secretHeaders.contains($0.lowercased()) }
        }
        if !secretSteps.isEmpty {
            out.append("Login headers (Cookie / Authorization / CSRF) of steps \(secretSteps.map(\.id).joined(separator: ", ")) were removed from worker.js so your session isn't published.")
        }
        if base.isEmpty {
            let relative = recipe.steps.filter { s in
                let u = s.request.url.trimmingCharacters(in: .whitespaces)
                return !(u.hasPrefix("http://") || u.hasPrefix("https://") || u.hasPrefix("{{"))
            }
            if !relative.isEmpty {
                out.append("No base URL: steps with relative URLs (\(relative.map(\.id).joined(separator: ", "))) will fail.")
            }
        }
        if !hasCatalog {
            out.append("No catalog step: the addon is search-only (search is required in its catalog).")
        }
        return out
    }

    /// Steps that will run but can only ever answer with nothing (or the same page every time).
    private static func extractionWarnings(for recipe: Recipe, type: String) -> [String] {
        var out: [String] = []
        func texts(_ s: RecipeStep) -> [String] {
            [s.request.url, s.request.body ?? ""] + Array((s.request.headers ?? [:]).values) + Array((s.request.query ?? [:]).values)
        }
        func variables(_ s: RecipeStep) -> Set<String> { Set(texts(s).flatMap { Template.variables(in: $0) }) }
        func fieldNames(_ s: RecipeStep) -> Set<String> { Set((s.items?.fields ?? []).map(\.name)) }
        func chained(_ s: RecipeStep) -> Bool { s.foreach != nil || !(s.dependsOn ?? []).isEmpty }
        // Catalog/search ids that are absolute page URLs: the Worker loads the requested id itself when a
        // meta step (or a movie's streams step) has a fixed URL, so those are not a problem.
        let idsAreURLs = recipe.steps.contains { s in
            (s.role == .catalog || s.role == .search) && (s.items?.fields ?? []).contains { f in
                (f.name == "id" || f.name == "url")
                    && ((f.from.attr ?? "").hasPrefix("abs:") || (f.from.filters ?? []).contains("absurl"))
            }
        }

        for s in recipe.steps {
            switch s.role {
            case .search, .catalog:
                if s.items == nil {
                    out.append("Step “\(s.id)” (\(s.role.rawValue)) has no list rule, so it always returns nothing.")
                } else if !fieldNames(s).contains("name") || !(fieldNames(s).contains("id") || fieldNames(s).contains("url")) {
                    out.append("Step “\(s.id)” needs a “name” field and an “id” or “url” field, or every item is dropped.")
                }
                if s.role == .search, !variables(s).contains("query") {
                    out.append("Search step “\(s.id)” has no {{query}}: every search loads the same page.")
                }
                if s.role == .catalog, variables(s).isDisjoint(with: ["skip", "page"]) {
                    out.append("Catalog step “\(s.id)” has no {{page}} or {{skip}}: scrolling repeats the first page.")
                }
            case .meta:
                if !(s.values ?? []).contains(where: { $0.name == "name" }) {
                    out.append("Meta step “\(s.id)” has no “name” value: the addon falls back to a title made from the id, with no episode list.")
                }
                if variables(s).isEmpty, !chained(s), !idsAreURLs {
                    out.append("Meta step “\(s.id)” has a fixed URL: every item loads the same page. Use {{id}}.")
                }
                if type == "movie", fieldNames(s).contains("episode") || fieldNames(s).contains("season") {
                    out.append("Meta step “\(s.id)” lists episodes but the content type is “movie”: Stremio won't show them. Set the type to series.")
                }
            case .streams:
                if s.items == nil || !fieldNames(s).contains("url") {
                    out.append("Streams step “\(s.id)” has no list with a “url” field, so it always returns no streams.")
                }
                if variables(s).isEmpty, !chained(s), !(idsAreURLs && type != "series") {
                    out.append("Streams step “\(s.id)” has a fixed URL: every episode gets the same sources. Use {{id}}.")
                }
            case .helper:
                let used = recipe.steps.contains { ($0.dependsOn ?? []).contains(s.id) || $0.foreach?.sourceStepID == s.id }
                if !used { out.append("Helper step “\(s.id)” never runs: no step depends on it.") }
            }
        }
        return out
    }

    /// Origin of the first absolute, non-templated step URL.
    private static func inferredBase(_ recipe: Recipe) -> String {
        for s in recipe.steps {
            let u = s.request.url.trimmingCharacters(in: .whitespaces)
            guard u.hasPrefix("http://") || u.hasPrefix("https://"),
                  let c = URLComponents(string: u), let scheme = c.scheme, let host = c.host,
                  !host.contains("{") else { continue }
            return "\(scheme)://\(host)" + (c.port.map { ":\($0)" } ?? "")
        }
        return ""
    }

    /// Recipe as it ships: no cookies, no health samples, no picker fingerprints.
    private static let secretHeaders: Set<String> = ["cookie", "authorization", "proxy-authorization", "x-csrf-token"]

    private static func stripped(_ recipe: Recipe) -> Recipe {
        var r = recipe
        r.seedCookies = nil
        r.healthSamples = nil
        for i in r.steps.indices {
            // worker.js is public: never ship the recorded session's credentials inside it.
            if let headers = r.steps[i].request.headers {
                r.steps[i].request.headers = headers.filter { !secretHeaders.contains($0.key.lowercased()) }
            }
            if var values = r.steps[i].values {
                for j in values.indices { values[j].from.fingerprint = nil }
                r.steps[i].values = values
            }
            if var items = r.steps[i].items {
                items.list.fingerprint = nil
                for j in items.fields.indices { items.fields[j].from.fingerprint = nil }
                r.steps[i].items = items
            }
        }
        return r
    }

    // MARK: Helpers

    /// A JS literal (JSON is valid JS). Compact unless `pretty`.
    private static func literal<T: Encodable>(_ value: T, pretty: Bool = false) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
                                          : [.sortedKeys, .withoutEscapingSlashes]
        guard let text = String(data: try encoder.encode(value), encoding: .utf8) else {
            throw RecipeError.unsupported("could not encode the recipe")
        }
        return text
    }

    private static func asciiSlug(_ s: String) -> String {
        var out = ""
        var lastDash = true
        for u in s.lowercased().unicodeScalars {
            if u.isASCII, (u >= "a" && u <= "z") || (u >= "0" && u <= "9") {
                out.unicodeScalars.append(u)
                lastDash = false
            } else if !lastDash {
                out.append("-")
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Editor hook

extension RecipeEditorModel {
    /// Worker for the recipe as it is right now.
    func generateWorker(options: WorkerOptions = WorkerOptions()) throws -> WorkerBundle {
        try WorkerGenerator.generate(recipe, options: options)
    }
}
