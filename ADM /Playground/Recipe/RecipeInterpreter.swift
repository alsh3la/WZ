//
//  RecipeInterpreter.swift
//  Addon Playground — Stage 2 (tasks 2.3, 2.5)
//
//  Runs a recipe for one role:
//      plan  → the role's steps + everything they depend on (declared order)
//      step  → render request → transport → status check → values + items
//      state → every value is visible to later steps as {{stepID.name}}
//  Fan-out steps run once per item of an earlier list, sequentially (polite to the site).
//

import Foundation

// MARK: - Results & trace

struct StepTrace: Identifiable, Sendable {
    let id = UUID()
    var stepID: String
    var title: String
    var method: String
    var url: String
    var status: Int?
    var durationMs: Int = 0
    var valueCount = 0
    var itemCount = 0
    var warnings: [String] = []
    var error: String?
}

struct RoleResult: Sendable {
    var role: StepRole
    var contentType: String
    /// Merged `values` of the role's steps (later steps win).
    var values: [String: String]
    /// Concatenated `items` of the role's steps.
    var items: [[String: String]]
    var trace: [StepTrace]
}

// MARK: - Interpreter

final class RecipeInterpreter: @unchecked Sendable {

    private struct RunState {
        var vars: [String: String]
        var values: [String: [String: String]] = [:]
        var items: [String: [[String: String]]] = [:]
        var trace: [StepTrace] = []
    }

    let recipe: Recipe
    private let transport: RecipeTransport
    /// Hard cap for any fan-out, whatever the recipe asks for.
    var maxFanOut = 30

    init(recipe: Recipe, transport: RecipeTransport) {
        self.recipe = recipe
        self.transport = transport
    }

    // MARK: Entry point

    /// `inputs` are the addon's parameters: `query` (search), `page`/`skip`/`genre` (catalog),
    /// `id` (meta, streams), `season`/`episode`, …
    func run(role: StepRole, inputs: [String: String] = [:]) async throws -> RoleResult {
        let plan = try plan(for: role)
        var state = RunState(vars: (recipe.variables ?? [:]).merging(inputs) { _, new in new })

        for step in plan {
            try await execute(step, state: &state)
        }

        let roleSteps = plan.filter { $0.role == role }
        var values: [String: String] = [:]
        var items: [[String: String]] = []
        for step in roleSteps {
            values.merge(state.values[step.id] ?? [:]) { _, new in new }
            items += state.items[step.id] ?? []
        }
        return RoleResult(role: role, contentType: recipe.type, values: values, items: items, trace: state.trace)
    }

    // MARK: Planning

    func plan(for role: StepRole) throws -> [RecipeStep] {
        var byID: [String: RecipeStep] = [:]
        for s in recipe.steps where byID[s.id] == nil { byID[s.id] = s }

        var needed = Set<String>()
        func add(_ id: String) throws {
            guard let step = byID[id] else { throw RecipeError.unknownStep(id) }
            guard needed.insert(id).inserted else { return }
            for dep in step.dependsOn ?? [] { try add(dep) }
            if let source = step.foreach?.sourceStepID { try add(source) }
        }
        for s in recipe.steps where s.role == role { try add(s.id) }
        guard !needed.isEmpty else { throw RecipeError.noStep(role) }
        return ordered(recipe.steps.filter { needed.contains($0.id) })
    }

    /// Declared order, except that a step always runs after the steps it depends on
    /// (a step declared before its dependency used to run first and see no values).
    private func ordered(_ steps: [RecipeStep]) -> [RecipeStep] {
        var byID: [String: RecipeStep] = [:]
        for s in steps where byID[s.id] == nil { byID[s.id] = s }
        var done = Set<String>(), visiting = Set<String>()
        var out: [RecipeStep] = []
        func visit(_ s: RecipeStep) {
            guard !done.contains(s.id), visiting.insert(s.id).inserted else { return }   // a cycle keeps declared order
            let deps = (s.dependsOn ?? []) + [s.foreach?.sourceStepID].compactMap { $0 }
            for d in deps { if let dep = byID[d] { visit(dep) } }
            visiting.remove(s.id)
            if done.insert(s.id).inserted { out.append(s) }
        }
        steps.forEach(visit)
        return out
    }

