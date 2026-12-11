//
//  EpisodeDebugViewController.swift
//  Grim
//
//  Created by rs on 25/10/2026.
//


//
//  EpisodeDebugViewController.swift
//  Addon Playground — manual debug for a step's list (episodes first)
//
//  Opened from the step editor ▸ LIST ▸ "Debug episode list…".
//    • shows every element the list selector matched, grouped by the block (parent) it sits in
//      → tap a block to scope the list to it (kills "other titles' cards mixed into the episodes")
//    • flags duplicate S/E numbers, unnumbered items, items whose URL shape differs from the rest
//    • keep-rules (`only`): URL / title must (not) match, episode-looking URLs only
//    • numbering: episode / season number from element text or from the link URL, or by position
//    • reverse order, edit the list selector by hand
//    • test against ANOTHER title's page (live) to see whether the rules hold for every title
//

import UIKit
import SwiftSoup

@MainActor
final class EpisodeDebugViewController: RowListViewController, UISearchResultsUpdating {

    private struct ParentGroup {
        var parent: Element
        var elements: [Element]
    }

    private struct Snapshot {
        var matched = 0
        var raw: [[String: String]] = []
        var kept: [[String: String]] = []
        var groups: [ParentGroup] = []
        var texts: [String] = []
        var hrefs: [String] = []
        var htmlSamples: [String] = []
        /// The page's own title (og:title / h1 / title): tells this title's block from other titles' blocks.
        var pageTitle = ""
        var error: String?
    }

    private struct Diag {
        var warnings: [String] = []
        var flags: [Int: String] = [:]
    }

    private let model: RecipeEditorModel
    private let stepID: String
    private var source: RecipeEditorModel.PickerSource?
    private var customURL: String?
    private var snapshot = Snapshot()
    private var busy = true
    private var query = ""

