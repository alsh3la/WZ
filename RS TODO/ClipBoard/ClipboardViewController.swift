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
//    • the "New Note" button adds one; long-press a note for Edit / Pin / Move / Delete; swipe to Pin or Delete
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

    /// `items` split for display: pinned notes get their own section (header shown only when
    /// both groups exist). `items` stays the flat list used for counts and the empty state.
    private struct NoteSection { let title: String; let entries: [ClipEntry] }
    private var sections: [NoteSection] = []
    private var showSectionHeaders: Bool { sections.count > 1 }

    // UI
    private let tableView   = UITableView(frame: .zero, style: .plain)
    private let chipScroll  = UIScrollView()
    private let chipStack   = UIStackView()
    private var chipHeight: NSLayoutConstraint!
    private let statusRow   = UIStackView()
    private let statusDot   = UIView()
    private let statusLabel = UILabel()
    private let fabButton   = UIButton(type: .system)
    private let searchController = UISearchController(searchResultsController: nil)

    private let emptyContainer = UIView()
    private let emptyBadge     = UIView()
    private let emptyIcon      = UIImageView()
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
        navigationItem.rightBarButtonItem = menuButton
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

        // Status line: coloured dot + text
        statusDot.layer.cornerRadius = 4
        statusDot.backgroundColor = CODDS.textMuted
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        statusDot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = CODDS.textMuted
        statusRow.axis = .horizontal
        statusRow.spacing = 7
        statusRow.alignment = .center
        statusRow.addArrangedSubview(statusDot)
        statusRow.addArrangedSubview(statusLabel)
        statusRow.translatesAutoresizingMaskIntoConstraints = false

        // Table (grouped so section headers scroll with the content instead of floating)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.keyboardDismissMode = .onDrag
        tableView.showsVerticalScrollIndicator = false
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 96
        tableView.estimatedSectionHeaderHeight = 0
        tableView.estimatedSectionFooterHeight = 0
        tableView.sectionHeaderTopPadding = 0
        tableView.contentInset.bottom = 96            // room for the floating button
        tableView.verticalScrollIndicatorInsets.bottom = 96
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(ClipNoteCell.self, forCellReuseIdentifier: ClipNoteCell.reuseID)
        let refresh = UIRefreshControl()
        refresh.tintColor = CODDS.accent
        refresh.addAction(UIAction { [weak self] _ in self?.pullToRefresh() }, for: .valueChanged)
        tableView.refreshControl = refresh

        // Empty state: icon badge + copy + optional button
        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyBadge.backgroundColor = CODDS.accentDim
        emptyBadge.layer.cornerRadius = 48
        emptyBadge.layer.borderWidth = 1
        emptyBadge.layer.borderColor = CODDS.accentBorder.cgColor
        emptyBadge.translatesAutoresizingMaskIntoConstraints = false
        emptyIcon.tintColor = CODDS.accent
        emptyIcon.contentMode = .scaleAspectFit
        emptyIcon.translatesAutoresizingMaskIntoConstraints = false
        emptyBadge.addSubview(emptyIcon)
        emptyTitle.font = .systemFont(ofSize: 20, weight: .semibold)
        emptyTitle.textColor = CODDS.textPrimary
        emptyTitle.textAlignment = .center
        emptySub.font = .systemFont(ofSize: 14)
        emptySub.textColor = CODDS.textMuted
        emptySub.numberOfLines = 0
        emptySub.textAlignment = .center
        var btnCfg = UIButton.Configuration.filled()
        btnCfg.title = "Sign In"
        btnCfg.baseBackgroundColor = CODDS.accent
        btnCfg.baseForegroundColor = .white
        btnCfg.cornerStyle = .capsule
        btnCfg.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 28, bottom: 11, trailing: 28)
        emptyButton.configuration = btnCfg
        emptyButton.addAction(UIAction { [weak self] _ in self?.manualRefresh() }, for: .touchUpInside)
        let emptyStack = UIStackView(arrangedSubviews: [emptyBadge, emptyTitle, emptySub, emptyButton])
        emptyStack.axis = .vertical
        emptyStack.spacing = 8
        emptyStack.alignment = .center
        emptyStack.setCustomSpacing(18, after: emptyBadge)
        emptyStack.setCustomSpacing(18, after: emptySub)
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.addSubview(emptyStack)

        // Floating "New Note" button
        var fab = UIButton.Configuration.filled()
        fab.title = "New Note"
        fab.image = UIImage(systemName: "plus")
        fab.imagePadding = 6
        fab.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)
        fab.cornerStyle = .capsule
        fab.baseBackgroundColor = CODDS.accent
        fab.baseForegroundColor = .white
        fab.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 20)
        fab.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 15, weight: .semibold)
            return a
        }
        fabButton.configuration = fab
        fabButton.layer.shadowColor = CODDS.accent.cgColor
        fabButton.layer.shadowOpacity = 0.35
        fabButton.layer.shadowRadius = 14
        fabButton.layer.shadowOffset = CGSize(width: 0, height: 6)
        fabButton.accessibilityLabel = "New note"
        fabButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.presentEditor(editing: nil)
        }, for: .touchUpInside)
        fabButton.translatesAutoresizingMaskIntoConstraints = false

        // Toast (top, so it never fights the floating button)
        toastLabel.insets = UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 18)
        toastLabel.backgroundColor = CODDS.bgElevated
        toastLabel.layer.cornerRadius = 18
        toastLabel.layer.borderWidth = 1
        toastLabel.clipsToBounds = true
        toastLabel.alpha = 0
        toastLabel.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(tableView)
        view.addSubview(chipScroll)
        view.addSubview(statusRow)
        view.addSubview(emptyContainer)
        view.addSubview(fabButton)
        view.addSubview(toastLabel)

        chipHeight = chipScroll.heightAnchor.constraint(equalToConstant: 46)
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

            statusRow.topAnchor.constraint(equalTo: chipScroll.bottomAnchor, constant: 2),
            statusRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            statusRow.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),

            tableView.topAnchor.constraint(equalTo: statusRow.bottomAnchor, constant: 4),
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

            emptyBadge.widthAnchor.constraint(equalToConstant: 96),
            emptyBadge.heightAnchor.constraint(equalToConstant: 96),
            emptyIcon.centerXAnchor.constraint(equalTo: emptyBadge.centerXAnchor),
            emptyIcon.centerYAnchor.constraint(equalTo: emptyBadge.centerYAnchor),

            fabButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -18),
            fabButton.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -18),

            toastLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastLabel.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            toastLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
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
                self.rebuildSections()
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
        chipHeight.constant = folders.isEmpty ? 0 : 46
        chipScroll.isHidden = folders.isEmpty
        chipStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !folders.isEmpty else { return }

        chipStack.addArrangedSubview(makeChip("All", symbol: "square.grid.2x2", id: nil))
        chipStack.addArrangedSubview(makeChip("Main", symbol: "tray", id: ""))
        for f in folders {
            chipStack.addArrangedSubview(makeChip(f.name.isEmpty ? "Folder" : f.name, symbol: "folder", id: f.id))
        }
    }

    private func makeChip(_ title: String, symbol: String, id: String?) -> UIButton {
        let selected = store.selectedFolderID == id
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.image = UIImage(systemName: symbol)
        cfg.imagePadding = 5
        cfg.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 13, bottom: 0, trailing: 14)
        cfg.baseForegroundColor = selected ? .white : CODDS.textSecond
        cfg.baseBackgroundColor = selected ? CODDS.accent : CODDS.bgInput
        cfg.background.strokeColor = selected ? CODDS.accent : CODDS.border
        cfg.background.strokeWidth = 1
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 13, weight: selected ? .semibold : .medium)
            return a
        }
        let b = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.store.selectedFolderID = id
        })
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 34).isActive = true
        return b
    }

    // MARK: Status + empty state

    private func updateStatusLabel() {
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .abbreviated
        let when = store.lastSync.map { rel.localizedString(for: $0, relativeTo: Date()) }
        let count = items.count == 1 ? "1 note" : "\(items.count) notes"

        var color = CODDS.textMuted
        var dot = CODDS.textMuted
        var pulsing = false
        let text: String
        switch store.status {
        case .syncing:
            dot = CODDS.accent
            pulsing = true
            text = "Syncing…"
        case .synced, .idle:
            dot = when == nil ? CODDS.textMuted : CODDS.success
            text = when.map { "Synced \($0) · \(count)" } ?? "Not synced yet"
        case .offline:
            color = CODDS.cod
            dot = CODDS.cod
            text = "Offline · saved copy" + (when.map { " from \($0)" } ?? "") + " · \(count)"
        case .signedOut:
            color = CODDS.cod
            dot = CODDS.cod
            text = items.isEmpty ? "Signed out"
                                 : "Signed out · saved copy" + (when.map { " from \($0)" } ?? "")
        }
        statusLabel.text = text
        statusLabel.textColor = color
        statusDot.backgroundColor = dot

        statusDot.layer.removeAnimation(forKey: "pulse")
        if pulsing {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1.0
            pulse.toValue = 0.25
            pulse.duration = 0.7
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            statusDot.layer.add(pulse, forKey: "pulse")
        }
    }

    private func updateEmptyState() {
        emptyContainer.isHidden = !items.isEmpty
        guard items.isEmpty else { return }
        emptyButton.isHidden = true

        var symbol = "doc.on.clipboard"
        if store.entries.isEmpty {
            switch store.status {
            case .signedOut:
                symbol = "lock.fill"
                emptyTitle.text = "Sign in required"
                emptySub.text = "Sign in with your RS Toolkit account to load your notes."
                emptyButton.isHidden = false
            case .idle, .syncing:
                symbol = "arrow.triangle.2.circlepath"
                emptyTitle.text = "Loading…"
                emptySub.text = ""
            case .offline:
                symbol = "wifi.slash"
                emptyTitle.text = "Can't reach the server"
                emptySub.text = "Pull down to try again."
            case .synced:
                emptyTitle.text = "No notes yet"
                emptySub.text = "Tap New Note to add one. Notes from the website show up here too."
            }
        } else {
            symbol = "magnifyingglass"
            emptyTitle.text = "No matching notes"
            emptySub.text = "Try a different search or folder."
        }
        emptyIcon.image = UIImage(systemName: symbol,
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 38, weight: .light))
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
        presenter.present(alert, animated: true)
    }

    // MARK: Login sheet

    private func presentLogin(_ prompt: ClipboardStore.LoginPrompt) {
        guard isFreeToPresent else {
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

    /// While the search bar is active, UIKit presents the UISearchController from this screen,
    /// so `presentedViewController` is the search controller, not nil. Treat that as "free",
    /// and present from the top of the chain so sheets work mid-search.
    private var isFreeToPresent: Bool {
        guard viewIfLoaded?.window != nil else { return false }
        guard let p = presentedViewController else { return true }
        return p === searchController
    }

    private var presenter: UIViewController {
        var top: UIViewController = self
        while let next = top.presentedViewController { top = next }
        return top
    }

    private func presentOverlay(_ sheet: RSCodSheetViewController) {
        sheet.modalPresentationStyle = .overFullScreen
        sheet.modalTransitionStyle   = .crossDissolve
        presenter.present(sheet, animated: false) { sheet.animateIn() }
    }

    // MARK: Editor / note actions

    private func presentEditor(editing entry: ClipEntry?) {
        guard isFreeToPresent else { return }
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
        presenter.present(alert, animated: true)
    }

    // MARK: Toast

    private func showToast(_ message: String, isError: Bool = false) {
        toastHide?.cancel()
        let tint = isError ? CODDS.danger : CODDS.success

        let text = NSMutableAttributedString()
        let symbolCfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        if let img = UIImage(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
                             withConfiguration: symbolCfg)?.withTintColor(tint, renderingMode: .alwaysOriginal) {
            let attachment = NSTextAttachment()
            attachment.image = img
            attachment.bounds = CGRect(x: 0, y: -3, width: img.size.width, height: img.size.height)
            text.append(NSAttributedString(attachment: attachment))
            text.append(NSAttributedString(string: "  "))
        }
        // The icon replaces the old trailing check mark in messages like "Copied ✓".
        let clean = message.replacingOccurrences(of: " ✓", with: "")
        text.append(NSAttributedString(string: clean, attributes: [
            NSAttributedString.Key.font: UIFont.systemFont(ofSize: 14, weight: .semibold),
            NSAttributedString.Key.foregroundColor: CODDS.textPrimary,
        ]))
        toastLabel.attributedText = text
        toastLabel.layer.borderColor = tint.withAlphaComponent(0.35).cgColor

        if toastLabel.alpha < 0.05 {
            toastLabel.transform = CGAffineTransform(translationX: 0, y: -12)
        }
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.78,
                       initialSpringVelocity: 0.4, options: [.beginFromCurrentState]) {
            self.toastLabel.alpha = 1
            self.toastLabel.transform = .identity
        }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState]) {
                self?.toastLabel.alpha = 0
                self?.toastLabel.transform = CGAffineTransform(translationX: 0, y: -8)
            }
        }
        toastHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (isError ? 3.0 : 1.8), execute: work)
    }

    // MARK: UITableViewDataSource / Delegate

    private func rebuildSections() {
        let pinned = items.filter { $0.pinned }
        let rest = items.filter { !$0.pinned }
        var result: [NoteSection] = []
        if !pinned.isEmpty { result.append(NoteSection(title: "Pinned", entries: pinned)) }
        if !rest.isEmpty   { result.append(NoteSection(title: "Notes", entries: rest)) }
        sections = result
    }

    private func noteEntry(at indexPath: IndexPath) -> ClipEntry? {
        guard sections.indices.contains(indexPath.section),
              sections[indexPath.section].entries.indices.contains(indexPath.row) else { return nil }
        return sections[indexPath.section].entries[indexPath.row]
    }

    func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].entries.count
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        showSectionHeaders ? 34 : 6
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard showSectionHeaders else { return nil }
        let container = UIView()
        let label = UILabel()
        label.attributedText = NSAttributedString(
            string: sections[section].title.uppercased(),
            attributes: [
                NSAttributedString.Key.font: UIFont.systemFont(ofSize: 11, weight: .semibold),
                NSAttributedString.Key.foregroundColor: CODDS.textMuted,
                NSAttributedString.Key.kern: 1.2,
            ])
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 22),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -22),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        .leastNormalMagnitude
    }

    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? { nil }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ClipNoteCell.reuseID,
                                                 for: indexPath) as! ClipNoteCell
        guard let entry = noteEntry(at: indexPath) else { return cell }
        let folder = entry.folderId.isEmpty ? nil : folderNames[entry.folderId]
        cell.configure(with: entry, folderName: folder)
        cell.onCopy = { [weak self] in self?.copy(entry) }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let entry = noteEntry(at: indexPath) else { return }
        presentDetail(entry)
    }

    private func presentDetail(_ entry: ClipEntry) {
        guard isFreeToPresent else { return }
        let sheet = ClipboardDetailSheetViewController(
            entry: entry,
            onCopy: { [weak self] in self?.copy(entry) },
            onEdit: { [weak self] in self?.presentEditor(editing: entry) })
        presentOverlay(sheet)
    }

    // MARK: Row actions

    func tableView(_ tableView: UITableView,
                   leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let entry = noteEntry(at: indexPath) else { return nil }
        let pin = UIContextualAction(style: .normal, title: entry.pinned ? "Unpin" : "Pin") { [weak self] _, _, done in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.setPinned(entry, !entry.pinned)
            done(true)
        }
        pin.image = UIImage(systemName: entry.pinned ? "pin.slash.fill" : "pin.fill")
        pin.backgroundColor = CODDS.accent
        return UISwipeActionsConfiguration(actions: [pin])
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let entry = noteEntry(at: indexPath) else { return nil }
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
        guard let entry = noteEntry(at: indexPath) else { return nil }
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
    private let accentBar  = UIView()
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
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1
        card.layer.borderColor = CODDS.border.cgColor
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        // Pinned notes get an accent strip down the leading edge.
        accentBar.backgroundColor = CODDS.accent
        accentBar.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(accentBar)

        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textColor = CODDS.textPrimary
        titleLabel.numberOfLines = 1

        bodyLabel.lineBreakMode = .byTruncatingTail

        pinIcon.image = UIImage(systemName: "pin.fill",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        pinIcon.tintColor = CODDS.accent
        pinIcon.setContentHuggingPriority(.required, for: .horizontal)

        folderPill.insets = UIEdgeInsets(top: 3, left: 9, bottom: 3, right: 9)
        folderPill.font = .systemFont(ofSize: 11, weight: .semibold)
        folderPill.textColor = CODDS.accent
        folderPill.backgroundColor = CODDS.accentDim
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
        stack.spacing = 7
        stack.setCustomSpacing(10, after: bodyLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        // Fast-copy button: round, quiet until tapped.
        copyButton.setImage(Self.copyIcon, for: .normal)
        copyButton.tintColor = CODDS.accent
        copyButton.backgroundColor = CODDS.accentDim
        copyButton.layer.cornerRadius = 18
        copyButton.layer.borderWidth = 1
        copyButton.layer.borderColor = CODDS.accentBorder.cgColor
        copyButton.accessibilityLabel = "Copy note"
        copyButton.addTarget(self, action: #selector(copyTapped), for: .touchUpInside)
        copyButton.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(copyButton)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            accentBar.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            accentBar.topAnchor.constraint(equalTo: card.topAnchor),
            accentBar.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            accentBar.widthAnchor.constraint(equalToConstant: 3),

            copyButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            copyButton.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            copyButton.widthAnchor.constraint(equalToConstant: 36),
            copyButton.heightAnchor.constraint(equalToConstant: 36),

            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -13),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: copyButton.leadingAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static let copyIcon = UIImage(
        systemName: "doc.on.doc",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium))
    private static let checkIcon = UIImage(
        systemName: "checkmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))

    @objc private func copyTapped() {
        onCopy?()
        copyButton.setImage(Self.checkIcon, for: .normal)
        copyButton.tintColor = CODDS.success
        UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.5,
                       initialSpringVelocity: 0.8, options: [.beginFromCurrentState]) {
            self.copyButton.transform = CGAffineTransform(scaleX: 1.12, y: 1.12)
        } completion: { _ in
            UIView.animate(withDuration: 0.2) { self.copyButton.transform = .identity }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.resetCopyButton()
        }
    }

    private func resetCopyButton() {
        copyButton.setImage(Self.copyIcon, for: .normal)
        copyButton.tintColor = CODDS.accent
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        resetCopyButton()
        copyButton.transform = .identity
        card.transform = .identity
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        folderPill.layer.cornerRadius = folderPill.bounds.height / 2
    }

    private func styled(_ text: String, font: UIFont, color: UIColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: text, attributes: [
            NSAttributedString.Key.font: font,
            NSAttributedString.Key.foregroundColor: color,
            NSAttributedString.Key.paragraphStyle: paragraph,
        ])
    }

    func configure(with entry: ClipEntry, folderName: String?) {
        let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Notes can be huge; only the first 400 characters ever fit in 3 lines anyway.
        let body = String(entry.text.prefix(400)).trimmingCharacters(in: .whitespacesAndNewlines)

        if title.isEmpty {
            titleLabel.isHidden = true
            bodyLabel.numberOfLines = 3
            bodyLabel.attributedText = styled(
                body.isEmpty ? "(empty note)" : body,
                font: .systemFont(ofSize: 15, weight: .medium),
                color: body.isEmpty ? CODDS.textMuted : CODDS.textPrimary)
            bodyLabel.isHidden = false
        } else {
            titleLabel.isHidden = false
            titleLabel.text = title
            bodyLabel.numberOfLines = 2
            bodyLabel.attributedText = styled(body, font: .systemFont(ofSize: 13.5), color: CODDS.textSecond)
            bodyLabel.isHidden = body.isEmpty
        }

        pinIcon.isHidden = !entry.pinned
        accentBar.isHidden = !entry.pinned
        folderPill.isHidden = (folderName == nil)
        folderPill.text = folderName
        timeLabel.text = Self.format(entry.date)
        card.layer.borderColor = (entry.pinned ? CODDS.accent.withAlphaComponent(0.35)
                                               : CODDS.border).cgColor
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        let color = highlighted ? UIColor(white: 1, alpha: 0.10) : CODDS.groupFill
        let transform = highlighted ? CGAffineTransform(scaleX: 0.985, y: 0.985) : .identity
        let changes = {
            self.card.backgroundColor = color
            self.card.transform = transform
        }
        if animated {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState],
                           animations: changes)
        } else {
            changes()
        }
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
