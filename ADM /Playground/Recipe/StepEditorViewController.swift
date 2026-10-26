//
//  StepEditorViewController.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  StepEditorViewController.swift
//  Addon Playground — Stage 3 (tasks 3.1, 3.5, 3.6 — UI) + Stage 5 hooks
//
//  Request · Variables · Values · List · Chain · Preview, all on one screen.
//  Every change re-runs the offline preview so its effect is visible immediately.
//

import UIKit
import SwiftSoup

@MainActor
final class StepEditorViewController: RowListViewController {

    private enum PickPurpose { case value, list, field }

    private let model: RecipeEditorModel
    private let stepID: String
    private var removedHeaders: [String: String] = [:]
    private var running = false
    private var minimizing = false
    fileprivate var advice: StepAdvice?
    fileprivate var analyzing = false
    private var forEachPreview: ForEachPreview?
    private var previewingForEach = false

    init(model: RecipeEditorModel, stepID: String) {
        self.model = model
        self.stepID = stepID
        super.init(nibName: nil, bundle: nil)
        title = model.step(stepID)?.title ?? stepID
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var step: RecipeStep? { model.step(stepID) }

    override func viewDidLoad() {
        super.viewDidLoad()
        let item = UIBarButtonItem(title: nil, image: UIImage(systemName: "shippingbox"), primaryAction: nil, menu: nil)
        item.menu = WorkerExport.menu(model: model, from: self, barButton: item)
        let previewItem = UIBarButtonItem(title: nil, image: UIImage(systemName: "play.rectangle.on.rectangle"),
                                          primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.model.save()
            StremioPreview.show(StremioPreview.editorSource(for: self.model), from: self)
        }, menu: nil)
        navigationItem.rightBarButtonItems = [item, previewItem]
        // First visit with no rules yet: read the recording and offer suggestions right away.
        if step?.values == nil, step?.items == nil { runAdvice(auto: true) }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()   // the debug screen may have changed the list rules
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent { model.save() }   // appears under Playground ▸ Generate Worker
    }

    // MARK: Sections

    override func buildSections() -> [RowSection] {
        guard let step else { return [] }
        return [adviceSection(step), requestSection(step), variablesSection(step), valuesSection(step),
                listSection(step), chainSection(step), previewSection(step)].compactMap { $0 }
    }

    // MARK: Request (3.6)

