//
//  ResponseSearchViewController.swift
//  Grim
//
//  Created by rs on 25/10/2026.
//


//
//  ResponseSearchViewController.swift
//  Addon Playground — "Find in response" (search bar screen)
//
//  Type text you can SEE on the page (an episode title, "Episode 5", a link piece). Every place it lives in the
//  recorded response is listed; tap a hit to make it a rule:
//    HTML   element (or any ancestor) as the repeating list item · a value · a field of the list item · copy selector
//    JSON   the array it sits in as the list · a value · a field of the list item · copy path
//

import UIKit
import SwiftSoup

@MainActor
final class ResponseSearchViewController: RowListViewController, UISearchResultsUpdating {

    private struct Hit {
        var title: String
        var subtitle: String
        var element: Element?
        var attr: String?
        var route: [JSONPathBuilder.Route]?
    }

    private let model: RecipeEditorModel
    private let stepID: String
    private var source: RecipeEditorModel.PickerSource?
    private var useRendered = false
    private var query = ""
    private var hits: [Hit] = []
    private var scriptHits = 0
    private var totalHits = 0
    private var htmlDoc: Document?
    private var jsonRoot: Any?
    private var loading = true

    init(model: RecipeEditorModel, stepID: String) {
        self.model = model
        self.stepID = stepID
        super.init(nibName: nil, bundle: nil)
        title = "Find in response"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        search.searchBar.placeholder = "Text, number or URL piece"
        search.searchBar.autocapitalizationType = .none
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true

        Task { @MainActor in
            source = await model.pickerSource(for: stepID)
            parse()
            loading = false
            updateRenderedButton()
            reload()
        }
    }

