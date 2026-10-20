//
//  ClipboardViewController.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  ClipboardViewController.swift
//  Grim
//
//  Cloud Clipboard screen. Pushed from RScod's Options menu ("Cloud Clipboard").
//    • Notes sorted pinned-first then newest, search field, folder filter chips
//    • Tap a note → opens it expanded (selectable text, grows for long notes); Copy All is in that sheet
//    • "+" adds a note; long-press a note for Edit / Pin / Move / Delete; swipe to Pin or Delete
//      (all writes are single-note calls through ClipboardStore → the Worker merges them)
//    • Fetches: screen appeared · app returns to foreground · pull-to-refresh (no polling)
//    • Offline: keeps showing the cached copy; the status line says so
//    • Login: small bottom sheet (reuses RSCodSheetViewController); password never stored
//

import UIKit
import Combine

// MARK: - ClipboardViewController

final class ClipboardViewController: UIViewController,
    UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating {

    private let store = ClipboardStore.shared
    private var bag = Set<AnyCancellable>()

    private var items: [ClipEntry] = []
    private var folderNames: [String: String] = [:]

    // UI
    private let tableView   = UITableView(frame: .zero, style: .plain)
    private let chipScroll  = UIScrollView()
    private let chipStack   = UIStackView()
    private var chipHeight: NSLayoutConstraint!
    private let statusLabel = UILabel()
    private let searchController = UISearchController(searchResultsController: nil)

    private let emptyContainer = UIView()
    private let emptyTitle     = UILabel()
    private let emptySub       = UILabel()
    private let emptyButton    = UIButton(type: .system)

    private let toastLabel = InsetLabel()
    private var toastHide: DispatchWorkItem?

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Clipboard"
        navigationItem.largeTitleDisplayMode = .never

        view.backgroundColor = CODDS.bgPrimary
        let bg = CODDS.makeBackground()
        bg.frame = view.bounds
        view.insertSubview(bg, at: 0)

        buildNavigation()
        buildLayout()
        bind()
        rebuildChips()
        updateStatusLabel()
        updateEmptyState()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // viewDidAppear (not Will) so a login sheet never collides with the push transition.
        Task { [self] in await store.refresh() }
        updateStatusLabel()
    }

    // MARK: Navigation

    private func buildNavigation() {
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        let bar = searchController.searchBar
        bar.placeholder = "Search notes"
        bar.searchBarStyle = .minimal
        bar.tintColor = CODDS.accent
        bar.autocapitalizationType = .none
        let tf = bar.searchTextField
        tf.textColor = CODDS.textPrimary
        tf.backgroundColor = CODDS.groupFill
        tf.leftView?.tintColor = CODDS.textMuted
        tf.attributedPlaceholder = NSAttributedString(
            string: "Search notes", attributes: [.foregroundColor: CODDS.textMuted])
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true

        let menu = UIMenu(children: [
            UIAction(title: "Refresh Now", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
                self?.manualRefresh()
            },
            UIAction(title: "Sign Out",
                     image: UIImage(systemName: "rectangle.portrait.and.arrow.right"),
                     attributes: .destructive) { [weak self] _ in
                self?.confirmSignOut()
            },
        ])
        let menuButton = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: menu)
        let addButton = UIBarButtonItem(image: UIImage(systemName: "plus"),
                                        primaryAction: UIAction { [weak self] _ in
            self?.presentEditor(editing: nil)
        })
        navigationItem.rightBarButtonItems = [menuButton, addButton]   // first = rightmost
    }

    // MARK: Layout

    private func buildLayout() {
        // Folder chips
        chipScroll.showsHorizontalScrollIndicator = false
        chipScroll.translatesAutoresizingMaskIntoConstraints = false
        chipStack.axis = .horizontal
        chipStack.spacing = 8
        chipStack.alignment = .center
        chipStack.translatesAutoresizingMaskIntoConstraints = false
        chipScroll.addSubview(chipStack)

        // Status line
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = CODDS.textMuted
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        // Table
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.keyboardDismissMode = .onDrag
        tableView.showsVerticalScrollIndicator = false
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 92
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(ClipNoteCell.self, forCellReuseIdentifier: ClipNoteCell.reuseID)
        let refresh = UIRefreshControl()
        refresh.tintColor = CODDS.accent
        refresh.addAction(UIAction { [weak self] _ in self?.pullToRefresh() }, for: .valueChanged)
        tableView.refreshControl = refresh

        // Empty state
        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(
            systemName: "doc.on.clipboard",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 46, weight: .light)))
        icon.tintColor = CODDS.textMuted
        icon.contentMode = .scaleAspectFit
        emptyTitle.font = .systemFont(ofSize: 18, weight: .semibold)
        emptyTitle.textColor = CODDS.textSecond
        emptyTitle.textAlignment = .center
        emptySub.font = .systemFont(ofSize: 14)
        emptySub.textColor = CODDS.textMuted
        emptySub.numberOfLines = 0
        emptySub.textAlignment = .center
        var btnCfg = UIButton.Configuration.filled()
        btnCfg.title = "Sign In"
        btnCfg.baseBackgroundColor = CODDS.accent
        btnCfg.baseForegroundColor = .white
        btnCfg.cornerStyle = .large
        btnCfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 26, bottom: 10, trailing: 26)
        emptyButton.configuration = btnCfg
        emptyButton.addAction(UIAction { [weak self] _ in self?.manualRefresh() }, for: .touchUpInside)
        let emptyStack = UIStackView(arrangedSubviews: [icon, emptyTitle, emptySub, emptyButton])
        emptyStack.axis = .vertical
        emptyStack.spacing = 10
        emptyStack.alignment = .center
        emptyStack.setCustomSpacing(16, after: emptySub)
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.addSubview(emptyStack)

        // Toast
        toastLabel.insets = UIEdgeInsets(top: 9, left: 18, bottom: 9, right: 18)
        toastLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        toastLabel.textColor = CODDS.success
        toastLabel.backgroundColor = CODDS.bgElevated
        toastLabel.layer.cornerRadius = 16
        toastLabel.layer.borderWidth = 1
        toastLabel.layer.borderColor = CODDS.success.withAlphaComponent(0.25).cgColor
        toastLabel.clipsToBounds = true
        toastLabel.alpha = 0
        toastLabel.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(tableView)
        view.addSubview(chipScroll)
        view.addSubview(statusLabel)
        view.addSubview(emptyContainer)
        view.addSubview(toastLabel)

        chipHeight = chipScroll.heightAnchor.constraint(equalToConstant: 44)
        let safe = view.safeAreaLayoutGuide

        NSLayoutConstraint.activate([
            chipScroll.topAnchor.constraint(equalTo: safe.topAnchor),
            chipScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            chipScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            chipHeight,

            chipStack.topAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.topAnchor),
            chipStack.bottomAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.bottomAnchor),
            chipStack.leadingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.leadingAnchor, constant: 16),
            chipStack.trailingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.trailingAnchor, constant: -16),
            chipStack.heightAnchor.constraint(equalTo: chipScroll.frameLayoutGuide.heightAnchor),

            statusLabel.topAnchor.constraint(equalTo: chipScroll.bottomAnchor, constant: 2),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            tableView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 4),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyContainer.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
            emptyContainer.widthAnchor.constraint(lessThanOrEqualToConstant: 300),
            emptyStack.topAnchor.constraint(equalTo: emptyContainer.topAnchor),
            emptyStack.bottomAnchor.constraint(equalTo: emptyContainer.bottomAnchor),
            emptyStack.leadingAnchor.constraint(equalTo: emptyContainer.leadingAnchor),
            emptyStack.trailingAnchor.constraint(equalTo: emptyContainer.trailingAnchor),

            toastLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastLabel.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -16),
        ])
    }

    // MARK: Bindings
    // Sinks hop to the main queue so `store.<property>` has its new value by the time we read it
    // (@Published emits in willSet).

    private func bind() {
        store.$visibleEntries
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in
                guard let self else { return }
                self.items = list
                self.tableView.reloadData()
                self.updateStatusLabel()
                self.updateEmptyState()
            }
            .store(in: &bag)

        store.$folders
            .receive(on: DispatchQueue.main)
            .sink { [weak self] folders in
                guard let self else { return }
                self.folderNames = Dictionary(folders.map { ($0.id, $0.name) },
                                              uniquingKeysWith: { first, _ in first })
                self.rebuildChips()
                self.tableView.reloadData()
            }
            .store(in: &bag)

        store.$selectedFolderID
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildChips(); self?.updateEmptyState() }
            .store(in: &bag)

        store.$status.combineLatest(store.$lastSync)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in self?.updateStatusLabel(); self?.updateEmptyState() }
            .store(in: &bag)

        store.$loginPrompt
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] prompt in self?.presentLogin(prompt) }
            .store(in: &bag)

        NotificationCenter.default
            .publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in
                guard let self, self.viewIfLoaded?.window != nil else { return }
                Task { await self.store.refresh() }
            }
            .store(in: &bag)
    }

    // MARK: Search

    func updateSearchResults(for searchController: UISearchController) {
        store.searchText = searchController.searchBar.text ?? ""
    }

    // MARK: Folder chips

    private func rebuildChips() {
        let folders = store.folders
        chipHeight.constant = folders.isEmpty ? 0 : 44
        chipScroll.isHidden = folders.isEmpty
        chipStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !folders.isEmpty else { return }

        chipStack.addArrangedSubview(makeChip("All", id: nil))
        chipStack.addArrangedSubview(makeChip("Main", id: ""))
        for f in folders {
            chipStack.addArrangedSubview(makeChip(f.name.isEmpty ? "Folder" : f.name, id: f.id))
        }
    }

    private func makeChip(_ title: String, id: String?) -> UIButton {
        let selected = store.selectedFolderID == id
        var cfg = UIButton.Configuration.plain()
        cfg.title = title
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
        cfg.baseForegroundColor = selected ? CODDS.accent : CODDS.textSecond
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 13, weight: .medium)
            return a
        }
        let b = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.store.selectedFolderID = id
        })
        b.layer.cornerRadius = 10
        b.layer.borderWidth = 1
        b.backgroundColor  = selected ? CODDS.accent.withAlphaComponent(0.18) : CODDS.bgInput
        b.layer.borderColor = (selected ? CODDS.accent.withAlphaComponent(0.4) : CODDS.border).cgColor
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 32).isActive = true
        return b
    }

    // MARK: Status + empty state

    private func updateStatusLabel() {
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .abbreviated
        let when = store.lastSync.map { rel.localizedString(for: $0, relativeTo: Date()) }
        let count = items.count == 1 ? "1 note" : "\(items.count) notes"

        var color = CODDS.textMuted
        let text: String
        switch store.status {
        case .syncing:
            text = "Syncing…"
        case .synced, .idle:
            text = when.map { "Synced \($0) · \(count)" } ?? "Not synced yet"
        case .offline:
            color = CODDS.cod
            text = "Offline · saved copy" + (when.map { " from \($0)" } ?? "") + " · \(count)"
        case .signedOut:
            color = CODDS.cod
            text = items.isEmpty ? "Signed out"
                                 : "Signed out · saved copy" + (when.map { " from \($0)" } ?? "")
        }
        statusLabel.text = text
        statusLabel.textColor = color
    }

    private func updateEmptyState() {
        emptyContainer.isHidden = !items.isEmpty
        guard items.isEmpty else { return }
        emptyButton.isHidden = true

        if store.entries.isEmpty {
            switch store.status {
            case .signedOut:
                emptyTitle.text = "Sign in required"
                emptySub.text = "Sign in with your RS Toolkit account to load your notes."
                emptyButton.isHidden = false
            case .idle, .syncing:
                emptyTitle.text = "Loading…"
                emptySub.text = ""
            case .offline:
                emptyTitle.text = "Can't reach the server"
                emptySub.text = "Pull down to try again."
            case .synced:
                emptyTitle.text = "No notes yet"
                emptySub.text = "Tap + to add one. Notes from the website show up here too."
            }
        } else {
            emptyTitle.text = "No matching notes"
            emptySub.text = "Try a different search or folder."
        }
    }

    // MARK: Refresh / sign out

    private func pullToRefresh() {
        Task { [self] in
            await store.refresh(force: true)
            tableView.refreshControl?.endRefreshing()
        }
    }

    private func manualRefresh() {
        Task { [self] in await store.refresh(force: true) }
    }

    private func confirmSignOut() {
        let alert = UIAlertController(
            title: "Sign Out?",
            message: "Removes your login and the saved copy of your notes from this device.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Sign Out", style: .destructive) { [weak self] _ in
            self?.store.signOut()
            self?.showToast("Signed out")
        })
        present(alert, animated: true)
    }

    // MARK: Login sheet

    private func presentLogin(_ prompt: ClipboardStore.LoginPrompt) {
        guard viewIfLoaded?.window != nil, presentedViewController == nil else {
            store.resolveLogin(success: false)
            return
        }
        let store = self.store
        let sheet = ClipboardLoginSheetViewController(
            message: prompt.message,
            prefillUser: prompt.lastUser,
            submit: { user, pass in
                do {
                    try await store.login(user: user, pass: pass)
                    return nil
                } catch ClipboardAPIError.invalidCredentials {
                    return "Wrong username or password."
                } catch {
                    return "Couldn't reach the server. Check your connection."
                }
            },
            onFinish: { signedIn in store.resolveLogin(success: signedIn) })
        presentOverlay(sheet)
    }

    private func presentOverlay(_ sheet: RSCodSheetViewController) {
        sheet.modalPresentationStyle = .overFullScreen
        sheet.modalTransitionStyle   = .crossDissolve
        present(sheet, animated: false) { sheet.animateIn() }
    }

    // MARK: Editor / note actions

    private func presentEditor(editing entry: ClipEntry?) {
        guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        let store = self.store
        // New notes start in the folder you're currently filtering by.
        let defaultFolder = entry?.folderId ?? store.selectedFolderID ?? ""
        let sheet = ClipboardEditorSheetViewController(
            editing: entry,
            folders: store.folders,
            defaultFolderId: defaultFolder,
            save: { [weak self] draft in
                do {
                    if let entry {
                        try await store.updateNote(id: entry.id, title: draft.title, text: draft.text,
                                                   folderId: draft.folderId, pinned: draft.pinned)
                    } else {
                        try await store.createNote(title: draft.title, text: draft.text,
                                                   folderId: draft.folderId, pinned: draft.pinned)
                    }
                    self?.showToast(entry == nil ? "Saved ✓" : "Updated ✓")
                    return nil
                } catch {
                    return ClipboardStore.userMessage(for: error)
                }
            })
        presentOverlay(sheet)
    }

    private func copy(_ entry: ClipEntry) {
        let text = entry.copyText
        guard !text.isEmpty else { showToast("Nothing to copy", isError: true); return }
        UIPasteboard.general.string = text
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showToast("Copied ✓")
    }

    private func setPinned(_ entry: ClipEntry, _ pinned: Bool) {
        Task { [self] in
            do { try await store.setPinned(id: entry.id, pinned: pinned) }
            catch { showToast(ClipboardStore.userMessage(for: error), isError: true) }
        }
    }

    private func move(_ entry: ClipEntry, to folderId: String) {
        guard entry.folderId != folderId else { return }
        Task { [self] in
            do { try await store.moveNote(id: entry.id, toFolder: folderId) }
            catch { showToast(ClipboardStore.userMessage(for: error), isError: true) }
        }
    }

    private func confirmDelete(_ entry: ClipEntry, completion: ((Bool) -> Void)? = nil) {
        let alert = UIAlertController(title: "Delete note?",
                                      message: "This also removes it from the website.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completion?(false) })
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            completion?(true)
            guard let self else { return }
            Task { [self] in
                do { try await self.store.deleteNote(id: entry.id) }
                catch { self.showToast(ClipboardStore.userMessage(for: error), isError: true) }
            }
        })
        present(alert, animated: true)
    }

    // MARK: Toast

    private func showToast(_ message: String, isError: Bool = false) {
        toastHide?.cancel()
        toastLabel.text = message
        let tint = isError ? CODDS.danger : CODDS.success
        toastLabel.textColor = tint
        toastLabel.layer.borderColor = tint.withAlphaComponent(0.25).cgColor
        UIView.animate(withDuration: 0.2) { self.toastLabel.alpha = 1 }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.3) { self?.toastLabel.alpha = 0 }
        }
        toastHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (isError ? 3.0 : 1.8), execute: work)
    }

    // MARK: UITableViewDataSource / Delegate

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ClipNoteCell.reuseID,
                                                 for: indexPath) as! ClipNoteCell
        let entry = items[indexPath.row]
        let folder = entry.folderId.isEmpty ? nil : folderNames[entry.folderId]
        cell.configure(with: entry, folderName: folder)
        cell.onCopy = { [weak self] in self?.copy(entry) }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard items.indices.contains(indexPath.row) else { return }
        presentDetail(items[indexPath.row])
    }

    private func presentDetail(_ entry: ClipEntry) {
        guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        let sheet = ClipboardDetailSheetViewController(
            entry: entry,
            onCopy: { [weak self] in self?.copy(entry) },
            onEdit: { [weak self] in self?.presentEditor(editing: entry) })
        presentOverlay(sheet)
    }

    // MARK: Row actions

    func tableView(_ tableView: UITableView,
                   leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard items.indices.contains(indexPath.row) else { return nil }
        let entry = items[indexPath.row]
        let pin = UIContextualAction(style: .normal, title: entry.pinned ? "Unpin" : "Pin") { [weak self] _, _, done in
            self?.setPinned(entry, !entry.pinned)
            done(true)
        }
        pin.image = UIImage(systemName: entry.pinned ? "pin.slash.fill" : "pin.fill")
        pin.backgroundColor = CODDS.accent
        return UISwipeActionsConfiguration(actions: [pin])
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard items.indices.contains(indexPath.row) else { return nil }
        let entry = items[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, done in
            // Ask first (the website does too); the row stays put if cancelled.
            self?.confirmDelete(entry) { confirmed in done(confirmed) }
        }
        delete.image = UIImage(systemName: "trash.fill")
        delete.backgroundColor = CODDS.danger
        let edit = UIContextualAction(style: .normal, title: "Edit") { [weak self] _, _, done in
            self?.presentEditor(editing: entry)
            done(true)
        }
        edit.image = UIImage(systemName: "pencil")
        edit.backgroundColor = CODDS.blue
        return UISwipeActionsConfiguration(actions: [delete, edit])
    }

    func tableView(_ tableView: UITableView,
                   contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard items.indices.contains(indexPath.row) else { return nil }
        let entry = items[indexPath.row]
        return UIContextMenuConfiguration(identifier: entry.id as NSString, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }

            let copy = UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { _ in self.copy(entry) }
            let edit = UIAction(title: "Edit", image: UIImage(systemName: "pencil")) { _ in
                self.presentEditor(editing: entry)
            }
            let pin = UIAction(title: entry.pinned ? "Unpin" : "Pin",
                               image: UIImage(systemName: entry.pinned ? "pin.slash" : "pin")) { _ in
                self.setPinned(entry, !entry.pinned)
            }
            var children: [UIMenuElement] = [copy, edit, pin]

            let folders = self.store.folders
            if !folders.isEmpty {
                var targets: [UIMenuElement] = [
                    UIAction(title: "Main", image: UIImage(systemName: "tray"),
                             state: entry.folderId.isEmpty ? .on : .off) { _ in self.move(entry, to: "") }
                ]
                for f in folders {
                    targets.append(UIAction(title: f.name.isEmpty ? "Folder" : f.name,
                                            image: UIImage(systemName: "folder"),
                                            state: entry.folderId == f.id ? .on : .off) { _ in
                        self.move(entry, to: f.id)
                    })
                }
                children.append(UIMenu(title: "Move to…", image: UIImage(systemName: "folder"), children: targets))
            }

            let delete = UIAction(title: "Delete", image: UIImage(systemName: "trash"),
                                  attributes: .destructive) { _ in self.confirmDelete(entry) }
            children.append(delete)
            return UIMenu(children: children)
        }
    }
}