    private func requestSection(_ step: RecipeStep) -> RowSection {
        var rows: [Row] = []
        rows.append(Row(title: step.request.url, subtitle: "URL template", symbol: "link", mono: true, onTap: { [weak self] in
            guard let self else { return }
            self.prompt("URL", message: "Use {{variables}} here. Add `| urlencode` inside the URL.", text: step.request.url) { v in
                self.model.setRequest(step: self.stepID) { $0.url = v }; self.changed()
            }
        }))
        rows.append(Row(title: step.request.verb, subtitle: "method", symbol: "arrow.up.arrow.down", onTap: { [weak self] in
            guard let self else { return }
            self.choose("Method", options: ["GET", "POST", "PUT", "HEAD"].map { m in
                (title: m, destructive: false, action: { [weak self] in
                    guard let self else { return }
                    self.model.setRequest(step: self.stepID) { $0.method = m == "GET" ? nil : m }; self.changed()
                })
            })
        }))

        for key in (step.request.query ?? [:]).keys.sorted() {
            let value = step.request.query?[key] ?? ""
            rows.append(Row(title: "\(key) = \(value)", subtitle: "query parameter", symbol: "questionmark.circle", mono: true, onTap: { [weak self] in
                guard let self else { return }
                self.prompt("Query “\(key)”", text: value) { v in
                    self.model.setRequest(step: self.stepID) { $0.query?[key] = v }; self.changed()
                }
            }, onDelete: { [weak self] in
                guard let self else { return }
                self.model.setRequest(step: self.stepID) { $0.query?.removeValue(forKey: key); if $0.query?.isEmpty == true { $0.query = nil } }
                self.changed()
            }))
        }
        rows.append(Row(title: "Add query parameter", symbol: "plus.circle", onTap: { [weak self] in
            guard let self else { return }
            self.prompt("Parameter name", placeholder: "q") { name in
                guard !name.isEmpty else { return }
                self.prompt("Value for “\(name)”", placeholder: "{{query}}") { value in
                    self.model.setRequest(step: self.stepID) { var q = $0.query ?? [:]; q[name] = value; $0.query = q }; self.changed()
                }
            }
        }))

        // Headers: a switch removes/restores each one without losing its value.
        let current = step.request.headers ?? [:]
        for name in current.keys.sorted() {
            rows.append(Row(title: name, subtitle: current[name], symbol: "list.bullet.rectangle", mono: true,
                            toggle: (true, { [weak self] on in
                guard let self, !on else { return }
                self.removedHeaders[name] = current[name]
                self.model.setHeader(step: self.stepID, name: name, value: nil); self.changed()
            })))
        }
        for name in removedHeaders.keys.sorted() {
            rows.append(Row(title: name, subtitle: removedHeaders[name], symbol: "list.bullet.rectangle", tint: theme.secondaryText, mono: true,
                            toggle: (false, { [weak self] on in
                guard let self, on, let value = self.removedHeaders[name] else { return }
                self.removedHeaders.removeValue(forKey: name)
                self.model.setHeader(step: self.stepID, name: name, value: value); self.changed()
            })))
        }
        rows.append(Row(title: "Add header", symbol: "plus.circle", onTap: { [weak self] in
            guard let self else { return }
            self.prompt("Header name", placeholder: "Referer") { name in
                guard !name.isEmpty else { return }
                self.prompt("Value", placeholder: "https://example.com/") { value in
                    self.model.setHeader(step: self.stepID, name: name, value: value); self.changed()
                }
            }
        }))
        rows.append(Row(title: "Load through WebView", subtitle: "For JS challenges / script-built tokens (GET only)", symbol: "safari",
                        toggle: (step.request.viaWebView ?? false, { [weak self] on in
            guard let self else { return }
            self.model.setRequest(step: self.stepID) { $0.viaWebView = on ? true : nil }; self.changed()
        })))
        rows.append(Row(title: minimizing ? "Minimizing…" : "Minimize headers", subtitle: "Re-sends the request, dropping one header at a time (live network)",
                        symbol: "scissors", onTap: minimizing ? nil : { [weak self] in self?.minimizeHeaders() }))
        return RowSection(header: "REQUEST", footer: "Switches take a header out of the request without forgetting it.", rows: rows)
    }

    // MARK: Variables (3.1)

    private func variablesSection(_ step: RecipeStep) -> RowSection? {
        var texts = [step.request.url] + Array((step.request.query ?? [:]).values) + Array((step.request.headers ?? [:]).values)
        if let b = step.request.body { texts.append(b) }
        let names = texts.flatMap { Template.variables(in: $0) }.filter { !$0.contains(".") }
        var seen = Set<String>()
        let unique = names.filter { seen.insert($0).inserted }

        var rows: [Row] = unique.map { name in
            Row(title: "{{\(name)}}", subtitle: "sample: \(model.samples[name] ?? "— tap to set")", symbol: "curlybraces", mono: true, onTap: { [weak self] in
                guard let self else { return }
                self.prompt("Sample for {{\(name)}}", message: "Used by previews. It must match a recorded request when previewing offline.",
                            text: self.model.samples[name] ?? "") { v in self.model.samples[name] = v; self.changed() }
            })
        }
        if hasComparablePair(step) {
            rows.append(Row(title: "Detect variables from two recordings…", symbol: "wand.and.stars", disclosure: true, onTap: { [weak self] in self?.detectVariables() }))
        }
        return rows.isEmpty ? nil : RowSection(header: "VARIABLES", rows: rows)
    }

    private func hasComparablePair(_ step: RecipeStep) -> Bool {
        guard let draft = model.draft, let id = model.exchanges[stepID]?.id else { return false }
        return VariableDetector.comparablePairs(in: draft).contains { $0.0.exchange.id == id || $0.1.exchange.id == id }
    }

    private func detectVariables() {
        guard let draft = model.draft, let mine = model.exchanges[stepID] else { return }
        let pairs = VariableDetector.comparablePairs(in: draft).filter { $0.0.exchange.id == mine.id || $0.1.exchange.id == mine.id }
        guard let pair = pairs.first else { return }
        let found = VariableDetector.detect(pair.0.exchange, pair.1.exchange)
        guard !found.isEmpty else { toast("The two recordings are identical"); return }
        navigationController?.pushViewController(VariableSheetViewController(candidates: found) { [weak self] chosen in
            guard let self else { return }
            self.model.applyVariables(step: self.stepID, chosen: chosen)
            self.navigationController?.popToViewController(self, animated: true)
            self.changed()
        }, animated: true)
    }

