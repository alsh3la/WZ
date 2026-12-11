//
//  StremioRules.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  StremioRulesEditor.swift
//  Addon Playground — edit the recipe's rules from inside the Stremio preview
//
//  Opened from the preview's ⋯ menu (board) or the sliders button (details / streams). Lists the recipe's
//  settings and, per step, the request URL, the list selector, every item field and value rule. Tapping a
//  row edits it; the preview reloads when the sheet closes, so a fix is one tap + one look.
//
//  Editing a Worker source isn't possible (its rules live in the generated worker.js): switch to the recipe
//  source, fix the rule, then export the Worker again.
//

import UIKit

@MainActor
enum StremioRules {

    /// Presents the editor for `source`. `roles` decides which steps are listed first. `onChange` runs after
    /// the sheet closes, only if something was edited.
    static func present(from vc: UIViewController, source: StremioPreviewSource, roles: [StepRole], onChange: @escaping () -> Void) {
        guard let recipeSource = source as? RecipeSource else {
            InspectorUI.alert("Rules live in the recipe",
                              "This source is a generated Worker: its rules are baked into worker.js. Switch to the recipe source (⋯ menu), edit the rule there, then export the Worker again.",
                              from: vc)
            return
        }
        let editor = StremioRulesViewController(source: recipeSource, roles: roles, onChange: onChange)
        let nav = UINavigationController(rootViewController: editor)
        nav.presentationController?.delegate = editor
        vc.present(nav, animated: true)
    }

    /// Roles worth showing first for a screen.
    static let boardRoles: [StepRole] = [.catalog, .search]
    static let detailRoles: [StepRole] = [.meta]
    static let streamRoles: [StepRole] = [.streams]
}

@MainActor
final class StremioRulesViewController: UITableViewController, UIAdaptivePresentationControllerDelegate {

    private struct Row {
        var title: String
        var detail: String
        var tap: () -> Void
    }
    private struct Block {
        var title: String
        var footer: String?
        var rows: [Row]
    }

    private let source: RecipeSource
    private let roles: [StepRole]
    private let onChange: () -> Void
    private let original: Recipe
    private let theme = InspectorTheme.current
    private var blocks: [Block] = []
    private var changed = false
    private var finished = false

