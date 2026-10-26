//
//  PlaygroundPanelViewController.swift
//  Addon Playground — Stage 1 UI
//
//  A fifth inspector tab next to Console / Network / Elements / Storage:
//    • Record / stop, with a live request counter
//    • "Draft" mode: the pinned steps of the active recipe draft
//    • "Sessions" mode: saved recordings (browse, pin, export HAR, delete)
//

import UIKit
import Combine

// MARK: - Panel

@MainActor
final class PlaygroundPanelViewController: UIViewController, InspectorPanel {

    private enum Mode: Int { case draft, sessions }

    private let inspector: WebInspector
    private let recorder = PlaygroundRecorder.shared
    private let theme = InspectorTheme.current

    private var mode: Mode = .draft
    private var cancellable: AnyCancellable?

    private let table = UITableView(frame: .zero, style: .plain)
    private let segment = UISegmentedControl(items: ["Draft", "Sessions"])
    private let statusLabel = UILabel()
    private lazy var recordButton = InspectorUI.iconButton("record.circle", theme: theme, size: 34)
    private lazy var menuButton = InspectorUI.iconButton("ellipsis", theme: theme, size: 34)
    private lazy var emptyState = InspectorUI.emptyState(symbol: "pin", text: "", theme: theme)
    private lazy var coalescer = Coalescer { [weak self] in self?.refresh() }

    init(inspector: WebInspector) {
        self.inspector = inspector
        super.init(nibName: nil, bundle: nil)
        recorder.attach(to: inspector)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: InspectorPanel

    func panelWillShow() {
        cancellable = recorder.objectWillChange.sink { [weak self] _ in self?.coalescer.fire() }
        refresh()
    }

    func panelDidHide() {
        Self.editors.values.forEach { $0.save() }
        cancellable = nil
        coalescer.cancel()
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background

        recordButton.addAction(UIAction { [weak self] _ in self?.toggleRecording() }, for: .touchUpInside)
        menuButton.showsMenuAsPrimaryAction = true

        statusLabel.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = theme.secondaryText
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let bar = UIStackView(arrangedSubviews: [recordButton, statusLabel, menuButton])
        bar.axis = .horizontal
        bar.spacing = 10
        bar.alignment = .center
        bar.translatesAutoresizingMaskIntoConstraints = false

        segment.selectedSegmentIndex = 0
        segment.translatesAutoresizingMaskIntoConstraints = false
        segment.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.mode = Mode(rawValue: self.segment.selectedSegmentIndex) ?? .draft
            self.refresh()
        }, for: .valueChanged)

        let line = InspectorUI.separator(theme: theme)

        table.translatesAutoresizingMaskIntoConstraints = false
        table.backgroundColor = .clear
        table.separatorColor = theme.separator.withAlphaComponent(0.5)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 56
        table.register(UITableViewCell.self, forCellReuseIdentifier: "cell")