    // MARK: Values / list (3.2, 3.3, 3.4)

    private func valuesSection(_ step: RecipeStep) -> RowSection {
        var rows: [Row] = (step.values ?? []).map { rule in
            Row(title: rule.name + (rule.isRequired ? "  *" : ""), subtitle: summary(rule.from), symbol: "tag", mono: true, onTap: { [weak self] in
                self?.ruleOptions(rule, isField: false)
            }, onDelete: { [weak self] in
                guard let self else { return }
                self.model.removeValue(step: self.stepID, name: rule.name); self.changed()
            })
        }
        rows.append(Row(title: "Add value from response…", symbol: "plus.circle", disclosure: true, onTap: { [weak self] in self?.startPick(.value) }))
        return RowSection(header: "VALUES  (single results, e.g. a title)", rows: rows)
    }

    private func listSection(_ step: RecipeStep) -> RowSection {
        var rows: [Row] = []
        if let items = step.items {
            rows.append(Row(title: "List", subtitle: summary(items.list) + (items.unique.map { "  ·  unique: \($0)" } ?? ""),
                            symbol: "list.bullet", mono: true, onTap: { [weak self] in
                guard let self else { return }
                self.choose("List", options: [
                    ("Pick again from response…", false, { [weak self] in self?.startPick(.list) }),
                    ("Make unique by a field…", false, { [weak self] in
                        guard let self else { return }
                        self.prompt("Unique field", text: items.unique ?? "id") { v in
                            self.model.setItemsList(step: self.stepID, list: items.list, unique: v.isEmpty ? nil : v); self.changed()
                        }
                    }),
                    ("Remove list", true, { [weak self] in
                        guard let self else { return }
                        self.model.clearItems(step: self.stepID); self.changed()
                    })
                ])
            }))
            for rule in items.fields {
                rows.append(Row(title: rule.name + (rule.isRequired ? "  *" : ""), subtitle: summary(rule.from), symbol: "tag", mono: true, onTap: { [weak self] in
                    self?.ruleOptions(rule, isField: true)
                }, onDelete: { [weak self] in
                    guard let self else { return }
                    self.model.removeItemField(step: self.stepID, name: rule.name); self.changed()
                }))
            }
            rows.append(Row(title: "Add field from the first item…", symbol: "plus.circle", disclosure: true, onTap: { [weak self] in self?.startPick(.field) }))
            rows.append(Row(title: step.role == .meta ? "Debug episode list…" : "Debug list…",
                            subtitle: "Blocks matched, S/E collisions, keep-rules, numbering, test another title",
                            symbol: "ladybug", disclosure: true, onTap: { [weak self] in
                guard let self else { return }
                self.navigationController?.pushViewController(EpisodeDebugViewController(model: self.model, stepID: self.stepID), animated: true)
            }))
        } else {
            rows.append(Row(title: "Set list from response…", subtitle: "Search results, episodes, stream sources…", symbol: "plus.circle", disclosure: true,
                            onTap: { [weak self] in self?.startPick(.list) }))
        }
        return RowSection(header: "LIST  (repeating items)", footer: "* required: an item without it is dropped.", rows: rows)
    }

    private func ruleOptions(_ rule: ValueRule, isField: Bool) {
        choose(rule.name, message: summary(rule.from), options: [
            (rule.isRequired ? "Make optional" : "Make required", false, { [weak self] in
                guard let self else { return }
                var r = rule; r.required = rule.isRequired ? nil : true
                if isField { self.model.setItemField(step: self.stepID, rule: r) } else { self.model.setValue(step: self.stepID, rule: r) }
                self.changed()
            }),
            ("Filters…", false, { [weak self] in
                guard let self else { return }
                self.prompt("Filters", message: "Comma-separated, e.g. trim, absurl, regex:(\\d+)",
                            text: (rule.from.filters ?? []).joined(separator: ", ")) { v in
                    var r = rule
                    let list = v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    r.from.filters = list.isEmpty ? nil : list
                    if isField { self.model.setItemField(step: self.stepID, rule: r) } else { self.model.setValue(step: self.stepID, rule: r) }
                    self.changed()
                }
            }),
            ("Join all matches…", false, { [weak self] in
                guard let self else { return }
                self.prompt("Separator", message: "Empty = first match only", text: rule.join ?? "") { v in
                    var r = rule; r.join = v.isEmpty ? nil : v
                    if isField { self.model.setItemField(step: self.stepID, rule: r) } else { self.model.setValue(step: self.stepID, rule: r) }
                    self.changed()
                }
            }),
            ("Remove", true, { [weak self] in
                guard let self else { return }
                if isField { self.model.removeItemField(step: self.stepID, name: rule.name) } else { self.model.removeValue(step: self.stepID, name: rule.name) }
                self.changed()
            })
        ])
    }