// MARK: - ClipNoteCell

private final class ClipNoteCell: UITableViewCell {
    static let reuseID = "ClipNoteCell"

    private let card       = UIView()
    private let titleLabel = UILabel()
    private let bodyLabel  = UILabel()
    private let pinIcon    = UIImageView()
    private let folderPill = InsetLabel()
    private let timeLabel  = UILabel()
    private let copyButton = UIButton(type: .system)
    var onCopy: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none

        card.backgroundColor = CODDS.groupFill
        card.layer.cornerRadius = CODDS.radiusGroup
        card.layer.borderWidth = 1
        card.layer.borderColor = CODDS.border.cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = CODDS.textPrimary
        titleLabel.numberOfLines = 1

        bodyLabel.lineBreakMode = .byTruncatingTail

        pinIcon.image = UIImage(systemName: "pin.fill",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        pinIcon.tintColor = CODDS.accent
        pinIcon.setContentHuggingPriority(.required, for: .horizontal)

        folderPill.insets = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)
        folderPill.font = .systemFont(ofSize: 11, weight: .semibold)
        folderPill.textColor = CODDS.accent
        folderPill.backgroundColor = CODDS.accentDim
        folderPill.layer.cornerRadius = 8
        folderPill.layer.borderWidth = 1
        folderPill.layer.borderColor = CODDS.accentBorder.cgColor
        folderPill.clipsToBounds = true
        folderPill.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        timeLabel.font = .systemFont(ofSize: 11, weight: .medium)
        timeLabel.textColor = CODDS.textMuted
        timeLabel.textAlignment = .right
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let meta = UIStackView(arrangedSubviews: [pinIcon, folderPill, spacer, timeLabel])
        meta.axis = .horizontal
        meta.spacing = 8
        meta.alignment = .center

