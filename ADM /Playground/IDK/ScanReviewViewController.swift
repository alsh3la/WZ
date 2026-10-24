//
//  ScanReviewViewController.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  ScanReviewViewController.swift
//  Addon Playground — Smart Scan review
//
//  Shown between "analyse the session" and "build the draft": for each role the best
//  candidate request is preselected (★); tap another one to swap it, or skip the role.
//  Previews are the real extraction engine's output, not guesses.
//

import UIKit

@MainActor
final class ScanReviewViewController: RowListViewController {

    private var plan: StepEditorHelper.ScanPlan
    private let onBuild: ([StepGuess]) -> Void
    /// role → chosen request id (absent = role left out).
    private var selection: [StepRole: String] = [:]
    /// The request that carries the episode list when the show page itself has none (AJAX / JSON).
    private var episodesPick: String?
    private var previews: [String: String] = [:]
    private var busy = false

    init(plan: StepEditorHelper.ScanPlan, onBuild: @escaping ([StepGuess]) -> Void) {
        self.plan = plan
        self.onBuild = onBuild
        for g in plan.defaults where !g.episodesOnly { selection[g.role] = g.exchangeID }
        episodesPick = plan.defaults.first { $0.episodesOnly }?.exchangeID
        super.init(nibName: nil, bundle: nil)
        title = "Review Scan"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        updateButton()
    }

    // MARK: Build

    private var chosen: [StepGuess] {
        plan.ranked.filter { ($0.episodesOnly && episodesPick == $0.exchangeID) || (!$0.episodesOnly && selection[$0.role] == $0.exchangeID) }
    }

    func setBusy(_ value: Bool) {
        busy = value
        updateButton()
    }

    private func updateButton() {
        let item = UIBarButtonItem(title: busy ? "Building…" : "Build", image: nil,
                                   primaryAction: UIAction { [weak self] _ in self?.build() }, menu: nil)
        item.isEnabled = !busy && !chosen.isEmpty
        navigationItem.rightBarButtonItem = item
    }

    private func build() {
        let picks = chosen
        guard !picks.isEmpty, !busy else { return }
        setBusy(true)
        onBuild(picks)
    }

    private func select(_ role: StepRole, _ id: String?) {
        guard !busy else { return }
        selection[role] = id
        reload()
        updateButton()
    }

    // MARK: Sections

    override func buildSections() -> [RowSection] {
        var sections: [RowSection] = []
        var absent: [String] = []

        for role in [StepRole.helper, .search, .catalog, .meta, .streams] {
            let candidates = Array(plan.candidates(for: role).prefix(4))
            guard !candidates.isEmpty || role == .meta else {
                if role != .helper { absent.append(role.title) }
                continue
            }
            var rows: [Row] = []
            for (i, g) in candidates.enumerated() {
                let on = selection[role] == g.exchangeID
                rows.append(Row(title: (i == 0 ? "★ " : "") + label(for: g),
                                subtitle: preview(for: g, role: role),
                                symbol: on ? "checkmark.circle.fill" : "circle",
                                tint: on ? nil : theme.secondaryText, mono: true,
                                onTap: { [weak self] in self?.select(role, g.exchangeID) }))
            }
            if role == .meta {
                rows.append(Row(title: "Mark the show page yourself…",
                                subtitle: "Pick the request that is ONE TV show's page; it is read with relaxed rules",
                                symbol: "hand.tap", disclosure: true, onTap: { [weak self] in self?.markShow() }))
            }
            if !candidates.isEmpty {
                let skipped = selection[role] == nil
                rows.append(Row(title: "Skip \(role.title)",
                                symbol: skipped ? "checkmark.circle.fill" : "circle",
                                tint: skipped ? nil : theme.secondaryText,
                                onTap: { [weak self] in self?.select(role, nil) }))
            }
            var footer: String?
            if role == .helper { footer = "A response whose token (CSRF, session…) a later request sends back." }
            if role == .meta { footer = "★ is picked automatically. If your show isn't listed, mark its page." }
            sections.append(RowSection(header: role.title.uppercased(), footer: footer, rows: rows))

            let episodeRequests = Array(plan.episodeCandidates.prefix(3))
            if role == .meta, !episodeRequests.isEmpty {
                var epRows: [Row] = []
                for g in episodeRequests {
                    let on = episodesPick == g.exchangeID
                    epRows.append(Row(title: label(for: g), subtitle: preview(for: g, role: .meta),
                                      symbol: on ? "checkmark.circle.fill" : "circle",
                                      tint: on ? nil : theme.secondaryText, mono: true,
                                      onTap: { [weak self] in self?.selectEpisodes(g.exchangeID) }))
                }
                epRows.append(Row(title: "No separate episodes request",
                                  symbol: episodesPick == nil ? "checkmark.circle.fill" : "circle",
                                  tint: episodesPick == nil ? nil : theme.secondaryText,
                                  onTap: { [weak self] in self?.selectEpisodes(nil) }))
                sections.append(RowSection(header: "EPISODES REQUEST (AJAX)",
                                           footer: "Used when the show page has no episodes in its HTML: this request carries them.",
                                           rows: epRows))
            }
        }

        if !absent.isEmpty {
            sections.append(RowSection(
                footer: "Not found: " + absent.joined(separator: ", ")
                    + ". Browse those pages (a title, an episode…) while recording, then scan again.",
                rows: []))
        }
        return sections
    }