        view.addSubview(bar)
        view.addSubview(segment)
        view.addSubview(line)
        view.addSubview(table)
        view.addSubview(emptyState)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            segment.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 10),
            segment.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            segment.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            line.topAnchor.constraint(equalTo: segment.bottomAnchor, constant: 10),
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            table.topAnchor.constraint(equalTo: line.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyState.centerXAnchor.constraint(equalTo: table.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: table.centerYAnchor),
            emptyState.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            emptyState.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24)
        ])
    }

    /// Set by the session screen after a scan: show the Draft tab when the panel reappears.
    var showDraftOnAppear = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if showDraftOnAppear {
            showDraftOnAppear = false
            mode = .draft
            segment.selectedSegmentIndex = 0
            refresh()
        }
    }

    // MARK: Data

    private var steps: [PinnedStep] { recorder.activeDraft?.steps ?? [] }

    /// One editor model per draft, so edits survive leaving and re-entering the editor.
    private static var editors: [UUID: RecipeEditorModel] = [:]

    /// Drops the cached editor so `panelDidHide` can't save a deleted recipe back to disk.
    static func forget(recipeID: UUID) {
        editors.removeValue(forKey: recipeID)
        StepEditorHelper.models.removeValue(forKey: recipeID)
    }

    private func editorModel(for draft: RecipeDraft) -> RecipeEditorModel {
        // A Smart Scan builds its own model: adopt it so its rules show up immediately.
        if let scanned = StepEditorHelper.models.removeValue(forKey: draft.id) { Self.editors[draft.id] = scanned }
        // Reuse only when it is the SAME pinned steps (delete + re-pin keeps the count but not the steps).
        if let m = Self.editors[draft.id],
           m.draft?.steps.map(\.id) == draft.steps.map(\.id),
           m.recipe.steps.count == draft.steps.count {
            // Role changes made from the draft's menu must reach the recipe, keeping its rules.
            for (recipeStep, pinned) in zip(m.recipe.steps, draft.steps) where recipeStep.role != pinned.role {
                m.setRole(step: recipeStep.id, pinned.role)
            }
            return m
        }
        Self.editors[draft.id]?.save()          // persist the old model's edits before the rebuild reads them back
        let m = RecipeEditorModel(draft: draft)
        m.save()                                // the recipe exists on disk as soon as the draft has steps
        Self.editors[draft.id] = m
        return m
    }

    private func editStep(_ step: PinnedStep, in draft: RecipeDraft) {
        guard let i = draft.steps.firstIndex(where: { $0.id == step.id }) else { return }
        let model = editorModel(for: draft)
        guard model.recipe.steps.indices.contains(i) else { return }
        navigationController?.pushViewController(StepEditorViewController(model: model, stepID: model.recipe.steps[i].id), animated: true)
    }
    private var sessions: [RecordingSession] { recorder.sessions }

    // MARK: Refresh

    private func refresh() {
        guard isViewLoaded else { return }

        // Record button + status line
        let recording = recorder.isRecording
        var c = recordButton.configuration
        c?.image = UIImage(systemName: recording ? "stop.fill" : "record.circle")
        c?.baseForegroundColor = recording ? theme.error : theme.secondaryText
        c?.baseBackgroundColor = recording ? theme.error.withAlphaComponent(0.18) : theme.raised
        recordButton.configuration = c

        if recording {
            let n = recorder.session?.exchanges.count ?? 0
            statusLabel.text = "● Recording  ·  \(n) request\(n == 1 ? "" : "s")" + (recorder.capReached ? "  (cap reached)" : "")
            statusLabel.textColor = theme.error
        } else if let d = recorder.activeDraft {
            statusLabel.text = "\(d.name)  ·  \(d.steps.count) step\(d.steps.count == 1 ? "" : "s")"
            statusLabel.textColor = theme.secondaryText
        } else {
            statusLabel.text = "No draft yet"
            statusLabel.textColor = theme.secondaryText
        }

        // Auto-save: make sure the active draft has its recipe on disk (and so shows in "Saved Recipes").
        if let d = recorder.activeDraft, !d.steps.isEmpty { _ = editorModel(for: d) }

        rebuildMenu()
        table.reloadData()

        let empty = mode == .draft ? steps.isEmpty : sessions.isEmpty
        emptyState.isHidden = !empty
        if let label = emptyState.arrangedSubviews.last as? UILabel {
            label.text = mode == .draft
                ? "No steps pinned yet.\nOpen a request in Network ▸ ⋯ ▸ Pin as Step,\nor record a session and pin from it."
                : "No recordings yet.\nTap the record button, browse the site,\nthen stop."
        }
    }

    private func rebuildMenu() {
        let assets = UIAction(title: "Record images / CSS / scripts", image: UIImage(systemName: "photo"),
                              state: recorder.includeAssets ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.recorder.includeAssets.toggle()
            self.refresh()
        }
        let replay = UIAction(title: "Replay page loads (saves scraper HTML)", image: UIImage(systemName: "arrow.triangle.2.circlepath"),
                              state: recorder.refetchDocuments ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.recorder.refetchDocuments.toggle()
            self.refresh()
        }

        let draftActions: [UIMenuElement] = recorder.drafts.map { d in
            UIAction(title: "\(d.name) (\(d.steps.count))", state: d.id == recorder.activeDraftID ? .on : .off) { [weak self] _ in
                self?.recorder.setActiveDraft(d.id)
            }
        }
        let newDraft = UIAction(title: "New Draft", image: UIImage(systemName: "plus")) { [weak self] _ in
            self?.recorder.newDraft()
        }
        let rename = UIAction(title: "Rename Draft", image: UIImage(systemName: "pencil"),
                              attributes: recorder.activeDraft == nil ? .disabled : []) { [weak self] _ in
            guard let self, let d = self.recorder.activeDraft else { return }
            self.prompt(title: "Rename Draft", text: d.name) { self.recorder.renameDraft(d.id, to: $0) }
        }
        let delete = UIAction(title: "Delete Draft", image: UIImage(systemName: "trash"),
                              attributes: recorder.activeDraft == nil ? [.destructive, .disabled] : .destructive) { [weak self] _ in
            guard let d = self?.recorder.activeDraft else { return }
            self?.recorder.deleteDraft(d.id)
        }
        let lastSession = recorder.session ?? recorder.sessions.first
        let export = UIAction(title: "Export Last Session as HAR", image: UIImage(systemName: "square.and.arrow.up"),
                              attributes: lastSession == nil ? .disabled : []) { [weak self] _ in
            guard let self, let s = lastSession else { return }
            self.exportHAR(s, source: self.menuButton)
        }

        let exportDraft = UIAction(title: "Export Draft as Text", image: UIImage(systemName: "doc.plaintext"),
                                   attributes: recorder.activeDraft == nil ? .disabled : []) { [weak self] _ in
            guard let self, let d = self.recorder.activeDraft else { return }
            PlaygroundExport.share(PlaygroundExport.draftText(d), name: "draft-" + d.name, from: self, source: self.menuButton)
        }
        let exportText = UIAction(title: "Export Last Session as Text", image: UIImage(systemName: "doc.plaintext"),
                                  attributes: lastSession == nil ? .disabled : []) { [weak self] _ in
            guard let self, let s = lastSession else { return }
            self.exportSessionText(s, source: self.menuButton)
        }

        let exportDraftBundle = UIAction(title: "Export Draft Bundle (re-importable)", image: UIImage(systemName: "shippingbox"),
                                         attributes: recorder.activeDraft == nil ? .disabled : []) { [weak self] _ in
            guard let self, let d = self.recorder.activeDraft, let data = PlaygroundImport.bundle(draft: d) else { return }
            PlaygroundImport.share(data, name: "draft-" + d.name, from: self, source: self.menuButton)
        }
        let exportSessionBundle = UIAction(title: "Export Last Session Bundle", image: UIImage(systemName: "shippingbox"),
                                           attributes: lastSession == nil ? .disabled : []) { [weak self] _ in
            guard let self, let s = lastSession else { return }
            let latest = self.recorder.sessions.first { $0.id == s.id } ?? s
            guard let data = PlaygroundImport.bundle(session: latest) else { return }
            PlaygroundImport.share(data, name: "session-" + latest.name, from: self, source: self.menuButton)
        }
        let importAction = UIAction(title: "Import Draft / Session / Recipe…", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
            self?.presentImporter()
        }

        let scanLast = UIAction(title: "Scan Last Session for Rules", image: UIImage(systemName: "wand.and.stars"),
                                attributes: lastSession == nil ? .disabled : []) { [weak self] _ in
            guard let self, let s = lastSession else { return }
            self.scan(s)
        }

        let autofill = UIAction(title: "Auto-fill Rules for All Steps", image: UIImage(systemName: "wand.and.stars"),
                                attributes: recorder.activeDraft == nil ? .disabled : []) { [weak self] _ in
            guard let self, let d = self.recorder.activeDraft else { return }
            let model = self.editorModel(for: d)
            Task { @MainActor in
                let n = await model.autoFill()
                model.save()
                UINotificationFeedbackGenerator().notificationOccurred(n > 0 ? .success : .warning)
                let alert = UIAlertController(title: "Auto-fill",
                                              message: n > 0 ? "Applied \(n) suggestion(s). Open a step to review its preview."
                                                             : "Nothing recognizable to fill in.",
                                              preferredStyle: .alert)
                if n > 0 {
                    alert.addAction(UIAlertAction(title: "Preview Addon", style: .default) { _ in
                        StremioPreview.show(StremioPreview.editorSource(for: model), from: self)
                    })
                }
                alert.addAction(UIAlertAction(title: "Close", style: .cancel))
                self.present(alert, animated: true)
            }
        }

        let preview = UIAction(title: "Preview Addon (Stremio-style)", image: UIImage(systemName: "play.rectangle.on.rectangle"),
                               attributes: recorder.activeDraft == nil ? .disabled : []) { [weak self] _ in
            guard let self, let d = self.recorder.activeDraft else { return }
            StremioPreview.show(StremioPreview.editorSource(for: self.editorModel(for: d)), from: self)
        }

        menuButton.menu = UIMenu(children: [
            UIMenu(title: "", options: .displayInline, children: [assets, replay]),
            UIMenu(title: "Drafts", image: UIImage(systemName: "doc.text"), children: draftActions + [newDraft, rename, delete]),
            scanLast,
            autofill,
            preview,
            WorkerExport.savedRecipesMenu(from: self, sourceView: menuButton),
            importAction,
            UIMenu(title: "Export", image: UIImage(systemName: "square.and.arrow.up"),
                   children: [exportDraftBundle, exportSessionBundle, exportDraft, exportText, export])
        ])
    }

    // MARK: Actions

    private func toggleRecording() {
        if recorder.isRecording {
            recorder.stopRecording()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            return
        }
        if recorder.isPrivateTab {
            InspectorUI.alert("Private tab",
                              "Recording writes cookies and tokens to disk, so it is disabled in private tabs.",
                              from: self)
            return
        }
        Task { @MainActor in
            let ok = await recorder.startRecording()
            if ok {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            } else {
                InspectorUI.alert("Can't record", "There is no active web page to record.", from: self)
            }
        }
    }

    /// Smart Scan: finds Helper / Search / Catalog / Meta / Streams in a recording and builds a draft.
    private func scan(_ s: RecordingSession) {
        PlaygroundScan.run(s, from: self) { [weak self] report in
            guard let self, !report.found.isEmpty else { return }
            self.mode = .draft
            self.segment.selectedSegmentIndex = 0
            self.refresh()
        }
    }

    private func presentImporter() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    private func exportSessionText(_ s: RecordingSession, source: UIView) {
        let latest = recorder.sessions.first { $0.id == s.id } ?? s
        PlaygroundExport.share(PlaygroundExport.sessionText(latest), name: "session-" + latest.name, from: self, source: source)
    }

    private func exportHAR(_ s: RecordingSession, source: UIView) {
        let stamp = Int(s.created.timeIntervalSince1970)
        InspectorExport.share(data: recorder.exportHAR(s), filename: "session-\(stamp).har", from: self, source: source)
    }

    private func prompt(title: String, text: String, onDone: @escaping (String) -> Void) {
        let ac = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        ac.addTextField { $0.text = text; $0.clearButtonMode = .whileEditing; $0.autocapitalizationType = .sentences }
        ac.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        ac.addAction(UIAlertAction(title: "Save", style: .default) { _ in
            let v = (ac.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty { onDone(v) }
        })
        present(ac, animated: true)
    }
}