    private func summary(_ e: Extractor) -> String {
        var s = "\(e.kind.rawValue)  \(e.path.isEmpty ? "&" : e.path)"
        if let a = e.attr { s += "  @\(a)" }
        if let scope = e.scope { s += "  in \(scope)" }
        if let f = e.filters, !f.isEmpty { s += "  | " + f.joined(separator: " | ") }
        return s
    }

    // MARK: Picking

    private func startPick(_ purpose: PickPurpose) {
        Task { @MainActor in
            guard let source = await model.pickerSource(for: stepID) else {
                toast("No sample response — pin the request or fix the URL first"); return
            }
            var itemRoot: ExtractionNode?
            if purpose == .field {
                guard let list = step?.items?.list else { toast("Set the list first"); return }
                let doc = ResponseDoc(ResolvedResponse(status: 200, url: source.url, headers: [:], body: Data(source.body.utf8)))
                itemRoot = (try? Extraction.listNodes(list, doc: doc))?.first
                guard itemRoot != nil else { toast("The list matches nothing in the sample"); return }
            }
            let hint: String
            switch purpose {
            case .value: hint = "Tap the value you want (a title, a description…)."
            case .list:  hint = "Tap ONE item of the repeating list (a result, an episode…)."
            case .field: hint = "Tap a part of the FIRST item (its title, link, image…)."
            }
            let picker = ResponsePickerViewController(title: purpose == .list ? "Pick the list" : "Pick a value", purpose: hint,
                                                      source: source, itemRoot: itemRoot) { [weak self] pick in
                self?.handle(pick, purpose: purpose)
            }
            navigationController?.pushViewController(picker, animated: true)
        }
    }

    private func handle(_ pick: ResponsePickerViewController.Pick, purpose: PickPurpose) {
        switch pick {
        case .json(let route, let isContainer):
            finish(Extractor(kind: .json, path: jsonPath(route, isContainer: isContainer, purpose: purpose)), route: route, purpose: purpose)
        case .scriptJSON(let scope, let pattern, let route, let isContainer):
            finish(Extractor(kind: .scriptJSON, path: jsonPath(route, isContainer: isContainer, purpose: purpose), scope: scope, pattern: pattern),
                   route: route, purpose: purpose)
        case .regex(let pattern, let group):
            finish(Extractor(kind: .regex, path: pattern, group: group), route: nil, purpose: purpose)
        case .dom(let element, let scope):
            finishDOM(element, scope: scope, purpose: purpose)
        }
    }

    private func jsonPath(_ route: [JSONPathBuilder.Route], isContainer: Bool, purpose: PickPurpose) -> String {
        guard purpose == .list else { return JSONPathBuilder.path(for: route) }
        if isContainer {
            if case .index? = route.last { return JSONPathBuilder.path(for: Array(route.dropLast())) }   // an item → its array
            return JSONPathBuilder.path(for: route)                                                    // the array itself
        }
        return JSONPathBuilder.split(route)?.list ?? JSONPathBuilder.path(for: route)                  // a leaf inside an item
    }

    private func finishDOM(_ el: Element, scope: Element?, purpose: PickPurpose) {
        switch purpose {
        case .list:
            guard let sel = SelectorGenerator.listSelector(for: [el]) else { toast("Couldn't build a list selector"); return }
            finish(Extractor(kind: .css, path: sel.selector, fingerprint: ElementFingerprint(el)), route: nil, purpose: .list,
                   note: "\(sel.matchCount) items match")
        case .value, .field:
            let selector = purpose == .field ? SelectorGenerator.relativeSelector(for: el, within: scope ?? el)
                                             : SelectorGenerator.selector(for: el)
            chooseAttribute(for: el) { [weak self] attr in
                var hint = FieldNaming.suggest(fromKey: SelectorGenerator.stableClasses(el).first ?? el.tagName())
                if attr?.hasSuffix("href") == true { hint = "url" }
                if el.tagName() == "img" { hint = "poster" }
                self?.finish(Extractor(kind: .css, path: selector, attr: attr, fingerprint: ElementFingerprint(el)),
                             route: nil, purpose: purpose, hintName: hint)
            }
        }
    }