    private func selectEpisodes(_ id: String?) {
        guard !busy else { return }
        episodesPick = id
        reload()
        updateButton()
    }

    /// Lets you point at the request that is ONE show's page (or its episode list), whatever the auto-detection ranked.
    private func markShow() {
        guard !busy else { return }
        let picker = ScanMarkViewController(plan: plan) { [weak self] id in
            guard let self else { return }
            self.navigationController?.popToViewController(self, animated: true)
            guard let g = self.plan.mark(exchangeID: id) else {
                self.toast("Nothing recognisable as a show page in that response")
                return
            }
            self.previews = [:]
            if g.episodesOnly { self.episodesPick = id } else { self.selection[.meta] = id }
            self.reload()
            self.updateButton()
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func label(for g: StepGuess) -> String {
        guard let ex = plan.exchanges[g.exchangeID] else { return g.exchangeID }
        var path = URL(string: ex.url)?.path ?? ""
        if path.isEmpty { path = "/" }
        if path.count > 40 { path = String(path.prefix(40)) + "…" }
        return "\(ex.method)  \(ex.host)\(path)"
    }

    private func preview(for g: StepGuess, role: StepRole) -> String {
        let key = "\(role.rawValue)|\(g.exchangeID)"
        if let cached = previews[key] { return cached }
        let text = plan.preview(g)
        previews[key] = text
        return text
    }
}

// MARK: - Mark picker

/// Every recorded request (pages first), so the show page can be marked even when auto-detection ranked it low.
@MainActor
private final class ScanMarkViewController: RowListViewController {
    private let exchanges: [RecordedExchange]
    private let onPick: (String) -> Void

    init(plan: StepEditorHelper.ScanPlan, onPick: @escaping (String) -> Void) {
        let rank: [String: Int] = ["document": 0, "xhr": 1, "fetch": 1]
        self.exchanges = plan.exchanges.values.sorted { (rank[$0.kind] ?? 2, $0.started) < (rank[$1.kind] ?? 2, $1.started) }
        self.onPick = onPick
        super.init(nibName: nil, bundle: nil)
        title = "Mark the show page"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func buildSections() -> [RowSection] {
        let rows = exchanges.prefix(80).map { ex -> Row in
            var path = URL(string: ex.url)?.path ?? ""
            if path.isEmpty { path = "/" }
            if path.count > 44 { path = String(path.prefix(44)) + "…" }
            let size = ex.size.map { " · \($0 / 1024) KB" } ?? ""
            return Row(title: "\(ex.method)  \(ex.host)\(path)",
                       subtitle: "\(ex.kind) · \(ex.status.map(String.init) ?? "—")\(size)",
                       symbol: ex.kind == "document" ? "doc.text" : "arrow.left.arrow.right", mono: true,
                       onTap: { [weak self] in self?.onPick(ex.id) })
        }
        return [RowSection(footer: "Tap the request whose response is the page (or the episode list) of ONE show.", rows: rows)]
    }
}
