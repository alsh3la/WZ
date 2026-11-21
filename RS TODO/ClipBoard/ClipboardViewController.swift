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
//    • Header card (avatar, name, sync badge, folder switcher, Paste as note, Sync)
//    • Notes sorted pinned-first then newest, search field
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
    private let statusRow   = UIStackView()

    // Header card (scrolls with the list, like the RSCOD profile card)
    private let headerView   = UIView()
    private let hcCard       = UIView()
    private let hcShape      = UIView()
    private let hcAvatarRing = UIView()
    private let hcAvatar     = UIImageView()
    private let hcBadge      = UIView()
    private let hcBadgeIcon  = UIImageView()
    private let hcName       = UILabel()
    private let hcFolderPill = UIButton(type: .system)
    private let hcSyncButton = UIButton(type: .system)
    private let hcPaste      = UIButton(type: .system)
    private var profileBag = Set<AnyCancellable>()
    private var statusTicker: AnyCancellable?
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

        // OLED dark, flat: no gradient / glow background.
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = ClipTheme.background

        buildNavigation()
        buildLayout()
        bind()
        updateHeaderCard()
        updateStatusLabel()
        updateEmptyState()
    }

    /// The navigation bar is shared with other screens: tint it here, restore on leave.
    private var savedNavTint: UIColor?

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let bar = navigationController?.navigationBar {
            savedNavTint = bar.tintColor
            bar.tintColor = ClipTheme.textPrimary
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        statusTicker = nil
        if let savedNavTint { navigationController?.navigationBar.tintColor = savedNavTint }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // "Synced 2 min ago" keeps counting while the screen is open.
        statusTicker = Timer.publish(every: 30, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.updateStatusLabel() }
        updatePasteButton()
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
        bar.tintColor = ClipTheme.accent
        bar.autocapitalizationType = .none
        bar.overrideUserInterfaceStyle = .dark
        let tf = bar.searchTextField
        tf.textColor = ClipTheme.textPrimary
        tf.backgroundColor = ClipTheme.input
        tf.keyboardAppearance = .dark
        tf.leftView?.tintColor = ClipTheme.textMuted
        tf.attributedPlaceholder = NSAttributedString(
            string: "Search notes", attributes: [.foregroundColor: ClipTheme.textMuted])
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true

        // Per-screen bar appearance (doesn't leak to other screens).
        let appearance = ClipTheme.navigationAppearance()
        navigationItem.standardAppearance   = appearance
        navigationItem.scrollEdgeAppearance = appearance
        navigationItem.compactAppearance    = appearance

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
        menuButton.tintColor = ClipTheme.textPrimary
        navigationItem.rightBarButtonItem = menuButton
    }

    // MARK: Layout

    private func buildLayout() {
        // Status line: coloured dot + text
        statusDot.layer.cornerRadius = 4
        statusDot.backgroundColor = ClipTheme.textMuted
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        statusDot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = ClipTheme.textMuted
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
        refresh.tintColor = ClipTheme.textSecond
        refresh.addAction(UIAction { [weak self] _ in self?.pullToRefresh() }, for: .valueChanged)
        tableView.refreshControl = refresh

        // Empty state: icon badge + copy + optional button
        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyBadge.backgroundColor = ClipTheme.card
        emptyBadge.layer.cornerRadius = 48
        emptyBadge.layer.borderWidth = 1
        emptyBadge.layer.borderColor = ClipTheme.border.cgColor
        emptyBadge.translatesAutoresizingMaskIntoConstraints = false
        emptyIcon.tintColor = ClipTheme.textSecond
        emptyIcon.contentMode = .scaleAspectFit
        emptyIcon.translatesAutoresizingMaskIntoConstraints = false
        emptyBadge.addSubview(emptyIcon)
        emptyTitle.font = .systemFont(ofSize: 20, weight: .semibold)
        emptyTitle.textColor = ClipTheme.textPrimary
        emptyTitle.textAlignment = .center
        emptySub.font = .systemFont(ofSize: 14)
        emptySub.textColor = ClipTheme.textMuted
        emptySub.numberOfLines = 0
        emptySub.textAlignment = .center
        var btnCfg = UIButton.Configuration.filled()
        btnCfg.title = "Sign In"
        btnCfg.baseBackgroundColor = ClipTheme.accent
        btnCfg.baseForegroundColor = ClipTheme.onAccent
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
        fab.baseBackgroundColor = ClipTheme.accent
        fab.baseForegroundColor = ClipTheme.onAccent
        fab.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 20)
        fab.titleTextAttributesTransformer = ClipTheme.font(15, .semibold)
        // Flat: no glow. A black ring separates it from the cards scrolling beneath.
        fab.background.strokeColor = ClipTheme.background
        fab.background.strokeWidth = 2
        fabButton.configuration = fab
        fabButton.layer.shadowOpacity = 0
        fabButton.accessibilityLabel = "New note"
        fabButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.presentEditor(editing: nil)
        }, for: .touchUpInside)
        fabButton.translatesAutoresizingMaskIntoConstraints = false

        // Toast (top, so it never fights the floating button)
        toastLabel.insets = UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 18)
        toastLabel.backgroundColor = ClipTheme.elevated
        toastLabel.layer.cornerRadius = 18
        toastLabel.layer.borderWidth = 1
        toastLabel.clipsToBounds = true
        toastLabel.alpha = 0
        toastLabel.translatesAutoresizingMaskIntoConstraints = false

        buildHeaderCard()

        view.addSubview(tableView)
        view.addSubview(emptyContainer)
        view.addSubview(fabButton)
        view.addSubview(toastLabel)

        let safe = view.safeAreaLayoutGuide

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: safe.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyContainer.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 50),   // below the header card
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
                self.updateHeaderCard()
                self.tableView.reloadData()
            }
            .store(in: &bag)

        store.$selectedFolderID
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateHeaderCard(); self?.updateEmptyState() }
            .store(in: &bag)

        store.$status.combineLatest(store.$lastSync)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in
                self?.updateStatusLabel(); self?.updateEmptyState(); self?.updateHeaderCard()
            }
            .store(in: &bag)

        // Same person as RSCOD / Menu / Settings.
        AppSettingsStore.shared.$userName
            .combineLatest(AppSettingsStore.shared.$profileImage)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] name, image in self?.applyProfile(name: name, image: image) }
            .store(in: &profileBag)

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

    // MARK: Header card
    //
    //  ┌───────────────────────────────────────────────┐
    //  │ (avatar)  RS                                  │
    //  │   ●badge  [All Notes ⌃⌄]  [paste]  [sync]     │
    //  └───────────────────────────────────────────────┘
    //  Synced 2m ago · 12 notes

    private func buildHeaderCard() {
        hcCard.backgroundColor = ClipTheme.card
        hcCard.layer.cornerRadius = 20
        hcCard.layer.cornerCurve = .continuous
        hcCard.layer.borderWidth = 1
        hcCard.layer.borderColor = ClipTheme.border.cgColor
        hcCard.clipsToBounds = true

        // Flat decorative circle (no blur, no glow), like the RSCOD card.
        hcShape.backgroundColor = UIColor(white: 1, alpha: 0.035)
        hcShape.layer.cornerRadius = 70

        hcAvatarRing.backgroundColor = ClipTheme.input
        hcAvatarRing.layer.cornerRadius = 32
        hcAvatarRing.layer.borderWidth = 2
        hcAvatarRing.layer.borderColor = ClipTheme.borderStrong.cgColor
        hcAvatarRing.clipsToBounds = true
        hcAvatar.contentMode = .scaleAspectFill
        hcAvatar.clipsToBounds = true
        hcAvatarRing.addSubview(hcAvatar)

        hcBadge.layer.cornerRadius = 11
        hcBadge.layer.borderWidth = 2
        hcBadge.layer.borderColor = ClipTheme.card.cgColor
        hcBadgeIcon.contentMode = .scaleAspectFit
        hcBadge.addSubview(hcBadgeIcon)

        hcName.font = .systemFont(ofSize: 17, weight: .semibold)
        hcName.textColor = ClipTheme.textPrimary

        // Folder switcher: replaces the old chip row. Menu is rebuilt each time it opens.
        var pill = UIButton.Configuration.filled()
        pill.baseBackgroundColor = ClipTheme.elevated
        pill.baseForegroundColor = ClipTheme.textPrimary
        pill.background.strokeColor = ClipTheme.border
        pill.background.strokeWidth = 1
        pill.cornerStyle = .fixed
        pill.background.cornerRadius = 10
        pill.image = UIImage(systemName: "chevron.up.chevron.down")
        pill.imagePlacement = .trailing
        pill.imagePadding = 6
        pill.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        pill.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 10)
        pill.titleLineBreakMode = .byTruncatingTail
        pill.titleTextAttributesTransformer = ClipTheme.font(14, .medium)
        hcFolderPill.configuration = pill
        hcFolderPill.showsMenuAsPrimaryAction = true
        hcFolderPill.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.folderMenuItems() ?? [])
            }
        ])
        hcFolderPill.accessibilityLabel = "Folder"
        hcFolderPill.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var sync = UIButton.Configuration.filled()
        sync.image = UIImage(systemName: "arrow.clockwise.icloud")
        sync.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        sync.baseBackgroundColor = ClipTheme.elevated
        sync.baseForegroundColor = ClipTheme.textPrimary
        sync.background.strokeColor = ClipTheme.border
        sync.background.strokeWidth = 1
        sync.cornerStyle = .fixed
        sync.background.cornerRadius = 10
        hcSyncButton.configuration = sync
        hcSyncButton.accessibilityLabel = "Sync now"
        hcSyncButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.manualRefresh()
        }, for: .touchUpInside)

        var paste = sync
        paste.image = UIImage(systemName: "doc.on.clipboard")
        hcPaste.configuration = paste
        hcPaste.accessibilityLabel = "Paste as new note"
        hcPaste.addAction(UIAction { [weak self] _ in self?.pasteTapped() }, for: .touchUpInside)
        updatePasteButton()
        NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)
            .merge(with: NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updatePasteButton() }
            .store(in: &bag)

        [hcShape, hcAvatarRing, hcBadge, hcName, hcFolderPill, hcPaste, hcSyncButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            hcCard.addSubview($0)
        }
        hcAvatar.translatesAutoresizingMaskIntoConstraints = false
        hcBadgeIcon.translatesAutoresizingMaskIntoConstraints = false
        hcCard.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(hcCard)
        headerView.addSubview(statusRow)

        NSLayoutConstraint.activate([
            hcCard.topAnchor.constraint(equalTo: headerView.topAnchor, constant: 8),
            hcCard.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 16),
            hcCard.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -16),
            hcCard.heightAnchor.constraint(equalToConstant: 92),

            statusRow.topAnchor.constraint(equalTo: hcCard.bottomAnchor, constant: 12),
            statusRow.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 22),
            statusRow.trailingAnchor.constraint(lessThanOrEqualTo: headerView.trailingAnchor, constant: -20),
            statusRow.bottomAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -4),

            hcShape.widthAnchor.constraint(equalToConstant: 140),
            hcShape.heightAnchor.constraint(equalToConstant: 140),
            hcShape.trailingAnchor.constraint(equalTo: hcCard.trailingAnchor, constant: 40),
            hcShape.topAnchor.constraint(equalTo: hcCard.topAnchor, constant: -40),

            hcAvatarRing.leadingAnchor.constraint(equalTo: hcCard.leadingAnchor, constant: 16),
            hcAvatarRing.centerYAnchor.constraint(equalTo: hcCard.centerYAnchor),
            hcAvatarRing.widthAnchor.constraint(equalToConstant: 64),
            hcAvatarRing.heightAnchor.constraint(equalToConstant: 64),
            hcAvatar.topAnchor.constraint(equalTo: hcAvatarRing.topAnchor),
            hcAvatar.bottomAnchor.constraint(equalTo: hcAvatarRing.bottomAnchor),
            hcAvatar.leadingAnchor.constraint(equalTo: hcAvatarRing.leadingAnchor),
            hcAvatar.trailingAnchor.constraint(equalTo: hcAvatarRing.trailingAnchor),

            hcBadge.widthAnchor.constraint(equalToConstant: 22),
            hcBadge.heightAnchor.constraint(equalToConstant: 22),
            hcBadge.trailingAnchor.constraint(equalTo: hcAvatarRing.trailingAnchor, constant: 4),
            hcBadge.bottomAnchor.constraint(equalTo: hcAvatarRing.bottomAnchor, constant: 4),
            hcBadgeIcon.centerXAnchor.constraint(equalTo: hcBadge.centerXAnchor),
            hcBadgeIcon.centerYAnchor.constraint(equalTo: hcBadge.centerYAnchor),
            hcBadgeIcon.widthAnchor.constraint(equalToConstant: 11),
            hcBadgeIcon.heightAnchor.constraint(equalToConstant: 11),

            hcName.leadingAnchor.constraint(equalTo: hcAvatarRing.trailingAnchor, constant: 14),
            hcName.trailingAnchor.constraint(equalTo: hcCard.trailingAnchor, constant: -16),
            hcName.bottomAnchor.constraint(equalTo: hcCard.centerYAnchor, constant: -4),

            hcFolderPill.leadingAnchor.constraint(equalTo: hcName.leadingAnchor),
            hcFolderPill.topAnchor.constraint(equalTo: hcCard.centerYAnchor, constant: 4),
            hcFolderPill.heightAnchor.constraint(equalToConstant: 32),

            hcPaste.leadingAnchor.constraint(equalTo: hcFolderPill.trailingAnchor, constant: 8),
            hcPaste.centerYAnchor.constraint(equalTo: hcFolderPill.centerYAnchor),
            hcPaste.widthAnchor.constraint(equalToConstant: 32),
            hcPaste.heightAnchor.constraint(equalToConstant: 32),

            hcSyncButton.leadingAnchor.constraint(equalTo: hcPaste.trailingAnchor, constant: 8),
            hcSyncButton.centerYAnchor.constraint(equalTo: hcFolderPill.centerYAnchor),
            hcSyncButton.widthAnchor.constraint(equalToConstant: 32),
            hcSyncButton.heightAnchor.constraint(equalToConstant: 32),
            hcSyncButton.trailingAnchor.constraint(lessThanOrEqualTo: hcCard.trailingAnchor, constant: -14),
        ])

    }

    /// The table header is frame-based: size it to the table's width.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = tableView.bounds.width
        guard width > 0, tableView.tableHeaderView == nil || headerView.frame.width != width else { return }
        headerView.frame.size.width = width
        let height = headerView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height
        headerView.frame.size.height = height
        tableView.tableHeaderView = headerView
    }

    private func applyProfile(name: String, image: UIImage?) {
        hcName.text = name.isEmpty ? "Cloud Clipboard" : name
        if let image {
            hcAvatar.image = image
            hcAvatar.contentMode = .scaleAspectFill
        } else {
            hcAvatar.image = UIImage(systemName: "person.crop.circle.fill",
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .light))
            hcAvatar.tintColor = ClipTheme.textMuted
            hcAvatar.contentMode = .center
        }
    }

    private func folderTitle(_ id: String?) -> String {
        switch id {
        case nil:                       return "All Notes"
        case let id? where id.isEmpty:  return "Main"
        case let id?:
            let name = folderNames[id] ?? ""
            return name.isEmpty ? "Folder" : name
        }
    }

    private func updateHeaderCard() {
        hcFolderPill.configuration?.title = folderTitle(store.selectedFolderID)

        let symbol: String
        let fill: UIColor
        let glyph: UIColor
        switch store.status {
        case .synced:    symbol = "checkmark";                   fill = ClipTheme.success;   glyph = .black
        case .syncing:   symbol = "arrow.triangle.2.circlepath"; fill = ClipTheme.accent;    glyph = ClipTheme.onAccent
        case .offline:   symbol = "wifi.slash";                  fill = ClipTheme.warning;   glyph = .black
        case .signedOut: symbol = "lock.fill";                   fill = ClipTheme.warning;   glyph = .black
        case .idle:      symbol = "icloud";                      fill = ClipTheme.borderStrong; glyph = ClipTheme.textPrimary
        }
        hcBadge.backgroundColor = fill
        hcBadgeIcon.image = UIImage(systemName: symbol,
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .bold))
        hcBadgeIcon.tintColor = glyph

        let syncing = store.status == .syncing
        hcSyncButton.configuration?.showsActivityIndicator = syncing
        hcSyncButton.isEnabled = !syncing
    }

    /// All Notes · Main · each folder, with note counts and a check on the current one.
    private func folderMenuItems() -> [UIMenuElement] {
        let selected = store.selectedFolderID
        let entries = store.entries
        let known = Set(store.folders.map { $0.id })
        let mainCount = entries.filter { $0.folderId.isEmpty || !known.contains($0.folderId) }.count

        func action(_ id: String?, symbol: String, count: Int) -> UIAction {
            UIAction(title: folderTitle(id),
                     subtitle: count == 1 ? "1 note" : "\(count) notes",
                     image: UIImage(systemName: symbol),
                     state: selected == id ? .on : .off) { [weak self] _ in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                self?.store.selectedFolderID = id
            }
        }

        var top: [UIMenuElement] = [
            action(nil, symbol: "square.grid.2x2", count: entries.count),
            action("", symbol: "tray", count: mainCount),
        ]
        if !store.folders.isEmpty {
            let folders = store.folders.map { f in
                action(f.id, symbol: "folder", count: entries.filter { $0.folderId == f.id }.count)
            }
            top.append(UIMenu(title: "Folders", options: .displayInline, children: folders))
        }
        return top
    }

    // MARK: Paste as new note

    /// `hasStrings` / `hasURLs` never trigger the paste prompt, so the button can
    /// dim itself when there's nothing to paste.
    private func updatePasteButton() {
        let pb = UIPasteboard.general
        hcPaste.isEnabled = pb.hasStrings || pb.hasURLs
    }

    /// Reading the text may show iOS's "Allow Paste" prompt once per paste
    /// (Settings › Grim › Paste from Other Apps › Allow turns it off).
    private func pasteTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let pb = UIPasteboard.general
        guard pb.hasStrings || pb.hasURLs else { showToast("Clipboard is empty", isError: true); return }
        savePasted(pb.string ?? pb.url?.absoluteString)
    }

    /// Saves the pasted text as a new note in the folder you're viewing (All → Main).
    private func savePasted(_ raw: String?) {
        let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { showToast("Clipboard is empty", isError: true); return }
        guard store.client.hasToken else { manualRefresh(); return }   // shows the sign-in sheet
        if store.entries.contains(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == text }) {
            showToast("Already saved")
            return
        }
        let folder = store.selectedFolderID ?? ""
        Task { [self] in
            do {
                try await store.createNote(title: "", text: text, folderId: folder, pinned: false)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                showToast("Pasted ✓")
            } catch {
                showToast(ClipboardStore.userMessage(for: error), isError: true)
            }
        }
    }

    // MARK: Status + empty state

    private func updateStatusLabel() {
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .abbreviated
        let now = Date()
        let when = store.lastSync.map { date -> String in
            // A sync stamped a hair after `now` read "in 0 sec".
            now.timeIntervalSince(date) < 10 ? "just now"
                                             : rel.localizedString(for: min(date, now), relativeTo: now)
        }
        let count = items.count == 1 ? "1 note" : "\(items.count) notes"

        var color = ClipTheme.textMuted
        var dot = ClipTheme.textMuted
        var pulsing = false
        let text: String
        switch store.status {
        case .syncing:
            dot = ClipTheme.accent
            pulsing = true
            text = "Syncing…"
        case .synced, .idle:
            dot = when == nil ? ClipTheme.textMuted : ClipTheme.success
            text = when.map { "Synced \($0) · \(count)" } ?? "Not synced yet"
        case .offline:
            color = ClipTheme.warning
            dot = ClipTheme.warning
            text = "Offline · saved copy" + (when.map { " from \($0)" } ?? "") + " · \(count)"
        case .signedOut:
            color = ClipTheme.warning
            dot = ClipTheme.warning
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
        ClipTheme.styleAlert(alert)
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
        ClipTheme.styleAlert(alert)
        presenter.present(alert, animated: true)
    }

    // MARK: Toast

    private func showToast(_ message: String, isError: Bool = false) {
        toastHide?.cancel()
        let tint = isError ? ClipTheme.danger : ClipTheme.success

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
            NSAttributedString.Key.foregroundColor: ClipTheme.textPrimary,
        ]))
        toastLabel.attributedText = text
        toastLabel.layer.borderColor = ClipTheme.borderStrong.cgColor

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
                NSAttributedString.Key.foregroundColor: ClipTheme.textMuted,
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
        pin.backgroundColor = ClipTheme.swipePin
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
        delete.backgroundColor = ClipTheme.danger
        let edit = UIContextualAction(style: .normal, title: "Edit") { [weak self] _, _, done in
            self?.presentEditor(editing: entry)
            done(true)
        }
        edit.image = UIImage(systemName: "pencil")
        edit.backgroundColor = ClipTheme.swipeEdit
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

        card.backgroundColor = ClipTheme.card
        card.layer.cornerRadius = ClipTheme.radius
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1
        card.layer.borderColor = ClipTheme.border.cgColor
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        // Pinned notes get a light strip down the leading edge.
        accentBar.backgroundColor = ClipTheme.accent
        accentBar.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(accentBar)

        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textColor = ClipTheme.textPrimary
        titleLabel.numberOfLines = 1

        bodyLabel.lineBreakMode = .byTruncatingTail

        pinIcon.image = UIImage(systemName: "pin.fill",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        pinIcon.tintColor = ClipTheme.textSecond
        pinIcon.setContentHuggingPriority(.required, for: .horizontal)

        folderPill.insets = UIEdgeInsets(top: 3, left: 9, bottom: 3, right: 9)
        folderPill.font = .systemFont(ofSize: 11, weight: .semibold)
        folderPill.textColor = ClipTheme.textSecond
        folderPill.backgroundColor = ClipTheme.accentFill
        folderPill.layer.borderWidth = 1
        folderPill.layer.borderColor = ClipTheme.border.cgColor
        folderPill.clipsToBounds = true
        folderPill.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        timeLabel.font = .systemFont(ofSize: 11, weight: .medium)
        timeLabel.textColor = ClipTheme.textMuted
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
        copyButton.tintColor = ClipTheme.textPrimary
        copyButton.backgroundColor = ClipTheme.accentFill
        copyButton.layer.cornerRadius = 18
        copyButton.layer.borderWidth = 1
        copyButton.layer.borderColor = ClipTheme.border.cgColor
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
        copyButton.tintColor = ClipTheme.success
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
        copyButton.tintColor = ClipTheme.textPrimary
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
                color: body.isEmpty ? ClipTheme.textMuted : ClipTheme.textPrimary)
            bodyLabel.isHidden = false
        } else {
            titleLabel.isHidden = false
            titleLabel.text = title
            bodyLabel.numberOfLines = 2
            bodyLabel.attributedText = styled(body, font: .systemFont(ofSize: 13.5), color: ClipTheme.textSecond)
            bodyLabel.isHidden = body.isEmpty
        }

        pinIcon.isHidden = !entry.pinned
        accentBar.isHidden = !entry.pinned
        folderPill.isHidden = (folderName == nil)
        folderPill.text = folderName
        timeLabel.text = Self.format(entry.date)
        card.layer.borderColor = (entry.pinned ? ClipTheme.borderStrong : ClipTheme.border).cgColor
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        let color = highlighted ? ClipTheme.cardPressed : ClipTheme.card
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
    private var cancelButton: UIButton!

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
        // Dark, flat, no pink: theme the shared sheet, then the controls it built.
        ClipTheme.styleSheet(self)
        ClipTheme.styleInput(userField)
        ClipTheme.styleInput(passField)
        ClipTheme.stylePrimary(signInButton, title: "Sign In")
        ClipTheme.styleSecondary(cancelButton)
        messageLabel.textColor = ClipTheme.textSecond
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
        cancelButton = makeCancelButton(target: self, action: #selector(cancelTapped))
        let row = UIStackView(arrangedSubviews: [cancelButton, signInButton])
        row.axis = .horizontal
        row.spacing = 10
        row.distribution = .fillEqually
        contentStack.addArrangedSubview(hPadded(row))
        contentStack.addArrangedSubview(padding(8))
    }

    private func setMessage(_ text: String?, isError: Bool) {
        messageLabel.text = text
        messageLabel.textColor = isError ? ClipTheme.danger : ClipTheme.textSecond
        messageLabel.isHidden = (text == nil)
    }

    @objc private func cancelTapped() { animateOut() }

    @objc private func signInTapped() {
        guard !isSubmitting else { return }
        let user = userField.text?.trimmingCharacters(in: .whitespaces) ?? ""
        let pass = passField.text ?? ""
        guard !user.isEmpty, !pass.isEmpty else {
            let empty = user.isEmpty ? userField! : passField!
            empty.layer.borderColor = ClipTheme.danger.cgColor
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { empty.layer.borderColor = ClipTheme.border.cgColor }
            return
        }

        isSubmitting = true
        view.endEditing(true)
        ClipTheme.setTitle("Signing in…", on: signInButton)
        signInButton.isEnabled = false

        Task { @MainActor [self] in
            let error = await submit(user, pass)
            isSubmitting = false
            if let error {
                setMessage(error, isError: true)
                ClipTheme.setTitle("Sign In", on: signInButton)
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