    private func chooseAttribute(for el: Element, done: @escaping (String?) -> Void) {
        guard let suggested = SelectorGenerator.suggestedAttr(for: el) else { done(nil); return }
        choose("Read what from <\(el.tagName())>?", options: [
            ("Attribute: \(suggested)", false, { done(suggested) }),
            ("Text", false, { done(nil) }),
            ("Inner HTML", false, { done("html") }),
            ("Other attribute…", false, { [weak self] in self?.prompt("Attribute name", placeholder: "abs:data-src") { done($0.isEmpty ? nil : $0) } })
        ])
    }

    private func finish(_ extractor: Extractor, route: [JSONPathBuilder.Route]?, purpose: PickPurpose,
                        hintName: String? = nil, note: String? = nil) {
        navigationController?.popToViewController(self, animated: true)
        var name = hintName
        if name == nil, case .key(let k)? = route?.last { name = FieldNaming.suggest(fromKey: k) ?? k }

        switch purpose {
        case .list:
            model.setItemsList(step: stepID, list: extractor)
            if let note { toast(note) }
            changed()
        case .value, .field:
            prompt("Name this \(purpose == .field ? "field" : "value")",
                   message: "Catalog: id, name, poster, year · Meta: name, description, genres · Streams: url, quality",
                   text: name ?? "") { [weak self] value in
                guard let self, !value.isEmpty else { return }
                let rule = ValueRule(name: value, from: extractor, required: (value == "id" || value == "url" || value == "name") && purpose == .field ? true : nil)
                if purpose == .field { self.model.setItemField(step: self.stepID, rule: rule) }
                else { self.model.setValue(step: self.stepID, rule: rule) }
                self.changed()
            }
        }
    }

    // MARK: Chain (3.5)