    private func updateRenderedButton() {
        guard let source, source.rendered != nil, !source.isJSON else { return }
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: useRendered ? "Source" : "Rendered", image: nil,
                                                            primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.useRendered.toggle()
            self.parse()
            self.updateRenderedButton()
            self.search()
        }, menu: nil)
    }

    private func parse() {
        htmlDoc = nil
        jsonRoot = nil
        guard let source else { return }
        if source.isJSON {
            jsonRoot = JSONParse.parse(source.body)
        } else {
            let text = useRendered ? (source.rendered ?? source.body) : source.body
            htmlDoc = try? SwiftSoup.parse(text, source.url.absoluteString)
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        search()
    }

    // MARK: Search

    private func search() {
        hits = []
        scriptHits = 0
        totalHits = 0
        defer { reload() }
        guard query.count >= 2 else { return }
        let q = query.lowercased()
        let limit = 60

        if let root = jsonRoot {
            func walk(_ node: Any, _ route: [JSONPathBuilder.Route], _ key: String) {
                guard hits.count < limit else { totalHits += 1; return }
                if let d = node as? [String: Any] {
                    for k in d.keys.sorted() { if let v = d[k] { walk(v, route + [.key(k)], k) } }
                } else if let a = node as? [Any] {
                    for (i, v) in a.prefix(300).enumerated() { walk(v, route + [.index(i)], key) }
                } else if let s = JSONValue.string(node), s.lowercased().contains(q) || key.lowercased().contains(q) {
                    totalHits += 1
                    hits.append(Hit(title: JSONPathBuilder.path(for: route), subtitle: String(s.prefix(100)), element: nil, attr: nil, route: route))
                }
            }
            walk(root, [], "")
            return
        }

        guard let doc = htmlDoc, let all = try? doc.select("body *").array() else { return }
        for el in all {
            let tag = el.tagName()
            if tag == "script" || tag == "style" {
                let data = (try? el.data()) ?? ""
                if data.lowercased().contains(q) { scriptHits += 1 }
                continue
            }
            let own = el.ownText().trimmingCharacters(in: .whitespacesAndNewlines)
            var matchedAttr: String?
            var matched = false
            if own.lowercased().contains(q) {
                matched = true
            } else if let attrs = el.getAttributes()?.asList() {
                for a in attrs where !["class", "style"].contains(a.getKey().lowercased()) && a.getValue().lowercased().contains(q) {
                    matched = true
                    matchedAttr = a.getKey()
                    break
                }
            }
            guard matched else { continue }
            totalHits += 1
            if hits.count >= limit { continue }

            var name = tag
            let id = el.id()
            if !id.isEmpty { name += "#\(id)" }
            for c in SelectorGenerator.stableClasses(el).prefix(2) { name += ".\(c)" }
            var sub: String
            if let a = matchedAttr {
                sub = "@\(a) = " + String(((try? el.attr(a)) ?? "").prefix(90))
            } else {
                sub = String(own.prefix(100))
            }
            if let parent = el.parent() {
                var p = parent.tagName()
                for c in SelectorGenerator.stableClasses(parent).prefix(1) { p += ".\(c)" }
                sub += "\nin \(p)"
            }
            hits.append(Hit(title: name, subtitle: sub, element: el, attr: matchedAttr, route: nil))
        }
    }

    // MARK: Sections

    override func buildSections() -> [RowSection] {
        if loading { return [RowSection(rows: [Row(title: "Loading…", symbol: "hourglass")])] }
        guard source != nil else {
            return [RowSection(footer: "No sample response for this step.", rows: [])]
        }
        if query.count < 2 {
            return [RowSection(footer: "Type text you can see on the page (an episode title, “Episode 5”, a link piece, a number). Hits show where it lives and let you turn it into a rule.", rows: [])]
        }
        var rows: [Row] = hits.map { hit in
            Row(title: hit.title, subtitle: hit.subtitle, symbol: hit.element != nil ? "chevron.left.forwardslash.chevron.right" : "curlybraces",
                mono: true, disclosure: true, onTap: { [weak self] in self?.actions(for: hit) })
        }
        if rows.isEmpty { rows.append(Row(title: "No hits in this view", symbol: "questionmark.circle", tint: theme.secondaryText)) }
        var footer = "\(totalHits) hit(s)" + (totalHits > hits.count ? ", first \(hits.count) shown" : "") + "."
        if scriptHits > 0 {
            footer += " Also found inside \(scriptHits) <script> block(s): the data is JSON in the page: use “Pick the list” ▸ Scripts."
        }
        if hits.isEmpty, htmlDoc != nil, source?.rendered != nil, !useRendered {
            footer += " Try “Rendered”: the text may be built by JavaScript."
        }
        return [RowSection(header: "HITS", footer: footer, rows: rows)]
    }

    // MARK: Actions

    private func actions(for hit: Hit) {
        var options: [(title: String, destructive: Bool, action: () -> Void)] = []
        if let el = hit.element {
            var current: Element? = el
            var level = 0
            while let e = current, level < 4, e.tagName() != "body", !(e is Document) {
                let label = level == 0 ? "this element" : (level == 1 ? "its parent" : "ancestor \(level)")
                let similar = SelectorGenerator.listSelector(for: [e])?.matchCount ?? 0
                options.append((title: "List item = \(label) <\(e.tagName())> · \(similar) similar", destructive: false, action: { [weak self] in
                    self?.setList(e)
                }))
                current = e.parent()
                level += 1
            }
            options.append((title: "Add as value…", destructive: false, action: { [weak self] in self?.addValue(el, attr: hit.attr) }))
            options.append((title: "Add as field of the list item…", destructive: false, action: { [weak self] in self?.addField(el, attr: hit.attr) }))
            options.append((title: "Copy selector", destructive: false, action: {
                UIPasteboard.general.string = SelectorGenerator.selector(for: el)
            }))
        } else if let route = hit.route {
            if let split = JSONPathBuilder.split(route) {
                options.append((title: "List = \(split.list)", destructive: false, action: { [weak self] in
                    guard let self else { return }
                    self.model.setItemsList(step: self.stepID, list: Extractor(kind: .json, path: split.list))
                    self.finishEdit("List set")
                }))
                options.append((title: "Add as field (\(split.field))…", destructive: false, action: { [weak self] in
                    var hint: String?
                    if case .key(let k)? = route.last { hint = FieldNaming.suggest(fromKey: k) ?? k }
                    self?.askName(for: hint) { n in
                        guard let self else { return }
                        self.model.setItemField(step: self.stepID, rule: ValueRule(name: n, from: Extractor(kind: .json, path: split.field)))
                        self.finishEdit("Field added")
                    }
                }))
            }
            options.append((title: "Add as value…", destructive: false, action: { [weak self] in
                self?.askName(for: nil) { n in
                    guard let self else { return }
                    self.model.setValue(step: self.stepID, rule: ValueRule(name: n, from: Extractor(kind: .json, path: JSONPathBuilder.path(for: route))))
                    self.finishEdit("Value added")
                }
            }))
            options.append((title: "Copy path", destructive: false, action: { UIPasteboard.general.string = JSONPathBuilder.path(for: route) }))
        }
        choose("Use this hit", message: hit.subtitle, options: options)
    }

    private func setList(_ el: Element) {
        guard let sel = SelectorGenerator.listSelector(for: [el]) else { toast("Couldn't build a list selector"); return }
        model.setItemsList(step: stepID, list: Extractor(kind: .css, path: sel.selector, fingerprint: ElementFingerprint(el)))
        finishEdit("List: \(sel.selector) · \(sel.matchCount) match(es)")
    }

    private func addValue(_ el: Element, attr: String?) {
        let selector = SelectorGenerator.selector(for: el)
        let attribute = attr ?? (el.tagName() == "a" || el.tagName() == "img" ? SelectorGenerator.suggestedAttr(for: el) : nil)
        let hint = el.tagName() == "img" ? "poster" : (el.tagName() == "a" ? "url" : nil)
        askName(for: hint) { [weak self] n in
            guard let self else { return }
            let rule = ValueRule(name: n, from: Extractor(kind: .css, path: selector, attr: attribute, fingerprint: ElementFingerprint(el)))
            self.model.setValue(step: self.stepID, rule: rule)
            self.finishEdit("Value added")
        }
    }

    private func addField(_ el: Element, attr: String?) {
        guard let list = model.step(stepID)?.items?.list, let source else { toast("Set the list first"); return }
        let text = useRendered ? (source.rendered ?? source.body) : source.body
        let doc = ResponseDoc(ResolvedResponse(status: 200, url: source.url, headers: [:], body: Data(text.utf8)))
        guard let nodes = try? Extraction.listNodes(list, doc: doc) else { toast("The list matches nothing"); return }
        var holder: Element?
        for node in nodes {
            guard case .element(let item, _) = node else { continue }
            var cur: Element? = el
            while let c = cur { if c === item { holder = item; break }; cur = c.parent() }
            if holder != nil { break }
        }
        guard let item = holder else { toast("That hit is not inside a list item"); return }
        let relative = SelectorGenerator.relativeSelector(for: el, within: item)
        let attribute = attr ?? (el.tagName() == "a" || el.tagName() == "img" ? SelectorGenerator.suggestedAttr(for: el) : nil)
        let hint = el.tagName() == "img" ? "poster" : (el.tagName() == "a" ? "url" : nil)
        askName(for: hint) { [weak self] n in
            guard let self else { return }
            let rule = ValueRule(name: n, from: Extractor(kind: .css, path: relative, attr: attribute, fingerprint: ElementFingerprint(el)),
                                 required: (n == "id" || n == "url" || n == "name") ? true : nil)
            self.model.setItemField(step: self.stepID, rule: rule)
            self.finishEdit("Field added")
        }
    }

    private func askName(for suggestion: String?, _ done: @escaping (String) -> Void) {
        prompt("Name it", message: "Catalog: id, name, poster, year · Meta: name, description, genres · Episodes: title, episode, season, url, id · Streams: url, quality",
               text: suggestion ?? "") { value in
            guard !value.isEmpty else { return }
            done(value)
        }
    }

    private func finishEdit(_ message: String) {
        toast(message)
        guard let role = model.step(stepID)?.role else { return }
        Task { @MainActor in await model.runPreview(for: role) }
    }
}