    init(model: RecipeEditorModel, stepID: String) {
        self.model = model
        self.stepID = stepID
        super.init(nibName: nil, bundle: nil)
        title = "Debug list"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .refresh, primaryAction: UIAction { [weak self] _ in
            self?.refresh()
        })
        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        search.searchBar.placeholder = "Filter items (title, URL, number)"
        search.searchBar.autocapitalizationType = .none
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
        refresh()
    }

    func updateSearchResults(for searchController: UISearchController) {
        query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        reload()
    }

    // MARK: Loading / analysis

    private func refresh(reloadSource: Bool = true) {
        busy = true
        reload()
        Task { @MainActor in
            if reloadSource { await loadSource() }
            analyze()
            busy = false
            reload()
        }
    }

    private func loadSource() async {
        if let customURL {
            source = await fetch(customURL)
        } else {
            source = await model.pickerSource(for: stepID)
        }
    }

    private func fetch(_ urlText: String) async -> RecipeEditorModel.PickerSource? {
        guard let url = URL(string: urlText) else { return nil }
        let recipe = model.recipe
        var headers: [String: String] = [:]
        if let ua = recipe.userAgent { headers["User-Agent"] = ua }
        if let lang = recipe.acceptLanguage { headers["Accept-Language"] = lang }
        if let base = recipe.baseURL { headers["Referer"] = base }
        let request = ResolvedRequest(method: "GET", url: url, headers: headers, body: nil, timeout: 25)
        guard let response = try? await LiveTransport(seedCookies: recipe.seedCookies ?? []).send(request) else { return nil }
        let text = response.text
        return RecipeEditorModel.PickerSource(body: text, rendered: nil, url: response.url,
                                              isJSON: RecipeEditorModel.looksLikeJSON(text))
    }

    private func analyze() {
        var snap = Snapshot()
        defer { snapshot = snap }
        guard let step = model.step(stepID), let rule = step.items else { return }
        guard let source else {
            snap.error = customURL == nil ? "No sample response for this step." : "Couldn't load that page."
            return
        }
        let text = (step.request.viaWebView == true ? source.rendered : nil) ?? source.body
        let doc = ResponseDoc(ResolvedResponse(status: 200, url: source.url, headers: [:], body: Data(text.utf8)))
        snap.pageTitle = Self.pageTitle(of: text, url: source.url)
        do {
            let nodes = try Extraction.listNodes(rule.list, doc: doc)
            snap.matched = nodes.count

            var order: [ObjectIdentifier] = []
            var byParent: [ObjectIdentifier: ParentGroup] = [:]
            for node in nodes {
                guard case .element(let el, _) = node, let parent = el.parent() else { continue }
                let key = ObjectIdentifier(parent)
                if byParent[key] == nil {
                    byParent[key] = ParentGroup(parent: parent, elements: [])
                    order.append(key)
                }
                byParent[key]?.elements.append(el)
            }
            snap.groups = order.compactMap { byParent[$0] }.sorted { $0.elements.count > $1.elements.count }

            for node in nodes.prefix(60) {
                guard case .element(let el, _) = node else { continue }
                snap.texts.append(((try? el.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
                let link: Element? = el.tagName() == "a" ? el : (try? el.select("a[href]").array())?.first
                snap.hrefs.append(link.flatMap { try? $0.absUrl("href") } ?? "")
            }
            for node in nodes.prefix(4) {
                guard case .element(let el, _) = node else { continue }
                let parent = el.parent().map { describe($0) } ?? "—"
                snap.htmlSamples.append("in \(parent)\n" + String(((try? el.outerHtml()) ?? "").prefix(700)))
            }

            var bare = rule
            bare.only = nil
            bare.reverse = nil
            bare.unique = nil
            bare.limit = nil
            snap.raw = try Extraction.items(bare, response: doc).items
            snap.kept = try Extraction.items(rule, response: doc).items
        } catch {
            snap.error = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    // MARK: Diagnostics

    private func describe(_ el: Element) -> String {
        func one(_ e: Element) -> String {
            var s = e.tagName()
            let id = e.id()
            if !id.isEmpty { s += "#\(id)" }
            for c in SelectorGenerator.stableClasses(e).prefix(2) { s += ".\(c)" }
            return s
        }
        var parts = [one(el)]
        var current = el.parent()
        var depth = 0
        while let p = current, depth < 2, p.tagName() != "body", !(p is Document) {
            parts.insert(one(p), at: 0)
            current = p.parent()
            depth += 1
        }
        return parts.joined(separator: " > ")
    }

    private func label(_ item: [String: String], _ index: Int) -> String {
        "S\(item["season"] ?? "1")E\(item["episode"] ?? "#\(index + 1)")"
    }

    private func shape(_ item: [String: String]) -> String? {
        guard let raw = item["url"] ?? item["id"], let url = URL(string: raw), let host = url.host else { return nil }
        return host + "/" + String(url.pathComponents.filter { $0 != "/" }.count)
    }

    private func diagnose() -> Diag {
        var d = Diag()
        if let e = snapshot.error { d.warnings.append(e); return d }
        if snapshot.matched == 0 {
            d.warnings.append("The list selector matches nothing on this page.")
            return d
        }
        let kept = snapshot.kept
        if snapshot.groups.count > 1 {
            d.warnings.append("Matches sit in \(snapshot.groups.count) different blocks of the page: other titles / sidebars can leak in. Pick the right block under CONTAINERS.")
        }

        var seen: [String: Int] = [:]
        for (i, it) in kept.enumerated() { seen[label(it, i), default: 0] += 1 }
        var dupes = 0
        for (i, it) in kept.enumerated() where (seen[label(it, i)] ?? 0) > 1 {
            d.flags[i] = "duplicate \(label(it, i))"
            dupes += 1
        }
        if dupes > 0 {
            d.warnings.append("\(dupes) item(s) share a season/episode with another one (several seasons without a season value, or two blocks mixed). Stremio shows them as conflicts.")
        }

        let unnumbered = kept.filter { $0["episode"] == nil }.count
        if unnumbered > 0 {
            d.warnings.append("\(unnumbered) item(s) have no episode number: they are numbered by position, so the order must be right (use Reverse if the site lists newest first).")
        }

        var shapes: [String: Int] = [:]
        for it in kept { if let s = shape(it) { shapes[s, default: 0] += 1 } }
        if let modal = shapes.max(by: { $0.value < $1.value }), modal.value * 2 >= kept.count {
            var odd = 0
            for (i, it) in kept.enumerated() {
                guard let s = shape(it), s != modal.key else { continue }
                let prev = d.flags[i].map { $0 + ", " } ?? ""
                d.flags[i] = prev + "different URL shape"
                odd += 1
            }
            if odd > 0 {
                d.warnings.append("\(odd) item(s) link to another host / path depth than the other \(modal.value) (\(modal.key)): probably not episodes of this title.")
            }
        }
        return d
    }

    // MARK: Sections

    override func buildSections() -> [RowSection] {
        guard let step = model.step(stepID), let rule = step.items else {
            return [RowSection(footer: "This step has no list rule yet.", rows: [])]
        }
        var sections: [RowSection] = []
        let diag = busy ? Diag() : diagnose()

        // Summary
        var summary: [Row] = []
        if busy {
            summary.append(Row(title: "Analyzing…", symbol: "hourglass"))
        } else {
            let removed = max(0, snapshot.raw.count - snapshot.kept.count)
            var sub = "list  \(rule.list.path)"
            if removed > 0 { sub += "\n\(removed) filtered out by keep-rules" }
            summary.append(Row(title: "\(snapshot.kept.count) kept · \(snapshot.matched) element(s) matched",
                               subtitle: sub, symbol: "list.number", mono: true))
            for w in diag.warnings {
                summary.append(Row(title: w, symbol: "exclamationmark.triangle.fill", tint: theme.error))
            }
            summary.append(Row(title: "Auto-fix this list", subtitle: autoFixHint(), symbol: "wand.and.stars",
                               disclosure: true, onTap: { [weak self] in self?.autoFix() }))
        }
        let sourceTitle: String
        if let customURL {
            sourceTitle = "Testing: \(URL(string: customURL)?.path ?? customURL)"
        } else if let u = source?.url {
            sourceTitle = "Recorded page: \(u.path.isEmpty ? "/" : u.path)"
        } else {
            sourceTitle = "No sample page"
        }
        summary.append(Row(title: sourceTitle, subtitle: "Tap to test the rules on another title's page", symbol: "doc.text.magnifyingglass",
                           disclosure: true, onTap: { [weak self] in self?.chooseSource() }))
        sections.append(RowSection(header: "SUMMARY", rows: summary))

        guard !busy else { return sections }

        // Containers
        if !snapshot.groups.isEmpty {
            var rows: [Row] = []
            for g in snapshot.groups.prefix(8) {
                let first = (try? g.elements[0].text()) ?? ""
                rows.append(Row(title: "\(g.elements.count) × \(describe(g.parent))",
                                subtitle: String(first.trimmingCharacters(in: .whitespacesAndNewlines).prefix(70)),
                                symbol: "square.stack.3d.up", mono: true, disclosure: true,
                                onTap: { [weak self] in self?.scope(to: g) }))
            }
            rows.append(Row(title: "Inspect matched HTML", subtitle: "First 4 matched elements and where they sit", symbol: "chevron.left.forwardslash.chevron.right",
                            disclosure: true, onTap: { [weak self] in
                guard let self else { return }
                self.show(text: self.snapshot.htmlSamples.joined(separator: "\n\n———\n\n"), title: "Matched elements")
            }))
            sections.append(RowSection(header: "CONTAINERS",
                                       footer: "Tap the block that holds THIS title's episodes: the list selector is rebuilt inside it.",
                                       rows: rows))
        }

        // Items
        var itemRows: [Row] = []
        let indexed = snapshot.kept.enumerated().filter { entry in
            query.isEmpty || entry.element.values.contains { $0.lowercased().contains(query) }
        }
        for (i, item) in indexed.prefix(80) {
            let name = item["title"] ?? item["name"] ?? "—"
            let flag = diag.flags[i]
            var sub = item["url"] ?? item["id"] ?? ""
            if let flag { sub += "\n⚠︎ " + flag }
            itemRows.append(Row(title: "\(label(item, i)) · \(name)", subtitle: sub, symbol: flag == nil ? "play.rectangle" : "exclamationmark.triangle",
                                tint: flag == nil ? nil : theme.error, mono: true,
                                onTap: { [weak self] in self?.showItem(item) }))
        }
        if indexed.count > 80 {
            itemRows.append(Row(title: "+ \(indexed.count - 80) more", symbol: "ellipsis.circle"))
        }
        sections.append(RowSection(header: query.isEmpty ? "ITEMS (as the addon will list them)" : "ITEMS matching “\(query)” (\(indexed.count))", rows: itemRows))

        // Tools
        sections.append(RowSection(header: "TOOLS", footer: toolsFooter(rule), rows: toolRows(step, rule)))
        return sections
    }

    private func toolsFooter(_ rule: ItemsRule) -> String {
        guard let only = rule.only, !only.isEmpty else { return "No keep-rules: every matched item is kept." }
        return "Keep-rules (all must match): " + only.sorted { $0.key < $1.key }.map { "\($0.key) ~ \($0.value)" }.joined(separator: "  ·  ")
    }

    private func toolRows(_ step: RecipeStep, _ rule: ItemsRule) -> [Row] {
        var rows: [Row] = []
        let linkField = rule.fields.contains { $0.name == "url" } ? "url" : (rule.fields.contains { $0.name == "id" } ? "id" : nil)
        let nameField = rule.fields.contains { $0.name == "title" } ? "title" : "name"

        if let linkField {
            rows.append(Row(title: "Keep only URLs containing…", subtitle: "e.g. /episode/", symbol: "line.3.horizontal.decrease.circle", disclosure: true, onTap: { [weak self] in
                self?.prompt("Keep URLs containing", message: "Plain text.", placeholder: "/episode/") { text in
                    guard !text.isEmpty else { return }
                    self?.setFilter(field: linkField, pattern: NSRegularExpression.escapedPattern(for: text))
                }
            }))
            rows.append(Row(title: "Drop URLs containing…", subtitle: "e.g. /series/ or /movie/", symbol: "minus.circle", disclosure: true, onTap: { [weak self] in
                self?.prompt("Drop URLs containing", message: "Plain text.", placeholder: "/series/") { text in
                    guard !text.isEmpty else { return }
                    self?.setFilter(field: linkField, pattern: "^(?!.*" + NSRegularExpression.escapedPattern(for: text) + ")")
                }
            }))
            rows.append(Row(title: "Keep only episode-looking URLs", subtitle: "episode-12, ep_3, bolum-4, folge-2…", symbol: "checkmark.seal", onTap: { [weak self] in
                self?.setFilter(field: linkField, pattern: EpisodePatterns.episodeInURL[0])
            }))
        }
        rows.append(Row(title: "Keep only titles matching regex…", subtitle: "e.g. (?i)episode|bölüm|\\d+", symbol: "textformat", disclosure: true, onTap: { [weak self] in
            self?.prompt("Titles must match", message: "Regular expression (ICU / JS compatible).", placeholder: "(?i)episode") { text in
                guard !text.isEmpty else { return }
                self?.setFilter(field: nameField, pattern: text)
            }
        }))
        rows.append(Row(title: "Reverse order", subtitle: "For sites that list the newest episode first",
                        symbol: "arrow.up.arrow.down",
                        toggle: (rule.reverse == true, { [weak self] on in
            self?.update { $0.reverse = on ? true : nil }
        })))
        if let only = rule.only, !only.isEmpty {
            rows.append(Row(title: "Clear keep-rules", symbol: "xmark.circle", tint: theme.error, onTap: { [weak self] in
                self?.update { $0.only = nil }
            }))
        }

        if rule.list.kind == .css {
            rows.append(Row(title: "Episode number from…", subtitle: "Pick the pattern that finds a different number in every item",
                            symbol: "number", disclosure: true, onTap: { [weak self] in self?.chooseNumbering(season: false) }))
            rows.append(Row(title: "Season number from…", symbol: "square.stack", disclosure: true,
                            onTap: { [weak self] in self?.chooseNumbering(season: true) }))
            rows.append(Row(title: "Number by position", subtitle: "Removes the episode / season fields", symbol: "list.number", onTap: { [weak self] in
                guard let self else { return }
                self.model.removeItemField(step: self.stepID, name: "episode")
                self.model.removeItemField(step: self.stepID, name: "season")
                self.afterChange()
            }))
        }
        rows.append(Row(title: "Pick in the browser…",
                        subtitle: "Tap an episode on the live page; the list is rebuilt from the recorded HTML",
                        symbol: "hand.tap", disclosure: true, onTap: { [weak self] in self?.pickInBrowser() }))
        rows.append(Row(title: "Edit list selector…", subtitle: rule.list.path, symbol: "pencil", mono: true, onTap: { [weak self] in
            guard let self else { return }
            self.prompt("List selector", text: rule.list.path) { text in
                let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty, path != rule.list.path else { return }
                var list = rule.list
                list.path = path
                list.fingerprint = nil
                self.model.setItemsList(step: self.stepID, list: list)
                self.afterChange()
            }
        }))
        return rows
    }

    // MARK: Actions

    private func afterChange() {
        refresh(reloadSource: false)
        guard let role = model.step(stepID)?.role else { return }
        Task { @MainActor in await model.runPreview(for: role) }
    }

    private func update(_ change: (inout ItemsRule) -> Void) {
        model.updateItems(step: stepID, change)
        afterChange()
    }

    private func setFilter(field: String, pattern: String) {
        update { rule in
            var only = rule.only ?? [:]
            only[field] = pattern
            rule.only = only
        }
    }

    private func scope(to group: ParentGroup) {
        // Never refuses just because the readable builder failed: falls back to parent-anchored, structural
        // and positional selectors, each one verified against the real DOM.
        guard let built = SelectorGenerator.scopedListSelector(for: group.elements, parent: group.parent) else {
            toast("That block's items don't share one parent, so no selector can pin them. Use Edit list selector…")
            return
        }
        let fingerprint = ElementFingerprint(group.elements[0])
        update { $0.list = Extractor(kind: .css, path: built.selection.selector, fingerprint: fingerprint) }
        toast("List: \(built.selection.selector)  (\(built.selection.matchCount) on the page)" + (built.note.map { "\n" + $0 } ?? ""))
    }

    // MARK: Pick in the browser

    /// Overlay on the live tab ▸ locate the tapped element in the RECORDED html ▸ rebuild the list selector there.
    private func pickInBrowser() {
        guard let inspector = PlaygroundRecorder.shared.liveInspector else {
            toast("The browser tab isn't attached. Open the page in the browser first.")
            return
        }
        guard let source else { toast("No sample response for this step."); return }

        Task { @MainActor in
            do {
                guard let pick = try await BrowserPicker.pick(prompt: "Tap one episode", inspector: inspector, from: self) else { return }
                guard let found = BrowserMatcher.resolve(pick, body: source.body, rendered: source.rendered, url: source.url) else {
                    toast("Couldn't find that element in the recorded page. Record this page again, or pick on the same page.")
                    return
                }
                guard let built = SelectorGenerator.scopedListSelector(for: found.similar, parent: found.element.parent()) else {
                    toast("The matched items don't share one parent. Use Edit list selector…")
                    return
                }
                var notes: [String] = []
                if !BrowserPicker.samePage(pick, as: source.url) { notes.append("The live page isn't the recorded one: check the result.") }
                notes += found.notes
                if let n = built.note { notes.append(n) }

                let fingerprint = ElementFingerprint(found.element)
                update { $0.list = Extractor(kind: .css, path: built.selection.selector, fingerprint: fingerprint) }
                toast("List: \(built.selection.selector)  (\(built.selection.matchCount) on the page, match \(found.confidence)/100)"
                      + (notes.isEmpty ? "" : "\n" + notes.joined(separator: "\n")))
            } catch {
                toast((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    // MARK: Auto-fix

    private func autoFixHint() -> String {
        let blocks = snapshot.groups.count
        if blocks > 1 { return "\(blocks) blocks match: keeps the one that mentions this page's title, then numbers the episodes" }
        return "One block matches: checks the episode numbering"
    }

    /// One tap: scope the list to the block that belongs to THIS title (the one whose items mention the page's
    /// title), then read episode numbers from the item text when the rule has no episode field.
    private func autoFix() {
        guard !busy, let rule = model.step(stepID)?.items else { return }
        let groups = snapshot.groups
        guard !groups.isEmpty else {
            toast("The list selector matches nothing here. Fix it with Edit list selector… first.")
            return
        }

        var done: [String] = []
        var chosen = groups[0]

        if groups.count > 1 {
            let index = BlockPicker.best(groups.map { $0.elements }, pageTitle: snapshot.pageTitle) ?? 0
            chosen = groups[index]
            guard let built = SelectorGenerator.scopedListSelector(for: chosen.elements, parent: chosen.parent) else {
                toast("The best block's items don't share one parent. Use Edit list selector…")
                return
            }
            let fingerprint = ElementFingerprint(chosen.elements[0])
            model.updateItems(step: stepID) { $0.list = Extractor(kind: .css, path: built.selection.selector, fingerprint: fingerprint) }
            done.append("Scoped to \(chosen.elements.count) items in \(describe(chosen.parent)); ignored \(groups.count - 1) other block(s).")
            if let note = built.note { done.append(note) }
        }

        if !rule.fields.contains(where: { $0.name == "episode" }) {
            let texts = chosen.elements.prefix(10).map { ((try? $0.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            if let rx = EpisodePatterns.bestRegex(EpisodePatterns.episodeNumber, over: Array(texts), distinct: true) {
                model.setItemField(step: stepID, rule: ValueRule(name: "episode", from: Extractor(kind: .css, path: "&", filters: ["regex:\(rx)"])))
                done.append("Episode number read from the item text.")
            }
        }

        guard !done.isEmpty else { toast("Nothing to fix: one block, already numbered."); return }
        toast(done.joined(separator: "\n"))
        afterChange()
    }

    private static func pageTitle(of html: String, url: URL) -> String {
        guard let page = try? SwiftSoup.parse(html, url.absoluteString) else { return "" }
        for selector in ["meta[property=\"og:title\"]", "h1", "title"] {
            guard let el = (try? page.select(selector).array())?.first else { continue }
            let value: String
            if selector.hasPrefix("meta") { value = (try? el.attr("content")) ?? "" } else { value = (try? el.text()) ?? "" }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return ""
    }

    private func chooseSource() {
        var options: [(title: String, destructive: Bool, action: () -> Void)] = [
            (title: "Test another page (live)…", destructive: false, action: { [weak self] in
                self?.prompt("Page URL", message: "Another title's page of the same site. Fetched live.",
                             text: self?.customURL ?? "", placeholder: "https://example.com/series/other-title") { text in
                    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard t.lowercased().hasPrefix("http") else { return }
                    self?.customURL = t
                    self?.refresh()
                }
            })
        ]
        if customURL != nil {
            options.append((title: "Back to the recorded page", destructive: false, action: { [weak self] in
                self?.customURL = nil
                self?.refresh()
            }))
        }
        choose("Sample page", options: options)
    }

    private func chooseNumbering(season: Bool) {
        let name = season ? "season" : "episode"
        let patterns = season ? EpisodePatterns.seasonNumber : EpisodePatterns.episodeNumber
        var options: [(title: String, destructive: Bool, action: () -> Void)] = []
        for p in patterns {
            let h = hits(p, in: snapshot.texts)
            let tag = "\(h.count)/\(snapshot.texts.count)" + (h.distinct || season ? "" : " repeats")
            options.append((title: "Text · \(tag) · \(p.prefix(32))", destructive: false, action: { [weak self] in
                self?.setNumber(name: name, pattern: p, fromURL: false)
            }))
        }
        let hasURL = model.step(stepID)?.items?.fields.contains { $0.name == "url" } == true
        if !season, hasURL {
            for p in EpisodePatterns.episodeInURL {
                let h = hits(p, in: snapshot.hrefs)
                let tag = "\(h.count)/\(snapshot.hrefs.count)" + (h.distinct ? "" : " repeats")
                options.append((title: "Link URL · \(tag) · \(p.prefix(30))", destructive: false, action: { [weak self] in
                    self?.setNumber(name: name, pattern: p, fromURL: true)
                }))
            }
        }
        choose(season ? "Season number from…" : "Episode number from…",
               message: "n/N = items where the pattern found a number. “repeats” = the same number on many items (probably a year or a season).",
               options: options)
    }

    private func setNumber(name: String, pattern: String, fromURL: Bool) {
        var extractor = Extractor(kind: .css, path: "&", filters: ["regex:\(pattern)"])
        if fromURL, let url = model.step(stepID)?.items?.fields.first(where: { $0.name == "url" }) {
            extractor = url.from
            extractor.filters = ["regex:\(pattern)"]
        }
        model.setItemField(step: stepID, rule: ValueRule(name: name, from: extractor))
        afterChange()
    }

    private func hits(_ pattern: String, in texts: [String]) -> (count: Int, distinct: Bool) {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return (0, false) }
        var values: [String] = []
        for t in texts {
            let ns = t as NSString
            if let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)),
               m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound {
                values.append(ns.substring(with: m.range(at: 1)))
            }
        }
        return (values.count, Set(values).count * 10 >= values.count * 7)
    }

    private func showItem(_ item: [String: String]) {
        let data = try? JSONSerialization.data(withJSONObject: item, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        show(text: data.flatMap { String(data: $0, encoding: .utf8) } ?? "\(item)", title: "Item")
    }
}