        let stack = UIStackView(arrangedSubviews: [titleLabel, bodyLabel, meta])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        // Fast-copy icon, vertically centred on the trailing edge.
        let iconCfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        copyButton.setImage(UIImage(systemName: "doc.on.doc", withConfiguration: iconCfg), for: .normal)
        copyButton.tintColor = CODDS.accent
        copyButton.backgroundColor = CODDS.accentDim
        copyButton.layer.cornerRadius = 10
        copyButton.layer.borderWidth = 1
        copyButton.layer.borderColor = CODDS.accentBorder.cgColor
        copyButton.addTarget(self, action: #selector(copyTapped), for: .touchUpInside)
        copyButton.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(copyButton)

        NSLayoutConstraint.activate([
            copyButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            copyButton.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            copyButton.widthAnchor.constraint(equalToConstant: 36),
            copyButton.heightAnchor.constraint(equalToConstant: 36),

            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: copyButton.leadingAnchor, constant: -10),
        ])
    }

    @objc private func copyTapped() {
        onCopy?()
        let cfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        copyButton.setImage(UIImage(systemName: "checkmark", withConfiguration: cfg), for: .normal)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            let icon = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            self?.copyButton.setImage(UIImage(systemName: "doc.on.doc", withConfiguration: icon), for: .normal)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(with entry: ClipEntry, folderName: String?) {
        let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Notes can be huge; only the first 400 characters ever fit in 3 lines anyway.
        let body = String(entry.text.prefix(400)).trimmingCharacters(in: .whitespacesAndNewlines)

        if title.isEmpty {
            titleLabel.isHidden = true
            bodyLabel.font = .systemFont(ofSize: 15, weight: .medium)
            bodyLabel.textColor = body.isEmpty ? CODDS.textMuted : CODDS.textPrimary
            bodyLabel.numberOfLines = 3
            bodyLabel.text = body.isEmpty ? "(empty note)" : body
            bodyLabel.isHidden = false
        } else {
            titleLabel.isHidden = false
            titleLabel.text = title
            bodyLabel.font = .systemFont(ofSize: 13)
            bodyLabel.textColor = CODDS.textSecond
            bodyLabel.numberOfLines = 2
            bodyLabel.text = body
            bodyLabel.isHidden = body.isEmpty
        }

        pinIcon.isHidden = !entry.pinned
        folderPill.isHidden = (folderName == nil)
        folderPill.text = folderName
        timeLabel.text = Self.format(entry.date)
        card.layer.borderColor = (entry.pinned ? CODDS.accent.withAlphaComponent(0.35)
                                               : CODDS.border).cgColor
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        let color = highlighted ? UIColor(white: 1, alpha: 0.10) : CODDS.groupFill
        if animated { UIView.animate(withDuration: 0.12) { self.card.backgroundColor = color } }
        else { card.backgroundColor = color }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short; return f
    }()
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("d MMM"); return f
    }()
    private static let fullFormatter: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("d MMM yyyy"); return f
    }()

    private static func format(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return timeFormatter.string(from: date) }
        if cal.isDate(date, equalTo: Date(), toGranularity: .year) { return dayFormatter.string(from: date) }
        return fullFormatter.string(from: date)
    }
}