// MARK: - Table

extension PlaygroundPanelViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        mode == .draft ? steps.count : sessions.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.backgroundColor = .clear
        cell.selectedBackgroundView = { let v = UIView(); v.backgroundColor = theme.raised; return v }()
        var content = UIListContentConfiguration.subtitleCell()
        content.textProperties.color = theme.text
        content.textProperties.font = .systemFont(ofSize: 14, weight: .semibold)
        content.secondaryTextProperties.color = theme.secondaryText
        content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        content.secondaryTextProperties.numberOfLines = 2
        content.imageProperties.tintColor = theme.accent

        switch mode {
        case .draft:
            let step = steps[indexPath.row]
            let ex = step.exchange
            content.text = step.title
            content.secondaryText = "\(ex.method)  \(ex.host)\(path(of: ex.url))  ·  \(ex.status.map(String.init) ?? "—")"
            content.image = UIImage(systemName: step.role.symbol)
        case .sessions:
            let s = sessions[indexPath.row]
            let live = recorder.isRecording && recorder.session?.id == s.id
            content.text = s.name
            content.secondaryText = "\(s.exchanges.count) requests  ·  \(live ? "recording…" : (s.ended != nil ? "saved" : "interrupted"))"
            content.image = UIImage(systemName: live ? "record.circle" : "tray.full")
            content.imageProperties.tintColor = live ? theme.error : theme.accent
        }
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch mode {
        case .draft:
            guard let draft = recorder.activeDraft, steps.indices.contains(indexPath.row) else { return }
            editStep(steps[indexPath.row], in: draft)
        case .sessions:
            navigationController?.pushViewController(PlaygroundSessionViewController(sessionID: sessions[indexPath.row].id), animated: true)
        }
    }

    func tableView(_ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard mode == .sessions, sessions.indices.contains(indexPath.row) else { return nil }
        let s = sessions[indexPath.row]
        let action = UIContextualAction(style: .normal, title: "Scan") { [weak self] _, _, done in
            self?.scan(s)
            done(true)
        }
        action.image = UIImage(systemName: "wand.and.stars")
        action.backgroundColor = theme.accent
        return UISwipeActionsConfiguration(actions: [action])
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, done in
            guard let self else { return done(false) }
            switch self.mode {
            case .draft:
                if let d = self.recorder.activeDraft { self.recorder.removeStep(draft: d.id, step: self.steps[indexPath.row].id) }
            case .sessions:
                self.recorder.deleteSession(self.sessions[indexPath.row].id)
            }
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        switch mode {
        case .draft:
            guard let draft = recorder.activeDraft, steps.indices.contains(indexPath.row) else { return nil }
            let step = steps[indexPath.row]
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return nil }
                let roles = UIMenu(title: "Role", image: UIImage(systemName: "tag"), children: StepRole.allCases.map { role in
                    UIAction(title: role.title, image: UIImage(systemName: role.symbol), state: role == step.role ? .on : .off) { _ in
                        self.recorder.setRole(draft: draft.id, step: step.id, role: role)
                    }
                })
                let rename = UIAction(title: "Rename", image: UIImage(systemName: "pencil")) { _ in
                    self.prompt(title: "Rename Step", text: step.title) { self.recorder.renameStep(draft: draft.id, step: step.id, to: $0) }
                }
                let curl = UIAction(title: "Copy as cURL", image: UIImage(systemName: "terminal")) { _ in
                    UIPasteboard.general.string = self.recorder.networkEntry(for: step.exchange).curlCommand
                }
                let remove = UIAction(title: "Remove", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self.recorder.removeStep(draft: draft.id, step: step.id)
                }
                let edit = UIAction(title: "Edit Extraction…", image: UIImage(systemName: "slider.horizontal.3")) { _ in
                    self.editStep(step, in: draft)
                }
                return UIMenu(children: [edit, roles, rename, curl, remove])
            }
        case .sessions:
            guard sessions.indices.contains(indexPath.row) else { return nil }
            let s = sessions[indexPath.row]
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return nil }
                let export = UIAction(title: "Export HAR", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    self.exportHAR(s, source: tableView)
                }
                let delete = UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self.recorder.deleteSession(s.id)
                }
                let scan = UIAction(title: "Extract Rules (Smart Scan)", image: UIImage(systemName: "wand.and.stars")) { _ in
                    self.scan(s)
                }
                let text = UIAction(title: "Export as Text", image: UIImage(systemName: "doc.plaintext")) { _ in
                    self.exportSessionText(s, source: tableView)
                }
                return UIMenu(children: [scan, text, export, delete])
            }
        }
    }

    private func path(of url: String) -> String {
        guard let u = URL(string: url) else { return "" }
        let p = u.path.isEmpty ? "/" : u.path
        return p.count > 48 ? String(p.prefix(48)) + "…" : p
    }
}

