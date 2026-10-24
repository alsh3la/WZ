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

    private let plan: StepEditorHelper.ScanPlan
    private let onBuild: ([StepGuess]) -> Void
    /// role → chosen request id (absent = role left out).
    private var selection: [StepRole: String] = [:]
    private var previews: [String: String] = [:]
    private var busy = false

    init(plan: StepEditorHelper.ScanPlan, onBuild: @escaping ([StepGuess]) -> Void) {
        self.plan = plan
        self.onBuild = onBuild
        for g in plan.defaults { selection[g.role] = g.exchangeID }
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
        plan.ranked.filter { selection[$0.role] == $0.exchangeID }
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
            guard !candidates.isEmpty else {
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
            let skipped = selection[role] == nil
            rows.append(Row(title: "Skip \(role.title)",
                            symbol: skipped ? "checkmark.circle.fill" : "circle",
                            tint: skipped ? nil : theme.secondaryText,
                            onTap: { [weak self] in self?.select(role, nil) }))
            sections.append(RowSection(
                header: role.title.uppercased(),
                footer: role == .helper ? "A response whose token (CSRF, session…) a later request sends back." : nil,
                rows: rows))
        }

        if !absent.isEmpty {
            sections.append(RowSection(
                footer: "Not found: " + absent.joined(separator: ", ")
                    + ". Browse those pages (a title, an episode…) while recording, then scan again.",
                rows: []))
        }
        return sections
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