// MARK: - InsetLabel

private final class InsetLabel: UILabel {
    var insets = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }

    override var intrinsicContentSize: CGSize {
        let s = super.intrinsicContentSize
        return CGSize(width: s.width + insets.left + insets.right,
                      height: s.height + insets.top + insets.bottom)
    }
}

// MARK: - Login sheet

/// Small bottom sheet built on RSCodSheetViewController (RSCodPopupHelper.swift).
/// Stays open while signing in so a wrong password can be corrected in place.
/// `onFinish` fires exactly once, when the sheet goes away (true only after a successful sign-in).
final class ClipboardLoginSheetViewController: RSCodSheetViewController, UITextFieldDelegate {

    private let message: String?
    private let prefillUser: String
    private let submit: @MainActor (_ user: String, _ pass: String) async -> String?   // error text or nil
    private let onFinish: @MainActor (_ signedIn: Bool) -> Void

    private var userField: UITextField!
    private var passField: UITextField!
    private let messageLabel = UILabel()
    private var signInButton: UIButton!

    private var signedIn = false
    private var finished = false
    private var isSubmitting = false

    init(message: String?,
         prefillUser: String,
         submit: @escaping @MainActor (String, String) async -> String?,
         onFinish: @escaping @MainActor (Bool) -> Void) {
        self.message = message
        self.prefillUser = prefillUser
        self.submit = submit
        self.onFinish = onFinish
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        build()
    }