// MARK: - Session browser

/// Lists every exchange of one recording. Tap = full details; long-press = pin as a step.
@MainActor
final class PlaygroundSessionViewController: InspectorDetailViewController, UITableViewDataSource, UITableViewDelegate {

    private let sessionID: UUID
    private let recorder = PlaygroundRecorder.shared
    private let table = UITableView(frame: .zero, style: .plain)
    private var cancellable: AnyCancellable?
    private lazy var coalescer = Coalescer { [weak self] in self?.table.reloadData() }

    init(sessionID: UUID) {
        self.sessionID = sessionID
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var session: RecordingSession? {
        (recorder.session?.id == sessionID ? recorder.session : nil) ?? recorder.sessions.first { $0.id == sessionID }
    }
    private var exchanges: [RecordedExchange] { session?.exchanges ?? [] }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = session?.name ?? "Session"

        table.translatesAutoresizingMaskIntoConstraints = false
        table.backgroundColor = .clear
        table.separatorColor = theme.separator.withAlphaComponent(0.5)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 56
        table.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let shareItem = UIBarButtonItem(
            title: nil, image: UIImage(systemName: "square.and.arrow.up"),
            primaryAction: UIAction { [weak self] _ in
                guard let self, let s = self.session else { return }
                let stamp = Int(s.created.timeIntervalSince1970)
                InspectorExport.share(data: self.recorder.exportHAR(s), filename: "session-\(stamp).har", from: self, source: self.table)
            }, menu: nil)

        let scanItem = UIBarButtonItem(title: nil, image: UIImage(systemName: "wand.and.stars"),
                                       primaryAction: UIAction { [weak self] _ in
            guard let self, let s = self.session else { return }
            PlaygroundScan.run(s, from: self) { report in
                guard !report.found.isEmpty else { return }
                (self.navigationController?.viewControllers.first { $0 is PlaygroundPanelViewController }
                    as? PlaygroundPanelViewController)?.showDraftOnAppear = true
            }
        }, menu: nil)
        navigationItem.rightBarButtonItems = [shareItem, scanItem]
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        cancellable = recorder.objectWillChange.sink { [weak self] _ in self?.coalescer.fire() }
        table.reloadData()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cancellable = nil
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { exchanges.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.backgroundColor = .clear
        let ex = exchanges[indexPath.row]
        var c = UIListContentConfiguration.subtitleCell()
        c.text = ex.displayName
        c.textProperties.color = ex.error != nil || (ex.status ?? 0) >= 400 ? theme.error : theme.text
        c.textProperties.font = .systemFont(ofSize: 14, weight: .semibold)
        let kind = ex.kind == "xhr" ? "XHR" : ex.kind
        c.secondaryText = "\(ex.method)  ·  \(ex.status.map(String.init) ?? "—")  ·  \(kind)  ·  \(ex.host)" + (ex.notes.isEmpty ? "" : "  ⚠︎")
        c.secondaryTextProperties.color = theme.secondaryText
        c.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        c.secondaryTextProperties.numberOfLines = 2
        c.image = UIImage(systemName: ex.kind == "document" ? "doc.text" : (ex.kind == "resource" ? "photo" : "arrow.left.arrow.right"))
        c.imageProperties.tintColor = theme.accent
        cell.contentConfiguration = c
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let entry = recorder.networkEntry(for: exchanges[indexPath.row])
        navigationController?.pushViewController(NetworkDetailViewController(entry: entry), animated: true)
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard exchanges.indices.contains(indexPath.row) else { return nil }
        let ex = exchanges[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let pin = UIMenu(title: "Pin as Step", image: UIImage(systemName: "pin"), children: StepRole.allCases.map { role in
                UIAction(title: role.title, image: UIImage(systemName: role.symbol)) { _ in
                    self.recorder.pin(exchange: ex, role: role)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            })
            let curl = UIAction(title: "Copy as cURL", image: UIImage(systemName: "terminal")) { _ in
                UIPasteboard.general.string = self.recorder.networkEntry(for: ex).curlCommand
            }
            let url = UIAction(title: "Copy URL", image: UIImage(systemName: "link")) { _ in
                UIPasteboard.general.string = ex.url
            }
            return UIMenu(children: [pin, curl, url])
        }
    }
}

// MARK: - Pin menu shared by the Network panel's row menu and detail screen

enum PlaygroundPin {
    /// "Pin as Step ▸ Search / Catalog / Meta / Streams / Helper".
    /// Works with or without a running recording: the step embeds its own enriched copy.
    static func menu(for entry: NetworkEntry, onPinned: ((StepRole, Bool) -> Void)? = nil) -> UIMenu {
        UIMenu(title: "Pin as Step", image: UIImage(systemName: "pin"), children: StepRole.allCases.map { role in
            UIAction(title: role.title, image: UIImage(systemName: role.symbol)) { _ in
                Task { @MainActor in
                    let step = await PlaygroundRecorder.shared.pin(entry: entry, role: role)
                    UINotificationFeedbackGenerator().notificationOccurred(step != nil ? .success : .error)
                    onPinned?(role, step != nil)
                }
            }
        })
    }
}

// MARK: - Smart Scan entry point (Sessions)

@MainActor
enum PlaygroundScan {
    private static var running = false

    /// Analyses one recording, lets you review the picks, then builds a verified draft
    /// (Helper, Search, Catalog, Meta, Streams) with rules, variables and chaining.
    static func run(_ session: RecordingSession, from vc: UIViewController,
                    done: @escaping (StepEditorHelper.Report) -> Void) {
        let recorder = PlaygroundRecorder.shared
        guard !running else { return }
        if recorder.isRecording, recorder.session?.id == session.id {
            InspectorUI.alert("Still recording", "Stop the recording first, then scan it.", from: vc)
            return
        }
        let latest = recorder.sessions.first { $0.id == session.id } ?? session
        guard !latest.exchanges.isEmpty else {
            InspectorUI.alert("Empty session", "This recording has no requests to analyse.", from: vc)
            return
        }

        running = true
        Task { @MainActor in
            guard let plan = await StepEditorHelper.analyze(session: latest, recorder: recorder) else {
                running = false
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                InspectorUI.alert("Smart Scan", "No steps found. Browse the site (list, search, a title, an episode) while recording.", from: vc)
                return
            }

            // No navigation stack to show a review in: build with the best picks.
            guard let nav = vc.navigationController else {
                let report = await StepEditorHelper.build(plan: plan, choices: plan.defaults, recorder: recorder)
                running = false
                finish(report, presenter: vc)
                done(report)
                return
            }

            running = false
            let review = ScanReviewViewController(plan: plan) { choices in
                guard !running else { return }
                running = true
                Task { @MainActor in
                    let report = await StepEditorHelper.build(plan: plan, choices: choices, recorder: recorder)
                    running = false
                    let panel = nav.viewControllers.first { $0 is PlaygroundPanelViewController } ?? vc
                    (panel as? PlaygroundPanelViewController)?.showDraftOnAppear = !report.found.isEmpty
                    nav.popToViewController(panel, animated: true)
                    try? await Task.sleep(for: .milliseconds(400))
                    finish(report, presenter: panel)
                    done(report)
                }
            }
            nav.pushViewController(review, animated: true)
        }
    }

    private static func finish(_ report: StepEditorHelper.Report, presenter: UIViewController) {
        let clean = !report.found.isEmpty && !report.verified.values.contains(.failed)
        UINotificationFeedbackGenerator().notificationOccurred(clean ? .success : .warning)
        let tail = report.found.isEmpty ? "" : "\n\nOpen the Draft tab and tap a step to review or fix it."
        let alert = UIAlertController(title: "Smart Scan", message: report.summary + tail, preferredStyle: .alert)
        if let model = report.model, !report.found.isEmpty {
            alert.addAction(UIAlertAction(title: "Preview Addon", style: .default) { _ in
                StremioPreview.show(StremioPreview.editorSource(for: model), from: presenter)
            })
        }
        alert.addAction(UIAlertAction(title: "Close", style: .cancel))
        presenter.present(alert, animated: true)
    }
}

// MARK: - Import picker

extension PlaygroundPanelViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))   // let the picker finish dismissing
            do {
                let outcome = try PlaygroundImport.run(url: url, recorder: recorder)
                mode = outcome.isSession ? .sessions : .draft
                segment.selectedSegmentIndex = mode.rawValue
                refresh()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                InspectorUI.alert("Imported", outcome.message, from: self)
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                InspectorUI.alert("Can't import", (error as? LocalizedError)?.errorDescription ?? error.localizedDescription, from: self)
            }
        }
    }
}
