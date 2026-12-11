//
//  RecipeEditorModel.swift
//  Addon Playground — Stage 3 (tasks 3.5, 3.6 — model side)
//
//  The working copy of a recipe while it is being built. Every picker/binding action
//  goes through here, then `runPreview` re-runs the recipe offline against the
//  recorded fixtures, so each tap shows its effect immediately.
//

import Foundation

/// What a For each rule will do, computed exactly like the interpreter / Worker: source items → match filter →
/// fan-out cap → one rendered request per item.
struct ForEachPreview {
    var source = ""
    var alias = "item"
    var sourceCount = 0
    var wanted: [String: String] = [:]
    var matched = 0
    var limit = 0
    var cap = 30
    var runs = 0
    var requests: [(item: String, url: String)] = []
    var error: String?

    var headline: String { "\(runs) request(s) from \(sourceCount) item(s) of “\(source)”" }

    var detail: String {
        var lines: [String] = []
        if wanted.isEmpty { lines.append("no match filter") }
        else { lines.append("match " + wanted.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ") + " → \(matched) of \(sourceCount)") }
        lines.append("limit \(limit) · Worker cap \(cap)")
        if sourceCount == 0 { lines.append("⚠︎ the source step returned no items") }
        else if matched == 0 { lines.append("⚠︎ no item matches the filter") }
        if matched > limit { lines.append("⚠︎ \(matched - limit) item(s) beyond the limit are skipped") }
        return lines.joined(separator: "\n")
    }

    var text: String {
        ([headline, detail, ""] + requests.enumerated().map { "\($0.offset + 1). \($0.element.item)\n   \($0.element.url)" })
            .joined(separator: "\n")
    }
}

@MainActor
final class RecipeEditorModel: ObservableObject {

    struct PreviewOutcome {
        var result: RoleResult?
        var error: String?
    }

    @Published private(set) var recipe: Recipe { didSet { scheduleSave() } }
    /// Values used for `{{variables}}` in previews (from the detected samples).
    @Published var samples: [String: String] { didSet { scheduleSave() } }

    // MARK: Auto-save

    private var saveTask: Task<Void, Never>?

    /// Debounced: every edit (recipe or samples) lands on disk shortly after the last change.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }
    @Published private(set) var outcomes: [StepRole: PreviewOutcome] = [:]

    private let transport: RecipeTransport
    private var liveTransport: RecipeTransport?
    private let store = PlaygroundStore.shared
    /// Off: previews replay the recorded responses. On: real requests (with the WebView fallback).
    @Published var live = false

    private var activeTransport: RecipeTransport {
        guard live else { return transport }
        if liveTransport == nil { liveTransport = TransportFactory.make(for: recipe) }
        return liveTransport!
    }

    /// Offline previews replay recordings; with this on, a request that was never recorded goes out live
    /// instead of failing with “No recorded response”.
    @Published var liveFallback = true

    private var previewTransport: RecipeTransport {
        guard !live, liveFallback else { return activeTransport }
        if liveTransport == nil { liveTransport = TransportFactory.make(for: recipe) }
        return FallbackTransport(primary: transport, fallback: liveTransport!)
    }
    /// The recorded request behind each step (present when built from a draft).
    private(set) var exchanges: [String: RecordedExchange] = [:]
    private(set) var draft: RecipeDraft?
    var recorder: PlaygroundRecorder { .shared }

    init(recipe: Recipe, transport: RecipeTransport, samples: [String: String] = [:]) {
        self.recipe = recipe
        self.transport = transport
        self.samples = samples
    }

    /// Skeleton from a Stage 1 draft, previewed against that draft's own recorded responses.
    convenience init(draft: RecipeDraft, recorder: PlaygroundRecorder = .shared) {
        let fresh = Recipe.skeleton(from: draft)
        // Resume the saved copy (same id as the draft) so edits survive rebuilds and relaunches.
        let restored = PlaygroundStore.shared.loadRecipe(draft.id).map { RecipeEditorModel.merge(saved: $0, into: fresh) } ?? fresh
        self.init(recipe: restored, transport: FixtureTransport.from(draft: draft, recorder: recorder),
                  samples: restored.healthSamples ?? [:])
        self.draft = draft
        for (step, pinned) in zip(fresh.steps, draft.steps) { exchanges[step.id] = pinned.exchange }
    }

    /// Saved recipe wins; steps pinned since then are added, pinned steps removed from the draft are dropped.
        /// Steps added in the editor (no recording behind them: the embed follow-up …) are kept, right after the step they
        /// depend on. An id that looks like a skeleton id (role, role2 …) is a pinned step, so it can be "removed".
        private static func merge(saved: Recipe, into fresh: Recipe) -> Recipe {
            var result = saved
            let savedByID = Dictionary(saved.steps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var steps = fresh.steps.map { savedByID[$0.id] ?? $0 }
            let freshIDs = Set(fresh.steps.map(\.id))
            for extra in saved.steps where !freshIDs.contains(extra.id) && !isSkeletonID(extra.id) {
                let anchor = (extra.dependsOn ?? []).compactMap { dep in steps.firstIndex { $0.id == dep } }.max()
                steps.insert(extra, at: anchor.map { $0 + 1 } ?? steps.count)
            }
            result.steps = steps
            return result
        }

        /// `search`, `catalog2`, `streams3` … — the ids RecipeSkeleton gives to pinned requests.
        private static func isSkeletonID(_ id: String) -> Bool {
            id.range(of: #"^(search|catalog|meta|streams|helper)\d*$"#, options: .regularExpression) != nil
        }

    // MARK: Picker source

    struct PickerSource {
        var body: String
        var rendered: String?
        var url: URL
        var isJSON: Bool
    }

    /// The response the pickers work on: the recorded body, else one live request.
    func pickerSource(for stepID: String) async -> PickerSource? {
        if let ex = exchanges[stepID], let body = recorder.body(of: ex), let url = URL(string: ex.url) {
            return PickerSource(body: body, rendered: recorder.renderedBody(of: ex), url: url, isJSON: Self.looksLikeJSON(body))
        }
        guard let step = step(stepID) else { return nil }
        let interpreter = RecipeInterpreter(recipe: recipe, transport: transport)
        guard let request = try? interpreter.buildRequest(step, vars: (recipe.variables ?? [:]).merging(samples) { _, n in n }),
              let response = try? await transport.send(request) else { return nil }
        let text = response.text
        return PickerSource(body: text, rendered: nil, url: response.url, isJSON: Self.looksLikeJSON(text))
    }

    static func looksLikeJSON(_ text: String) -> Bool {
        guard let first = text.drop(while: { $0.isWhitespace }).first, first == "{" || first == "[" else { return false }
        return JSONParse.parse(text) != nil
    }

    // MARK: Lookup

    func step(_ id: String) -> RecipeStep? { recipe.steps.first { $0.id == id } }

    private func mutate(_ id: String, _ change: (inout RecipeStep) -> Void) {
        guard let i = recipe.steps.firstIndex(where: { $0.id == id }) else { return }
        change(&recipe.steps[i])
    }

    // MARK: Single values (e.g. title, description)

    func setValue(step: String, rule: ValueRule) {
        mutate(step) { s in
            var rules = s.values ?? []
            if let i = rules.firstIndex(where: { $0.name == rule.name }) { rules[i] = rule } else { rules.append(rule) }
            s.values = rules
        }
    }

    func removeValue(step: String, name: String) {
        mutate(step) { s in
            s.values = (s.values ?? []).filter { $0.name != name }
            if s.values?.isEmpty == true { s.values = nil }
        }
    }

    // MARK: Lists (e.g. search results, episodes, stream sources)

    /// Sets what repeats. Existing field rules are kept.
    func setItemsList(step: String, list: Extractor, unique: String? = nil) {
        mutate(step) { s in
            var rule = s.items ?? ItemsRule(list: list, fields: [])
            rule.list = list
            if let unique { rule.unique = unique }
            s.items = rule
        }
    }

    func setItemField(step: String, rule: ValueRule) {
        mutate(step) { s in
            guard var items = s.items else { return }
            if let i = items.fields.firstIndex(where: { $0.name == rule.name }) { items.fields[i] = rule } else { items.fields.append(rule) }
            s.items = items
        }
    }

    func removeItemField(step: String, name: String) {
        mutate(step) { s in
            guard var items = s.items else { return }
            items.fields.removeAll { $0.name == name }
            s.items = items
        }
    }

    /// Edits a step's list rule in place (keep-rules, reverse, …).
    func updateItems(step: String, _ change: (inout ItemsRule) -> Void) {
        mutate(step) { s in
            guard var rule = s.items else { return }
            change(&rule)
            s.items = rule
        }
    }

    // MARK: Request editing (3.6)

    func setRequest(step: String, _ change: (inout RequestSpec) -> Void) {
        mutate(step) { change(&$0.request) }
    }

    /// Include/exclude one request header.
    func setHeader(step: String, name: String, value: String?) {
        mutate(step) { s in
            var headers = s.request.headers ?? [:]
            if let value { headers[name] = value } else { headers.removeValue(forKey: name) }
            s.request.headers = headers.isEmpty ? nil : headers
        }
    }

    /// Turns the chosen differences between two recordings into `{{variables}}` on `step`.
    func applyVariables(step: String, chosen: [VariableCandidate]) {
        mutate(step) { $0.request = VariableDetector.apply(chosen, to: $0.request) }
        for (k, v) in VariableDetector.samples(chosen) where samples[k] == nil { samples[k] = v }
    }

    func setRole(step: String, _ role: StepRole) { mutate(step) { $0.role = role } }
    func setStepTitle(step: String, _ title: String) { mutate(step) { $0.title = title } }

    func removeStep(_ id: String) {
        recipe.steps.removeAll { $0.id == id }
        for i in recipe.steps.indices {
            recipe.steps[i].dependsOn = recipe.steps[i].dependsOn?.filter { $0 != id }
            if recipe.steps[i].dependsOn?.isEmpty == true { recipe.steps[i].dependsOn = nil }
            if recipe.steps[i].foreach?.sourceStepID == id { recipe.steps[i].foreach = nil }
        }
    }

    func renameRecipe(_ name: String) { recipe.name = name }
    func setBaseURL(_ url: String?) { recipe.baseURL = (url?.isEmpty ?? true) ? nil : url }
    func setContentType(_ type: String) { recipe.contentType = type }
    func setPageSize(_ n: Int?) { recipe.pageSize = n }
    func removeSeedCookies() { recipe.seedCookies = nil }
    func setAllowedHosts(_ hosts: [String]) { recipe.allowedHosts = hosts.isEmpty ? nil : hosts }

    func clearItems(step: String) { mutate(step) { $0.items = nil } }

    /// Replaces the whole recipe (used when regenerating from a draft or after an import).
    func replace(recipe new: Recipe) { recipe = new }

    func setDependsOn(step: String, _ ids: [String]) {
        mutate(step) { $0.dependsOn = ids.isEmpty ? nil : ids }
    }

    func setForEach(step: String, _ rule: ForEachRule?) {
        mutate(step) { $0.foreach = rule }
    }

    // MARK: Preview

    func runPreview(for role: StepRole) async {
        let interpreter = RecipeInterpreter(recipe: recipe, transport: activeTransport)
        do {
            outcomes[role] = PreviewOutcome(result: try await interpreter.run(role: role, inputs: samples), error: nil)
        } catch {
            outcomes[role] = PreviewOutcome(result: nil, error: (error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
    }

    /// One-off run used by the test lab.
    func run(role: StepRole, inputs: [String: String]) async throws -> RoleResult {
        let merged = samples.merging(inputs) { _, new in new }
        return try await RecipeInterpreter(recipe: recipe, transport: previewTransport).run(role: role, inputs: merged)
    }

    // MARK: For each preview

    func forEachPreview(step stepID: String) async -> ForEachPreview {
        var p = ForEachPreview()
        guard let target = step(stepID), let fan = target.foreach else { p.error = "This step has no For each rule."; return p }
        let interpreter = RecipeInterpreter(recipe: recipe, transport: activeTransport)
        p.source = fan.sourceStepID
        p.alias = fan.aliasName
        p.cap = interpreter.maxFanOut
        do {
            let ran = try await interpreter.runStep(fan.sourceStepID, inputs: samples)
            var items = ran.items
            p.sourceCount = items.count
            if let match = fan.match, !match.isEmpty {
                var wanted: [String: String] = [:]
                for (k, t) in match { if let v = try? Template.render(t, vars: ran.vars), !v.isEmpty { wanted[k] = v } }
                p.wanted = wanted
                items = items.filter { item in wanted.allSatisfy { item[$0.key] == $0.value } }
            }
            p.matched = items.count
            p.limit = max(0, min(fan.limit ?? interpreter.maxFanOut, interpreter.maxFanOut))
            for (index, item) in items.prefix(p.limit).enumerated() {
                var vars = ran.vars
                for (k, v) in item { vars["\(fan.aliasName).\(k)"] = v }
                vars["\(fan.aliasName).index"] = String(index)
                let label = item["name"] ?? item["title"] ?? item["url"] ?? item["id"] ?? "item \(index + 1)"
                do {
                    p.requests.append((label, try interpreter.buildRequest(target, vars: vars).url.absoluteString))
                } catch {
                    p.requests.append((label, "✗ " + ((error as? LocalizedError)?.errorDescription ?? "\(error)")))
                }
            }
            p.runs = min(items.count, p.limit)
        } catch {
            p.error = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
        return p
    }

    // MARK: Regression (5.5)

    func regression(live useLive: Bool) async -> [RoleReport] {
        await RegressionRunner.run(recipe: recipe, transport: useLive ? TransportFactory.make(for: recipe) : transport,
                                   samples: samples, goldens: GoldenStore.load(recipe.id))
    }

    /// Runs offline and stores today's output as the reference for future runs.
    func recordGolden() async -> [RoleReport] {
        let reports = await RegressionRunner.run(recipe: recipe, transport: transport, samples: samples, goldens: [:])
        var snapshots: [String: RoleSnapshot] = [:]
        for r in reports where r.status != .failed { if let s = r.snapshot { snapshots[r.role.rawValue] = s } }
        GoldenStore.save(snapshots, for: recipe.id)
        return reports
    }

    // MARK: Persist / export

    func save() {
        saveTask?.cancel()
        var r = recipe                      // copy: mutating `recipe` here would re-trigger auto-save forever
        r.healthSamples = samples.isEmpty ? nil : samples
        store.save(r)
    }

    func exportJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        var shareable = recipe
        shareable.seedCookies = nil          // never export cookies
        return try encoder.encode(shareable)
    }
}