    private func build() {
        contentStack.addArrangedSubview(makeHeader(title: "Cloud Clipboard",
                                                   subtitle: "Sign in with your RS Toolkit account"))
        contentStack.addArrangedSubview(padding(14))

        userField = makeInput(placeholder: "Username", text: prefillUser)
        userField.autocapitalizationType = .none
        userField.autocorrectionType = .no
        userField.textContentType = .username
        userField.returnKeyType = .next
        userField.delegate = self

        passField = makeInput(placeholder: "Password")
        passField.isSecureTextEntry = true
        passField.textContentType = .password
        passField.returnKeyType = .go
        passField.delegate = self

        let userBlock = UIStackView(arrangedSubviews: [makeFieldLabel("Username"), userField])
        userBlock.axis = .vertical
        userBlock.spacing = 6
        let passBlock = UIStackView(arrangedSubviews: [makeFieldLabel("Password"), passField])
        passBlock.axis = .vertical
        passBlock.spacing = 6

        contentStack.addArrangedSubview(hPadded(userBlock))
        contentStack.addArrangedSubview(padding(12))
        contentStack.addArrangedSubview(hPadded(passBlock))

        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.numberOfLines = 0
        setMessage(message, isError: false)
        contentStack.addArrangedSubview(padding(10))
        contentStack.addArrangedSubview(hPadded(messageLabel))
        contentStack.addArrangedSubview(padding(14))

        signInButton = makePrimaryButton(title: "Sign In", target: self, action: #selector(signInTapped))
        let row = UIStackView(arrangedSubviews: [
            makeCancelButton(target: self, action: #selector(cancelTapped)),
            signInButton,
        ])
        row.axis = .horizontal
        row.spacing = 10
        row.distribution = .fillEqually
        contentStack.addArrangedSubview(hPadded(row))
        contentStack.addArrangedSubview(padding(8))
    }

    private func setMessage(_ text: String?, isError: Bool) {
        messageLabel.text = text
        messageLabel.textColor = isError ? CODDS.danger : CODDS.textSecond
        messageLabel.isHidden = (text == nil)
    }

    @objc private func cancelTapped() { animateOut() }

    @objc private func signInTapped() {
        guard !isSubmitting else { return }
        let user = userField.text?.trimmingCharacters(in: .whitespaces) ?? ""
        let pass = passField.text ?? ""
        guard !user.isEmpty, !pass.isEmpty else {
            let empty = user.isEmpty ? userField! : passField!
            empty.layer.borderColor = CODDS.danger.cgColor
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { empty.layer.borderColor = CODDS.border.cgColor }
            return
        }

        isSubmitting = true
        view.endEditing(true)
        signInButton.setTitle("Signing in…", for: .normal)
        signInButton.isEnabled = false

        Task { @MainActor [self] in
            let error = await submit(user, pass)
            isSubmitting = false
            if let error {
                setMessage(error, isError: true)
                signInButton.setTitle("Sign In", for: .normal)
                signInButton.isEnabled = true
                passField.text = ""
                passField.becomeFirstResponder()
            } else {
                signedIn = true
                animateOut()
            }
        }
    }

    // Fires for every way out: Cancel, dim tap, drag-down, successful sign-in.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard !finished else { return }
        finished = true
        onFinish(signedIn)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === userField { passField.becomeFirstResponder() } else { signInTapped() }
        return true
    }
}