    init(source: RecipeSource, roles: [StepRole], onChange: @escaping () -> Void) {
        self.source = source
        self.roles = roles
        self.onChange = onChange
        self.original = source.recipe
        super.init(style: .insetGrouped)
        title = "Rules"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true) { self?.finish() }
        })
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Reset", primaryAction: UIAction { [weak self] _ in self?.confirmReset() })
        rebuild()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish() }

    private func finish() {
        guard !finished else { return }
        finished = true
        blocks = []          // row closures capture self: break the cycle
        if changed { onChange() }
    }

    // MARK: Editing plumbing

    private func mutate(_ change: (inout Recipe) -> Void) {
        var r = source.recipe
        change(&r)
        source.apply(r)
        changed = true
        rebuild()
    }

    private func mutateStep(_ id: String, _ change: @escaping (inout RecipeStep) -> Void) {
        mutate { r in
            if let i = r.steps.firstIndex(where: { $0.id == id }) { change(&r.steps[i]) }
        }
    }

    private func confirmReset() {
        let sheet = UIAlertController(title: "Undo every change made in this session?", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Reset rules", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.source.apply(self.original)
            self.changed = true
            self.rebuild()
        })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.barButtonItem = navigationItem.leftBarButtonItem
        present(sheet, animated: true)
    }

    // MARK: Model → rows

    private func summary(_ e: Extractor) -> String {
        var parts = ["\(e.kind.rawValue) · " + (e.path.isEmpty ? "(item itself)" : e.path)]
        if let a = e.attr, !a.isEmpty { parts.append("@" + a) }
        if let g = e.group { parts.append("group \(g)") }
        if let f = e.filters, !f.isEmpty { parts.append(f.joined(separator: " | ")) }
        return parts.joined(separator: "  ")
    }

    private func rebuild() {
        let recipe = source.recipe
        var out: [Block] = []

        out.append(Block(title: "Recipe", footer: "User-Agent, language and web-view loading matter most when a site answers 403 / a Cloudflare challenge.", rows: [
            textRow("Content type", recipe.contentType, hint: "movie · series") { v in self.mutate { $0.contentType = v.isEmpty ? "movie" : v } },
            textRow("Base URL", recipe.baseURL ?? "—", hint: "https://example.com", current: recipe.baseURL) { v in self.mutate { $0.baseURL = v.isEmpty ? nil : v } },
            textRow("User-Agent", recipe.userAgent ?? "—", hint: "Mozilla/5.0 …", current: recipe.userAgent) { v in self.mutate { $0.userAgent = v.isEmpty ? nil : v } },
            textRow("Accept-Language", recipe.acceptLanguage ?? "—", hint: "en-GB", current: recipe.acceptLanguage) { v in self.mutate { $0.acceptLanguage = v.isEmpty ? nil : v } },
            textRow("Page size", recipe.pageSize.map(String.init) ?? "20 (default)", hint: "20", current: recipe.pageSize.map(String.init)) { v in self.mutate { $0.pageSize = Int(v) } },
            textRow("Allowed hosts", (recipe.allowedHosts ?? []).isEmpty ? "any" : recipe.allowedHosts!.joined(separator: ", "),
                    hint: "example.com, cdn.example.com", current: recipe.allowedHosts?.joined(separator: ", ")) { v in
                let hosts = v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                self.mutate { $0.allowedHosts = hosts.isEmpty ? nil : hosts }
            }
        ]))

        // Steps for the current screen first, then the rest in recipe order.
        let steps = recipe.steps.filter { roles.contains($0.role) } + recipe.steps.filter { !roles.contains($0.role) }
        for step in steps {
            out.append(Block(title: "\(step.role) · \(step.title ?? step.id)", footer: nil, rows: rows(for: step)))
        }
        blocks = out
        tableView.reloadData()
    }

    private func rows(for step: RecipeStep) -> [Row] {
        let id = step.id
        var rows: [Row] = []

        rows.append(textRow("Request URL", step.request.url, hint: "https://example.com/page/{{page}}/", current: step.request.url) { v in
            self.mutateStep(id) { if !v.isEmpty { $0.request.url = v } }
        })
        rows.append(Row(title: "Load via web view", detail: (step.request.viaWebView ?? false) ? "On" : "Off") { [weak self] in
            self?.mutateStep(id) { $0.request.viaWebView = (($0.request.viaWebView ?? false) ? nil : true) }
        })
        rows.append(textRow("Accepted statuses", step.expectStatus?.map(String.init).joined(separator: ", ") ?? "200–399 (default)",
                            hint: "200, 403", current: step.expectStatus?.map(String.init).joined(separator: ", ")) { v in
            let codes = v.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            self.mutateStep(id) { $0.expectStatus = codes.isEmpty ? nil : codes }
        })

        if let items = step.items {
            rows.append(Row(title: "List", detail: summary(items.list)) { [weak self] in
                self?.editExtractor(items.list, title: "List selector") { new in
                    self?.mutateStep(id) { $0.items?.list = new }
                }
            })
            rows.append(textRow("Item limit", items.limit.map(String.init) ?? "none", hint: "30", current: items.limit.map(String.init)) { v in
                self.mutateStep(id) { $0.items?.limit = Int(v) }
            })
            rows.append(textRow("Unique by", items.unique ?? "—", hint: "url", current: items.unique) { v in
                self.mutateStep(id) { $0.items?.unique = v.isEmpty ? nil : v }
            })
            for field in items.fields {
                rows.append(Row(title: "Field · \(field.name)" + (field.isRequired ? " *" : ""), detail: summary(field.from)) { [weak self] in
                    self?.editRule(field, title: "Field “\(field.name)”") { new in
                        self?.mutateStep(id) { s in
                            if let i = s.items?.fields.firstIndex(where: { $0.name == field.name }) { s.items?.fields[i] = new }
                        }
                    }
                })
            }
        }
        for value in step.values ?? [] {
            rows.append(Row(title: "Value · \(value.name)" + (value.isRequired ? " *" : ""), detail: summary(value.from)) { [weak self] in
                self?.editRule(value, title: "Value “\(value.name)”") { new in
                    self?.mutateStep(id) { s in
                        if let i = s.values?.firstIndex(where: { $0.name == value.name }) { s.values?[i] = new }
                    }
                }
            })
        }
        return rows
    }

    // MARK: Row builders

    private func textRow(_ title: String, _ detail: String, hint: String, current: String? = nil, save: @escaping (String) -> Void) -> Row {
        Row(title: title, detail: detail) { [weak self] in
            self?.promptText(title: title, placeholder: hint, current: current ?? (detail == "—" ? "" : detail), save: save)
        }
    }

    private func promptText(title: String, placeholder: String, current: String, save: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: "Leave empty to clear.", preferredStyle: .alert)
        alert.addTextField { f in
            f.text = current
            f.placeholder = placeholder
            f.autocapitalizationType = .none
            f.autocorrectionType = .no
            f.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak alert] _ in
            save(alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        })
        present(alert, animated: true)
    }

    // MARK: Extractor editing

    /// A named rule: extractor plus the “required” flag (and the join separator for values).
    private func editRule(_ rule: ValueRule, title: String, save: @escaping (ValueRule) -> Void) {
        editExtractor(rule.from, title: title, extras: [
            UIAlertAction(title: rule.isRequired ? "Make optional" : "Make required", style: .default) { _ in
                var r = rule
                r.required = rule.isRequired ? nil : true
                save(r)
            }
        ]) { new in
            var r = rule
            r.from = new
            save(r)
        }
    }

    private func editExtractor(_ e: Extractor, title: String, extras: [UIAlertAction] = [], save: @escaping (Extractor) -> Void) {
        let alert = UIAlertController(title: title,
                                      message: "Type: \(e.kind.rawValue)\nCSS selector / JSONPath / regex / header name / template",
                                      preferredStyle: .alert)
        func field(_ text: String?, _ placeholder: String) {
            alert.addTextField { f in
                f.text = text
                f.placeholder = placeholder
                f.autocapitalizationType = .none
                f.autocorrectionType = .no
                f.clearButtonMode = .whileEditing
            }
        }
        field(e.path, "path")
        field(e.attr, "attribute — text · abs:href · src · content …")
        field(e.filters?.joined(separator: " | "), "filters — trim | absurl | regex:(\\d+)")
        if e.kind == .regex { field(e.group.map(String.init), "capture group") }

        /// Reads the form back into an extractor (the original's other properties are kept).
        func result() -> Extractor {
            let t = alert.textFields?.map { $0.text ?? "" } ?? []
            var new = e
            let path = t.indices.contains(0) ? t[0].trimmingCharacters(in: .whitespacesAndNewlines) : e.path
            // A stale fingerprint would let self-healing quietly restore the OLD element.
            if path != e.path { new.fingerprint = nil }
            new.path = path
            let attr = t.indices.contains(1) ? t[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            new.attr = attr.isEmpty ? nil : attr
            let filters = (t.indices.contains(2) ? t[2] : "").components(separatedBy: " | ")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            new.filters = filters.isEmpty ? nil : filters
            if e.kind == .regex { new.group = t.indices.contains(3) ? Int(t[3].trimmingCharacters(in: .whitespaces)) : nil }
            return new
        }

        alert.addAction(UIAlertAction(title: "Save", style: .default) { _ in save(result()) })
        alert.addAction(UIAlertAction(title: "Change type…", style: .default) { [weak self] _ in
            self?.pickKind(current: result(), title: title, extras: extras, save: save)
        })
        for extra in extras { alert.addAction(extra) }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    private func pickKind(current: Extractor, title: String, extras: [UIAlertAction], save: @escaping (Extractor) -> Void) {
        let sheet = UIAlertController(title: "Extractor type", message: "css = HTML selector · json = JSONPath · scriptJSON = JSON inside a <script> · regex · header · template", preferredStyle: .actionSheet)
        let kinds: [ExtractorKind] = [.css, .json, .scriptJSON, .regex, .header, .template]
        for kind in kinds {
            sheet.addAction(UIAlertAction(title: kind.rawValue + (kind == current.kind ? "  ✓" : ""), style: .default) { [weak self] _ in
                var e = current
                e.kind = kind
                if kind != .css { e.fingerprint = nil }
                self?.editExtractor(e, title: title, extras: extras, save: save)
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            self?.editExtractor(current, title: title, extras: extras, save: save)
        })
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        present(sheet, animated: true)
    }

    // MARK: Table

    override func numberOfSections(in tableView: UITableView) -> Int { blocks.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { blocks[section].rows.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { blocks[section].title }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { blocks[section].footer }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = blocks[indexPath.section].rows[indexPath.row]
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = theme.raised
        var c = UIListContentConfiguration.subtitleCell()
        c.text = row.title
        c.textProperties.color = theme.text
        c.secondaryText = row.detail
        c.secondaryTextProperties.color = theme.secondaryText
        c.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        c.secondaryTextProperties.numberOfLines = 3
        cell.contentConfiguration = c
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        blocks[indexPath.section].rows[indexPath.row].tap()
    }
}