    /// Runs `stepID` and everything it needs; returns that step's items and the variables at that point
    /// (what a For each rule reads: its source items + the vars its match template renders against).
    func runStep(_ stepID: String, inputs: [String: String] = [:]) async throws -> (items: [[String: String]], vars: [String: String]) {
        var byID: [String: RecipeStep] = [:]
        for s in recipe.steps where byID[s.id] == nil { byID[s.id] = s }
        var needed = Set<String>()
        func add(_ id: String) throws {
            guard let step = byID[id] else { throw RecipeError.unknownStep(id) }
            guard needed.insert(id).inserted else { return }
            for dep in step.dependsOn ?? [] { try add(dep) }
            if let source = step.foreach?.sourceStepID { try add(source) }
        }
        try add(stepID)
        var state = RunState(vars: (recipe.variables ?? [:]).merging(inputs) { _, new in new })
        for step in ordered(recipe.steps.filter { needed.contains($0.id) }) { try await execute(step, state: &state) }
        return (state.items[stepID] ?? [], state.vars)
    }

    // MARK: Execution

    private func execute(_ step: RecipeStep, state: inout RunState) async throws {
        guard let fan = step.foreach else {
            let out = try await runOnce(step, vars: state.vars, trace: &state.trace)
            store(out, for: step, in: &state)
            return
        }

        var source = state.items[fan.sourceStepID] ?? []
        if let match = fan.match, !match.isEmpty {
            // Only items whose fields equal the rendered template run (empty rendering = no constraint).
            var wanted: [String: String] = [:]
            for (key, template) in match {
                if let v = try? Template.render(template, vars: state.vars), !v.isEmpty { wanted[key] = v }
            }
            source = source.filter { item in wanted.allSatisfy { item[$0.key] == $0.value } }
        }
        let limit = max(0, min(fan.limit ?? maxFanOut, maxFanOut))
        var allItems: [[String: String]] = []
        var firstValues: [String: String] = [:]
        var failures: [Error] = []
        var attempted = 0

        for (index, item) in source.prefix(limit).enumerated() {
            attempted += 1
            var vars = state.vars
            for (k, v) in item { vars["\(fan.aliasName).\(k)"] = v }
            vars["\(fan.aliasName).index"] = String(index)
            do {
                let out = try await runOnce(step, vars: vars, trace: &state.trace)
                allItems += out.items
                if firstValues.isEmpty { firstValues = out.values }
            } catch {
                failures.append(error)        // one bad item must not sink the whole fan-out
            }
        }
        if attempted > 0, failures.count == attempted, let first = failures.first { throw first }
        store((firstValues, allItems), for: step, in: &state)
    }

    private func store(_ out: (values: [String: String], items: [[String: String]]),
                       for step: RecipeStep, in state: inout RunState) {
        state.values[step.id] = out.values
        state.items[step.id] = out.items
        for (k, v) in out.values { state.vars["\(step.id).\(k)"] = v }
    }

    private func runOnce(_ step: RecipeStep, vars: [String: String],
                         trace: inout [StepTrace]) async throws -> (values: [String: String], items: [[String: String]]) {
        let started = Date()
        var t = StepTrace(stepID: step.id, title: step.title ?? step.id, method: step.request.verb, url: step.request.url)
        func ms() -> Int { Int(Date().timeIntervalSince(started) * 1000) }

        do {
            let request = try buildRequest(pinToId(step, vars: vars), vars: vars)
            t.url = request.url.absoluteString
            let response = try await transport.send(request)
            t.status = response.status

            let accepted = step.expectStatus ?? Array(200..<400)
            guard accepted.contains(response.status) else {
                throw RecipeError.http(step: step.id, status: response.status, url: response.url.absoluteString)
            }

            let doc = ResponseDoc(response)
            doc.vars = vars
            var values: [String: String] = [:]
            for rule in step.values ?? [] {
                if let v = try Extraction.value(of: rule, in: .response(doc)), !v.isEmpty {
                    values[rule.name] = v
                } else if rule.isRequired {
                    throw RecipeError.extractionFailed(step: step.id, name: rule.name)
                } else {
                    t.warnings.append("value “\(rule.name)” not found")
                }
            }

            var items: [[String: String]] = []
            if let rule = step.items {
                let result = try Extraction.items(rule, response: doc)
                items = result.items
                t.warnings += result.warnings
            }

            t.valueCount = values.count
            t.itemCount = items.count
            t.durationMs = ms()
            trace.append(t)
            return (values, items)
        } catch {
            t.error = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            t.durationMs = ms()
            trace.append(t)
            throw error
        }
    }

