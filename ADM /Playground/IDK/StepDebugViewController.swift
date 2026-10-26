//
//  StepDebugViewController.swift
//  Addon Playground — manual debug page for ANY step (search / catalog / meta / streams / helper)
//
//    REQUEST     the request exactly as the recipe builds it with the current samples
//    RESPONSE    what was recorded (status, size, who fetched it), JS-built-page warning, full body viewer
//    EXTRACTION  every value rule and list field: result, fill rate, first items
//    LIVE CHECK  sends the request for real and compares with the recording (blocked? challenge page? fewer items?)
//    TOOLS       Find in response (search bar), Debug list
//

import UIKit

@MainActor
final class StepDebugViewController: RowListViewController {

    private struct Extracted {
        var values: [(name: String, value: String?)] = []
        var itemCount: Int?
        var fill: [(name: String, filled: Int)] = []
        var samples: [[String: String]] = []
        var warnings: [String] = []
        var error: String?
    }

    private let model: RecipeEditorModel
    private let stepID: String
    private var source: RecipeEditorModel.PickerSource?
    private var extracted = Extracted()
    private var busy = true
    private var checking = false
    private var liveReport: String?
    private var liveBody: String?

    init(model: RecipeEditorModel, stepID: String) {
        self.model = model
        self.stepID = stepID
        super.init(nibName: nil, bundle: nil)
        title = "Debug · " + (model.step(stepID)?.title ?? stepID)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .refresh, primaryAction: UIAction { [weak self] _ in
            self?.refresh()
        })
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !busy { analyze(); reload() }   // rules may have changed in Find / Debug list
    }

    private func refresh() {
        busy = true
        reload()
        Task { @MainActor in
            source = await model.pickerSource(for: stepID)
            analyze()
            busy = false
            reload()
        }
    }

    // MARK: Analysis

    private func analyze() {
        var out = Extracted()
        defer { extracted = out }
        guard let step = model.step(stepID), let source else { return }
        let doc = ResponseDoc(ResolvedResponse(status: 200, url: source.url, headers: [:], body: Data(source.body.utf8)))
        doc.vars = (model.recipe.variables ?? [:]).merging(model.samples) { _, n in n }
        for rule in step.values ?? [] {
            let v = try? Extraction.value(of: rule, in: .response(doc))
            out.values.append((rule.name, v?.isEmpty == false ? v : nil))
        }
        if let rule = step.items {
            do {
                let result = try Extraction.items(rule, response: doc)
                out.itemCount = result.items.count
                out.warnings = result.warnings
                out.samples = Array(result.items.prefix(5))
                for f in rule.fields {
                    out.fill.append((f.name, result.items.filter { $0[f.name] != nil }.count))
                }
            } catch {
                out.error = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
        }
    }

    // MARK: Sections

    override func buildSections() -> [RowSection] {
        guard let step = model.step(stepID) else { return [] }
        var sections: [RowSection] = [requestSection(step)]
        if busy {
            sections.append(RowSection(header: "RESPONSE", rows: [Row(title: "Loading…", symbol: "hourglass")]))
            return sections
        }
        sections.append(responseSection())
        sections.append(extractionSection(step))
        sections.append(liveSection())
        sections.append(toolsSection(step))
        return sections
    }

    private func requestSection(_ step: RecipeStep) -> RowSection {
        var rows: [Row] = []
        let vars = (model.recipe.variables ?? [:]).merging(model.samples) { _, n in n }
        let interpreter = RecipeInterpreter(recipe: model.recipe, transport: FixtureTransport(entries: []))
        do {
            let req = try interpreter.buildRequest(step, vars: vars)
            rows.append(Row(title: "\(req.method)  \(req.url.absoluteString)", subtitle: "resolved with the current samples", symbol: "link", mono: true))
            let names = req.headers.keys.sorted()
            if !names.isEmpty {
                rows.append(Row(title: "\(names.count) header(s)", subtitle: names.joined(separator: ", "), symbol: "list.bullet.rectangle", mono: true, onTap: { [weak self] in
                    let text = req.headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
                    self?.show(text: text, title: "Headers")
                }))
            }
            if let body = req.body, let text = String(data: body, encoding: .utf8) {
                rows.append(Row(title: "Body", subtitle: String(text.prefix(120)), symbol: "doc.plaintext", mono: true, onTap: { [weak self] in
                    self?.show(text: text, title: "Body")
                }))
            }
        } catch {
            let d = Diagnosis.describe(error: error)
            rows.append(Row(title: d.title, subtitle: d.hint, symbol: "exclamationmark.triangle.fill", tint: theme.error))
        }
        let used = model.samples.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.prefix(30))" }.joined(separator: "  ")
        if !used.isEmpty { rows.append(Row(title: "Samples", subtitle: used, symbol: "curlybraces", mono: true)) }
        return RowSection(header: "REQUEST", rows: rows)
    }

    private func responseSection() -> RowSection {
        var rows: [Row] = []
        guard let source else {
            rows.append(Row(title: "No sample response", subtitle: "Nothing was recorded for this request and the live fallback failed.", symbol: "exclamationmark.triangle.fill", tint: theme.error))
            return RowSection(header: "RESPONSE", rows: rows)
        }
        if let ex = model.exchanges[stepID] {
            let size = ex.size.map { " · \($0 / 1024) KB" } ?? ""
            rows.append(Row(title: "Recorded: HTTP \(ex.status.map(String.init) ?? "—")\(size)", subtitle: ex.mimeType, symbol: "arrow.down.doc"))
            switch ex.bodySource {
            case .refetch?:
                rows.append(Row(title: "Body = replayed with URLSession", subtitle: "What a scraper / the Worker receives", symbol: "checkmark.circle"))
            case .page?:
                let doc = ex.kind == "document"
                rows.append(Row(title: "Body = read by the page's JS hook", subtitle: doc ? "Not a plain request: the Worker may get different HTML. Turn on “Replay page loads” and re-record." : "Same bytes the page received", symbol: doc ? "exclamationmark.triangle" : "checkmark.circle", tint: doc ? theme.error : nil))
            case nil:
                break
            }
            for n in ex.notes { rows.append(Row(title: n, symbol: "exclamationmark.triangle", tint: theme.error)) }
        }
        if ExtractionSuggester.isChallengePage(source.body) {
            rows.append(Row(title: "This body is a bot-check page", subtitle: "Turn on “Load through WebView” and re-record.", symbol: "exclamationmark.octagon.fill", tint: theme.error))
        }
        if let rendered = source.rendered, rendered.count > source.body.count * 3, source.body.count > 0 {
            rows.append(Row(title: "Rendered DOM is \(rendered.count / max(1, source.body.count))× bigger than the HTML",
                            subtitle: "Content is built by JavaScript: a plain request (and the Worker) won't see it. Use “Load through WebView” or find the JSON/AJAX request instead.",
                            symbol: "exclamationmark.triangle.fill", tint: theme.error))
        }
        rows.append(Row(title: "View body (\(source.body.count / 1024) KB)", symbol: "doc.text", disclosure: true, onTap: { [weak self] in
            self?.show(text: String(source.body.prefix(60_000)), title: "Body")
        }))
        if let rendered = source.rendered {
            rows.append(Row(title: "View rendered DOM (\(rendered.count / 1024) KB)", symbol: "safari", disclosure: true, onTap: { [weak self] in
                self?.show(text: String(rendered.prefix(60_000)), title: "Rendered DOM")
            }))
        }
        return RowSection(header: "RESPONSE", rows: rows)
    }

    private func extractionSection(_ step: RecipeStep) -> RowSection {
        var rows: [Row] = []
        if let e = extracted.error {
            let d = Diagnosis.describe(error: e)
            rows.append(Row(title: d.title, subtitle: d.hint, symbol: "exclamationmark.triangle.fill", tint: theme.error))
        }
        for v in extracted.values {
            rows.append(Row(title: v.name + ((step.values ?? []).first { $0.name == v.name }?.isRequired == true ? "  *" : ""),
                            subtitle: v.value.map { String($0.prefix(120)) } ?? "✗ not found",
                            symbol: v.value == nil ? "xmark.circle" : "checkmark.circle",
                            tint: v.value == nil ? theme.error : nil, mono: true))
        }
        if let n = extracted.itemCount {
            rows.append(Row(title: "List: \(n) item(s)", subtitle: extracted.warnings.joined(separator: "\n"),
                            symbol: n == 0 ? "xmark.circle" : "list.bullet", tint: n == 0 ? theme.error : nil))
            for f in extracted.fill {
                let pct = n == 0 ? 0 : f.filled * 100 / n
                rows.append(Row(title: "  \(f.name): \(f.filled)/\(n)  (\(pct)%)", symbol: pct == 100 ? "checkmark" : "exclamationmark.triangle",
                                tint: pct < 80 ? theme.error : nil, mono: true))
            }
            for (i, item) in extracted.samples.enumerated() {
                let sub = item.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.prefix(48))" }.joined(separator: "\n")
                rows.append(Row(title: "item \(i + 1)", subtitle: sub, symbol: "doc.text", mono: true))
            }
        }
        if rows.isEmpty { rows.append(Row(title: "This step has no rules yet", symbol: "tag", tint: theme.secondaryText)) }
        return RowSection(header: "EXTRACTION (on the sample response)", footer: "* required", rows: rows)
    }

    private func liveSection() -> RowSection {
        var rows: [Row] = [Row(title: checking ? "Checking…" : "Live check", subtitle: "Sends this request for real and compares it with the recording",
                               symbol: "bolt.horizontal", onTap: checking ? nil : { [weak self] in self?.liveCheck() })]
        if let liveReport {
            rows.append(Row(title: liveReport, symbol: "doc.plaintext", mono: true, onTap: { [weak self] in
                guard let self, let body = self.liveBody else { return }
                self.show(text: String(body.prefix(60_000)), title: "Live body")
            }))
        }
        return RowSection(header: "LIVE CHECK", rows: rows)
    }

    private func toolsSection(_ step: RecipeStep) -> RowSection {
        var rows: [Row] = [Row(title: "Find in response…", subtitle: "Search the page for text you can see, then turn the hit into a rule",
                               symbol: "magnifyingglass", disclosure: true, onTap: { [weak self] in
            guard let self else { return }
            self.navigationController?.pushViewController(ResponseSearchViewController(model: self.model, stepID: self.stepID), animated: true)
        })]
        if step.items != nil {
            rows.append(Row(title: step.role == .meta ? "Debug episode list…" : "Debug list…", symbol: "ladybug", disclosure: true, onTap: { [weak self] in
                guard let self else { return }
                self.navigationController?.pushViewController(EpisodeDebugViewController(model: self.model, stepID: self.stepID), animated: true)
            }))
        }
        return RowSection(header: "TOOLS", rows: rows)
    }

    // MARK: Live check

    private func liveCheck() {
        guard let step = model.step(stepID) else { return }
        let vars = (model.recipe.variables ?? [:]).merging(model.samples) { _, n in n }
        let interpreter = RecipeInterpreter(recipe: model.recipe, transport: FixtureTransport(entries: []))
        guard let request = try? interpreter.buildRequest(step, vars: vars) else {
            toast("Fill in the sample values first")
            return
        }
        checking = true
        reload()
        Task { @MainActor in
            let started = Date()
            do {
                let res = try await LiveTransport(seedCookies: model.recipe.seedCookies ?? []).send(request)
                let text = res.text
                var lines = ["HTTP \(res.status) · \(res.body.count / 1024) KB · \(Int(Date().timeIntervalSince(started) * 1000)) ms",
                             "final URL: \(res.url.absoluteString)",
                             "content-type: \(res.headers["content-type"] ?? "—")"]
                if ExtractionSuggester.isChallengePage(text) { lines.append("✗ bot-check page: the Worker will be blocked too") }
                if !(200..<400).contains(res.status) { lines.append("✗ status outside 200–399") }
                if let recorded = source?.body, !recorded.isEmpty {
                    let ratio = Double(text.count) / Double(recorded.count)
                    lines.append(String(format: "size vs recording: ×%.2f", ratio))
                    if ratio < 0.6 || ratio > 1.6 { lines.append("⚠︎ very different from the recording") }
                }
                if let rule = step.items {
                    let doc = ResponseDoc(res)
                    doc.vars = vars
                    let n = (try? Extraction.items(rule, response: doc))?.items.count ?? 0
                    lines.append("list: \(n) item(s) live vs \(extracted.itemCount ?? 0) recorded")
                }
                for rule in step.values ?? [] {
                    let doc = ResponseDoc(res)
                    doc.vars = vars
                    let v = try? Extraction.value(of: rule, in: .response(doc))
                    lines.append("value \(rule.name): " + (v?.isEmpty == false ? "found" : "✗ missing"))
                }
                liveReport = lines.joined(separator: "\n")
                liveBody = text
            } catch {
                liveReport = "✗ " + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                liveBody = nil
            }
            checking = false
            reload()
        }
    }
}