    private func chainSection(_ step: RecipeStep) -> RowSection {
        let others = model.recipe.steps.filter { $0.id != stepID }
        var rows: [Row] = []

        rows.append(Row(title: "Role: \(step.role.title)", symbol: step.role.symbol, onTap: { [weak self] in
            guard let self else { return }
            self.choose("Role", options: StepRole.allCases.map { r in
                (title: r.title, destructive: false, action: { [weak self] in
                    guard let self else { return }
                    self.model.setRole(step: self.stepID, r); self.changed()
                })
            })
        }))
        rows.append(Row(title: "Depends on: \((step.dependsOn ?? []).joined(separator: ", ").nonEmpty ?? "none")",
                        subtitle: "These run first; their values are {{step.name}}", symbol: "arrow.triangle.branch", onTap: { [weak self] in
            guard let self, !others.isEmpty else { return }
            let current = Set(step.dependsOn ?? [])
            self.choose("Toggle dependency", options: others.map { o in
                (title: (current.contains(o.id) ? "✓ " : "") + o.id, destructive: false, action: { [weak self] in
                    guard let self else { return }
                    var next = current
                    if next.contains(o.id) { next.remove(o.id) } else { next.insert(o.id) }
                    self.model.setDependsOn(step: self.stepID, others.map(\.id).filter { next.contains($0) }); self.changed()
                })
            })
        }))

        let fan = step.foreach
        rows.append(Row(title: "For each: \(fan.map { "\($0.sourceStepID).items as \($0.aliasName)" } ?? "off")",
                        subtitle: fan.flatMap { f in f.match.map { "match " + $0.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ", ") } } ?? "Runs once per item of an earlier list",
                        symbol: "repeat", onTap: { [weak self] in
            guard let self else { return }
            var options: [(title: String, destructive: Bool, action: () -> Void)] = others.filter { $0.items != nil }.map { o in
                (title: "Each item of “\(o.id)”", destructive: false, action: { [weak self] in
                    guard let self else { return }
                    self.prompt("Alias for the item", message: "Used as {{alias.field}}", text: fan?.aliasName ?? "item") { alias in
                        var rule = fan ?? ForEachRule(source: "\(o.id).items")
                        rule.source = "\(o.id).items"; rule.alias = alias.isEmpty ? nil : alias
                        self.model.setForEach(step: self.stepID, rule); self.changed()
                    }
                })
            }
            if fan != nil {
                options.append((title: "Only the requested season/episode", destructive: false, action: { [weak self] in
                    guard let self, var rule = fan else { return }
                    rule.match = ["season": "{{season?}}", "episode": "{{episode?}}"]
                    self.model.setForEach(step: self.stepID, rule); self.changed()
                }))
                options.append((title: "Turn off", destructive: true, action: { [weak self] in
                    guard let self else { return }
                    self.model.setForEach(step: self.stepID, nil); self.changed()
                }))
            }
            self.choose("For each", options: options)
        }))
        if fan != nil {
            rows.append(Row(title: previewingForEach ? "Previewing For each…" : "Preview For each",
                            subtitle: "Source items → match filter → Worker cap → the request each item sends",
                            symbol: "eye", onTap: previewingForEach ? nil : { [weak self] in self?.runForEachPreview() }))
            if let p = forEachPreview {
                if let e = p.error {
                    rows.append(Row(title: "Preview failed", subtitle: e, symbol: "exclamationmark.triangle.fill", tint: theme.error))
                } else {
                    rows.append(Row(title: p.headline, subtitle: p.detail, symbol: p.runs > 0 ? "checkmark.circle" : "exclamationmark.triangle",
                                    tint: p.runs > 0 ? nil : theme.error, onTap: { [weak self] in
                        self?.show(text: p.text, title: "For each")
                    }))
                    for (i, r) in p.requests.prefix(6).enumerated() {
                        rows.append(Row(title: r.url, subtitle: "\(p.alias) \(i + 1): \(r.item)", symbol: "arrow.right.circle", mono: true))
                    }
                    if p.requests.count > 6 {
                        rows.append(Row(title: "+ \(p.requests.count - 6) more…", symbol: "ellipsis.circle", onTap: { [weak self] in
                            self?.show(text: p.text, title: "For each")
                        }))
                    }
                }
            }
        }
        return RowSection(header: "CHAIN", rows: rows)
    }

    // MARK: Preview

    private func previewSection(_ step: RecipeStep) -> RowSection {
        var rows: [Row] = [Row(title: running ? "Running…" : "Run “\(step.role.title)” preview", symbol: "play.fill",
                               onTap: running ? nil : { [weak self] in self?.runPreview() })]
        rows.append(Row(title: "Debug this step…", subtitle: "Request, recorded response, extraction results, live check", symbol: "ladybug", disclosure: true, onTap: { [weak self] in
            guard let self else { return }
            self.navigationController?.pushViewController(StepDebugViewController(model: self.model, stepID: self.stepID), animated: true)
        }))
        rows.append(Row(title: "Find in response…", subtitle: "Search the page for text, turn a hit into a rule", symbol: "magnifyingglass", disclosure: true, onTap: { [weak self] in
            guard let self else { return }
            self.navigationController?.pushViewController(ResponseSearchViewController(model: self.model, stepID: self.stepID), animated: true)
        }))
        guard let outcome = model.outcomes[step.role] else { return RowSection(header: "PREVIEW", rows: rows) }

        if let error = outcome.error {
            let d = Diagnosis.describe(error: error)
            rows.append(Row(title: d.title, subtitle: d.hint, symbol: "exclamationmark.triangle.fill", tint: theme.error))
        }
        if let result = outcome.result {
            rows.append(Row(title: "\(result.values.count) value(s) · \(result.items.count) item(s)", symbol: "checkmark.circle", onTap: { [weak self] in
                self?.show(text: Self.json(result), title: "Result")
            }, menu: nil))
            for (i, item) in result.items.prefix(5).enumerated() {
                rows.append(Row(title: item["name"] ?? item["title"] ?? item["url"] ?? item["id"] ?? "item \(i + 1)",
                                subtitle: item.filter { $0.key != "name" }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.prefix(40))" }.joined(separator: "  "),
                                symbol: "doc.text"))
            }
            for t in result.trace {
                var sub = "\(t.method) · \(t.status.map(String.init) ?? "—") · \(t.durationMs) ms · \(t.itemCount) items"
                if !t.warnings.isEmpty { sub += "\n⚠︎ " + t.warnings.joined(separator: "; ") }
                if let e = t.error { sub += "\n✗ \(e)" }
                rows.append(Row(title: t.stepID, subtitle: sub, symbol: t.error == nil ? "arrow.right.circle" : "xmark.octagon", tint: t.error == nil ? nil : theme.error))
            }
        }
        return RowSection(header: "PREVIEW", footer: "Previews run against the recorded responses (offline) unless the recipe was opened from Saved Recipes.", rows: rows)
    }

    private func runForEachPreview() {
        previewingForEach = true
        reload()
        Task { @MainActor in
            forEachPreview = await model.forEachPreview(step: stepID)
            previewingForEach = false
            reload()
        }
    }

    private func runPreview() {
        guard let role = step?.role else { return }
        running = true
        reload()
        Task { @MainActor in
            await model.runPreview(for: role)
            running = false
            reload()
        }
    }

    private static func json(_ r: RoleResult) -> String {
        let obj: [String: Any] = ["values": r.values, "items": r.items]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// After any edit: refresh, then re-run the preview for this step's role.
    private func changed() {
        forEachPreview = nil
        reload()
        guard let role = step?.role else { return }
        Task { @MainActor in
            await model.runPreview(for: role)
            reload()
        }
    }

    // MARK: Header minimizer (5.3)

    private func minimizeHeaders() {
        guard let step else { return }
        let interpreter = RecipeInterpreter(recipe: model.recipe, transport: LiveTransport(seedCookies: model.recipe.seedCookies ?? []))
        let vars = (model.recipe.variables ?? [:]).merging(model.samples) { _, n in n }
        guard let request = try? interpreter.buildRequest(step, vars: vars) else {
            toast("Fill in the sample values first"); return
        }
        minimizing = true
        reload()
        Task { @MainActor in
            let result = await HeaderMinimizer.minimize(request: request, seedCookies: model.recipe.seedCookies ?? [])
            minimizing = false
            reload()
            guard result.baselineWorked else {
                InspectorUI.alert("Baseline failed", "The unmodified request didn't succeed (status \(result.baselineStatus.map(String.init) ?? "—")), so nothing was minimized.", from: self)
                return
            }
            let removable = result.removable
            InspectorUI.alert("Minimized (\(result.requestCount) requests)",
                              removable.isEmpty ? "Every header is needed." : "Not needed: \(removable.joined(separator: ", ")).\nRequired: \(result.required.joined(separator: ", ")).",
                              from: self)
            guard !removable.isEmpty else { return }
            choose("Remove the unneeded headers?", options: [("Remove \(removable.count)", true, { [weak self] in
                guard let self else { return }
                for name in removable {
                    if name == "Cookie" { self.model.removeSeedCookies() }
                    else { self.model.setHeader(step: self.stepID, name: name, value: nil) }
                }
                self.changed()
            })])
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Variable sheet

@MainActor
final class VariableSheetViewController: RowListViewController {
    private let candidates: [VariableCandidate]
    private var enabled: Set<String>
    private let onApply: ([VariableCandidate]) -> Void

    init(candidates: [VariableCandidate], onApply: @escaping ([VariableCandidate]) -> Void) {
        self.candidates = candidates
        self.enabled = Set(candidates.map(\.id))
        self.onApply = onApply
        super.init(nibName: nil, bundle: nil)
        title = "Detected variables"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Apply", image: nil, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.onApply(self.candidates.filter { self.enabled.contains($0.id) })
        }, menu: nil)
    }

    override func buildSections() -> [RowSection] {
        [RowSection(header: "WHAT CHANGED BETWEEN THE TWO RECORDINGS",
                    footer: "Each enabled item becomes a {{variable}} in the request. The first recording's value is kept as the preview sample.",
                    rows: candidates.map { c in
            Row(title: "{{\(c.name)}}", subtitle: "\(c.locationLabel)\n\(c.sampleA)  →  \(c.sampleB)", symbol: "curlybraces",
                toggle: (enabled.contains(c.id), { [weak self] on in
                    if on { self?.enabled.insert(c.id) } else { self?.enabled.remove(c.id) }
                }))
        })]
    }
}

// MARK: - Suggestions (auto-suggest helper)

extension StepEditorViewController {

    fileprivate func adviceSection(_ step: RecipeStep) -> RowSection? {
        var rows: [Row] = []
        let headline = analyzing ? "Analyzing recorded response…" : (advice == nil ? "Suggest rules from the recording" : "Re-analyze")
        rows.append(Row(title: headline, subtitle: "Proposes values, lists, variables and chaining from the recorded response",
                        symbol: "wand.and.stars", onTap: analyzing ? nil : { [weak self] in self?.runAdvice() }))

        guard let advice else {
            return RowSection(header: "SUGGESTIONS", rows: rows)
        }

        for (i, s) in advice.extraction.prefix(5).enumerated() {
            let applied = isApplied(s, in: step)
            let badge = applied ? "✓ " : (i == 0 ? "★ " : "")
            var sub = "[\(s.confidence.rawValue)] " + s.detail
            if !s.warnings.isEmpty { sub += "\n⚠︎ " + s.warnings.joined(separator: "; ") }
            rows.append(Row(title: badge + s.title, subtitle: sub, symbol: s.items != nil ? "list.bullet" : "tag",
                            tint: applied ? theme.secondaryText : nil, onTap: { [weak self] in self?.suggestionMenu(s) }))
        }

        if !advice.variables.isEmpty {
            let names = advice.variables.map { "{{\($0.name)}}" }.joined(separator: ", ")
            let lines = advice.variables.map { variableLine($0) }.joined(separator: "\n")
            rows.append(Row(title: "Variables: " + names, subtitle: lines, symbol: "curlybraces", onTap: { [weak self] in
                guard let self else { return }
                self.model.applyVariables(step: self.stepID, chosen: advice.variables)
                self.toast("Variables added")
                self.changed()
                self.runAdvice(auto: true)
            }))
        }

        for hint in advice.chain {
            rows.append(Row(title: hint.title, subtitle: hint.detail, symbol: "arrow.triangle.branch", onTap: { [weak self] in
                guard let self else { return }
                hint.apply(self.model)
                self.toast("Chain applied")
                self.changed()
                self.runAdvice(auto: true)
            }))
        }

        if advice.isEmpty {
            rows.append(Row(title: "Nothing recognizable", subtitle: "The recorded response has no obvious list or values for this role. Pick them by hand below, or record a page that shows the data.",
                            symbol: "questionmark.circle", tint: theme.secondaryText))
        }
        return RowSection(header: "SUGGESTIONS", footer: "★ best match. Each rule was run against the recorded response, so counts and samples are real.", rows: rows)
    }

    fileprivate func runAdvice(auto: Bool = false) {
        guard !analyzing else { return }
        analyzing = true
        reload()
        Task { @MainActor in
            let result = await model.advice(for: stepID)
            advice = result
            analyzing = false
            reload()
            if !auto && result.isEmpty { toast("Nothing recognizable in the recorded response") }
        }
    }

    fileprivate func suggestionMenu(_ s: ExtractionSuggestion) {
        let options: [(title: String, destructive: Bool, action: () -> Void)] = [
            (title: "Apply", destructive: false, action: { [weak self] in self?.applySuggestion(s) }),
            (title: "Show sample result", destructive: false, action: { [weak self] in
                guard let self else { return }
                self.show(text: self.sampleText(s), title: "Sample")
            })
        ]
        var message = s.detail
        if !s.warnings.isEmpty { message += "\n\n⚠︎ " + s.warnings.joined(separator: "\n⚠︎ ") }
        choose(s.title, message: message, options: options)
    }

    fileprivate func applySuggestion(_ s: ExtractionSuggestion) {
        model.apply(s, to: stepID)
        toast("Applied")
        changed()
    }

    fileprivate func isApplied(_ s: ExtractionSuggestion, in step: RecipeStep) -> Bool {
        if let items = s.items, items != step.items { return false }
        if !s.values.isEmpty {
            let current = step.values ?? []
            if !s.values.allSatisfy({ current.contains($0) }) { return false }
        }
        return s.items != nil || !s.values.isEmpty
    }

    fileprivate func variableLine(_ c: VariableCandidate) -> String {
        c.sampleA == c.sampleB ? "\(c.locationLabel): \(c.sampleA)" : "\(c.locationLabel): \(c.sampleA)  →  \(c.sampleB)"
    }

    fileprivate func sampleText(_ s: ExtractionSuggestion) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: s.sample, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