    /// Same rule as the Worker: a meta (or movie streams) step with a fixed URL answers every item with that one page.
    /// When the requested id is itself a page URL, that URL is the page to load.
    private func pinToId(_ step: RecipeStep, vars: [String: String]) -> RecipeStep {
        let applies = step.role == .meta || (step.role == .streams && recipe.type != "series")
        guard applies, step.foreach == nil, let id = vars["id"],
              id.lowercased().hasPrefix("http://") || id.lowercased().hasPrefix("https://"),
              !step.request.url.contains("{{") else { return step }
        var pinned = step
        pinned.request.url = id
        return pinned
    }

    // MARK: Request building

    func buildRequest(_ step: RecipeStep, vars: [String: String]) throws -> ResolvedRequest {
        let spec = step.request
        let base = recipe.baseURL.flatMap(URL.init(string:))

        let rendered = try Template.render(spec.url, vars: vars, base: base)
        var url = try Self.resolve(rendered, base: base)

        if let query = spec.query, !query.isEmpty,
           var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            // Percent-encode like the Worker's encodeURIComponent: URLQueryItem leaves "+" alone, which servers read as a space.
            var encoded = comps.percentEncodedQuery ?? ""
            for key in query.keys.sorted() {
                let value = try Template.render(query[key] ?? "", vars: vars, base: base)
                encoded += (encoded.isEmpty ? "" : "&") + Filters.urlEncode(key) + "=" + Filters.urlEncode(value)
            }
            comps.percentEncodedQuery = encoded
            url = comps.url ?? url
        }

        guard recipe.allows(url) else { throw RecipeError.hostNotAllowed(url.host ?? url.absoluteString) }

        var headers: [String: String] = [:]
        if let ua = recipe.userAgent { headers["User-Agent"] = ua }
        if let lang = recipe.acceptLanguage { headers["Accept-Language"] = lang }
        for (k, v) in spec.headers ?? [:] { headers[k] = try Template.render(v, vars: vars, base: base) }

        var body: Data?
        if let b = spec.body {
            body = Data(try Template.render(b, vars: vars, base: base).utf8)
            if !headers.keys.contains(where: { $0.lowercased() == "content-type" }) {
                switch spec.bodyType {
                case .json?: headers["Content-Type"] = "application/json"
                case .form?: headers["Content-Type"] = "application/x-www-form-urlencoded"
                default:     break
                }
            }
        }

        return ResolvedRequest(method: spec.verb, url: url, headers: headers, body: body,
                               timeout: spec.timeout ?? 20)
    }

    /// Absolute URL, or relative to the recipe's base. Non-ASCII characters are percent-encoded.
    static func resolve(_ string: String, base: URL?) throws -> URL {
        let encoded = encodeNonASCII(string.trimmingCharacters(in: .whitespacesAndNewlines))
        if let u = URL(string: encoded), u.scheme != nil { return u }
        if let base, let u = URL(string: encoded, relativeTo: base)?.absoluteURL { return u }
        throw RecipeError.badURL(string)
    }

    private static func encodeNonASCII(_ s: String) -> String {
        var out = ""
        for ch in s {
            if ch.isASCII && ch != " " { out.append(ch) }
            else { out += String(ch).addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "")) ?? String(ch) }
        }
        return out
    }
}
