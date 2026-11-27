//
//  Rscod.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//

import UIKit
import Combine
import UniformTypeIdentifiers

// MARK: - Design Tokens (bridged from the app's Menu design tokens + Accent Theme)

/// UIKit view of the new app UI. Colours come from `DefaultMenuTokens`
/// (MenuDesignTokens.swift) and the accent follows `AccentThemeManager`,
/// so this screen restyles with the rest of the app. The name `CODDS` is
/// kept so existing call sites don't change.
enum CODDS {
    private static let t = DefaultMenuTokens()

    // Surfaces (dark navy → black wash, translucent white groups)
    static let bgPrimary   = UIColor(red: 0.024, green: 0.027, blue: 0.043, alpha: 1)
    static let bgTop       = UIColor(red: 0.043, green: 0.055, blue: 0.086, alpha: 1)
    /// Opaque sheet surface.
    static let bgCard      = UIColor(red: 0.043, green: 0.055, blue: 0.086, alpha: 1)
    /// Card + 5% white (group background), opaque for use inside sheets.
    static let bgElevated  = UIColor(red: 0.091, green: 0.102, blue: 0.132, alpha: 1)
    /// Card + 8% white, for text fields and inputs.
    static let bgInput     = UIColor(red: 0.120, green: 0.130, blue: 0.159, alpha: 1)
    /// Translucent group fill for rows sitting on the screen background.
    static let groupFill   = UIColor(white: 1, alpha: 0.05)
    static let border      = UIColor(white: 1, alpha: 0.08)

    // Text
    static let textPrimary = UIColor.white
    static let textSecond  = UIColor(red: 0.557, green: 0.557, blue: 0.576, alpha: 1)
    static let textMuted   = UIColor(red: 0.463, green: 0.463, blue: 0.502, alpha: 1)

    // Accent follows the Accent Theme chosen in Settings.
    static var accent: UIColor       { UIColor(AccentThemeManager.shared.current.accent) }
    static var accentDim: UIColor    { accent.withAlphaComponent(0.12) }
    static var accentBorder: UIColor { accent.withAlphaComponent(0.25) }

    // Status (token palette foregrounds)
    static let success = UIColor(red: 0.365, green: 0.792, blue: 0.647, alpha: 1)   // teal
    static let danger  = UIColor(red: 0.886, green: 0.294, blue: 0.294, alpha: 1)   // destructive
    static let cod     = UIColor(red: 0.941, green: 0.600, blue: 0.482, alpha: 1)   // coral
    static let blue    = UIColor(red: 0.522, green: 0.718, blue: 0.922, alpha: 1)

    // Typography: rounded for titles, like the Menu.
    static func rounded(_ size: CGFloat, _ weight: UIFont.Weight = .bold) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let d = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: d, size: size)
    }

    /// Radii match `DefaultMenuTokens` (group 14, icon badge 8).
    static let radiusGroup: CGFloat = 14
    static let radiusBadge: CGFloat = 8

    /// Screen background: the Menu's navy → black wash.
    static func makeBackground() -> UIView { RSCodGradientView() }
}

/// Vertical gradient using the Menu's `backgroundGradient` tokens.
final class RSCodGradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let g = layer as! CAGradientLayer
        g.colors = [UIColor(red: 0.043, green: 0.055, blue: 0.086, alpha: 1).cgColor,
                    UIColor(red: 0.024, green: 0.027, blue: 0.043, alpha: 1).cgColor,
                    UIColor.black.cgColor]
        g.startPoint = CGPoint(x: 0.5, y: 0)
        g.endPoint   = CGPoint(x: 0.5, y: 1)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - Models

struct CODItem: Codable, Equatable {
    var id: UUID
    var name: String
    var value: String
    var isChecked: Bool

    init(name: String, value: String = "") {
        self.id        = UUID()
        self.name      = name
        self.value     = value
        self.isChecked = false
    }
}

struct CODCategory: Codable {
    var id: UUID
    var name: String
    var items: [CODItem]

    init(name: String, items: [CODItem] = []) {
        self.id    = UUID()
        self.name  = name
        self.items = items
    }
}

struct CODList: Codable {
    var id: UUID
    var name: String
    var categories: [CODCategory]

    init(name: String, categories: [CODCategory] = []) {
        self.id         = UUID()
        self.name       = name
        self.categories = categories
    }
}

// MARK: - RSCodViewController

class RSCodViewController: UIViewController,
    UITableViewDelegate, UITableViewDataSource,
    UIDocumentPickerDelegate,
                           UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    
    // MARK: State
     var lists: [CODList] = []

    // Strong reference — MUST be a stored property (not a local variable in setupSync)
    // so the instance outlives the closures it vends.
     let syncClient = TaskSyncClient()
    lazy var syncBarButton: UIBarButtonItem = self.makeSyncBarButton()
     var activeIndex: Int = 0
    private var categories: [CODCategory] {
        get { lists.isEmpty ? [] : lists[activeIndex].categories }
        set { if !lists.isEmpty { lists[activeIndex].categories = newValue } }
    }
    
    private let listsKey       = "RSCodLists"
    private let activeIndexKey = "RSCodActiveIndex"
    private let usernameKey    = "RSCodUsername"
    private let avatarKey      = "RSCodAvatar"   // legacy: migrated into AppSettingsStore once
    private var settingsCancellables = Set<AnyCancellable>()
    
    // MARK: Profile header UI
    //
    //  ┌──────────────────────────────────────────────┐
    //  │ (avatar)  Name                     [☁︎ cloud] │
    //  │           3 lists · 18/40 checked             │
    //  │ ┌──────────────────────────────────────────┐ │
    //  │ │ (ring 67%)  My Setup ⌃⌄                  │ │  ← tap = list switcher
    //  │ │             8 of 12 checked · 3 cat.      │ │
    //  │ └──────────────────────────────────────────┘ │
    //  │ [◔ My Setup 8/12] [◑ Ranked 2/4] [＋]         │  ← one tiny ring per list
    //  └──────────────────────────────────────────────┘

    private let profileHeaderView: UIView = {
        let v = UIView(); v.backgroundColor = .clear; return v
    }()

    private let profileCard: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.layer.cornerRadius = 20
        v.layer.cornerCurve  = .continuous
        v.backgroundColor = CODDS.groupFill
        v.layer.borderWidth = 1
        v.layer.borderColor = CODDS.border.cgColor
        v.clipsToBounds = true
        return v
    }()

    private let profileGlow: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = CODDS.accent.withAlphaComponent(0.10)
        v.layer.cornerRadius = 80
        v.isUserInteractionEnabled = false
        return v
    }()

    private let avatarContainer: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.layer.cornerRadius = 26
        v.layer.borderWidth = 2
        v.layer.borderColor = CODDS.accent.withAlphaComponent(0.45).cgColor
        v.clipsToBounds = true
        v.backgroundColor = CODDS.bgInput
        return v
    }()

    private let avatarImageView: UIImageView = {
        let iv = UIImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.contentMode = .scaleAspectFill
        iv.clipsToBounds = true
        let cfg = UIImage.SymbolConfiguration(pointSize: 26, weight: .light)
        iv.image = UIImage(systemName: "person.crop.circle.fill", withConfiguration: cfg)
        iv.tintColor = CODDS.accent.withAlphaComponent(0.7)
        return iv
    }()

    private let cameraBadge: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = CODDS.accent
        v.layer.cornerRadius = 10
        v.layer.borderWidth = 2
        v.layer.borderColor = CODDS.bgCard.cgColor
        v.isUserInteractionEnabled = false
        return v
    }()

    private let cameraIcon: UIImageView = {
        let iv = UIImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.contentMode = .scaleAspectFit
        iv.tintColor = .white
        iv.image = UIImage(systemName: "camera.fill",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .medium))
        return iv
    }()

    private let usernameLabel: UILabel = {
        let l = UILabel()
        l.font = CODDS.rounded(18, .bold)
        l.textColor = CODDS.textPrimary
        l.translatesAutoresizingMaskIntoConstraints = false
        l.lineBreakMode = .byTruncatingTail
        return l
    }()

    /// "3 lists · 18/40 checked"
    private let headerStatsLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 12, weight: .medium)
        l.textColor = CODDS.textMuted
        l.translatesAutoresizingMaskIntoConstraints = false
        l.lineBreakMode = .byTruncatingTail
        return l
    }()

    /// Upload-to-cloud button (menu: Drive upload + WiFi push to Mac).
    private let cloudButton: RSCodPressButton = {
        let b = RSCodPressButton(type: .system)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.setImage(UIImage(systemName: "icloud.and.arrow.up",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)), for: .normal)
        b.tintColor = CODDS.accent
        b.backgroundColor = CODDS.accent.withAlphaComponent(0.12)
        b.layer.cornerRadius = 12
        b.layer.cornerCurve  = .continuous
        b.layer.borderWidth  = 1
        b.layer.borderColor  = CODDS.accent.withAlphaComponent(0.25).cgColor
        b.accessibilityLabel = "Upload"
        return b
    }()

    /// Little green dot on the cloud button while the Mac (WiFi sync) is connected.
    private let cloudStatusDot: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = CODDS.success
        v.layer.cornerRadius = 4
        v.layer.borderWidth = 1.5
        v.layer.borderColor = CODDS.bgCard.cgColor
        v.isUserInteractionEnabled = false
        v.alpha = 0
        return v
    }()

    /// Active list panel (tap → list switcher sheet).
    private let listPanel: RSCodPressControl = {
        let c = RSCodPressControl()
        c.translatesAutoresizingMaskIntoConstraints = false
        c.backgroundColor = UIColor(white: 1, alpha: 0.04)
        c.layer.cornerRadius = 14
        c.layer.cornerCurve  = .continuous
        c.layer.borderWidth  = 1
        c.layer.borderColor  = CODDS.border.cgColor
        c.accessibilityTraits = .button
        c.isAccessibilityElement = true
        return c
    }()

    private let listRing = RSCodProgressRing(lineWidth: 5, showsCenter: true, centerFontSize: 12)

    private let listTitleLabel: UILabel = {
        let l = UILabel()
        l.font = CODDS.rounded(16, .bold)
        l.textColor = CODDS.textPrimary
        l.translatesAutoresizingMaskIntoConstraints = false
        l.lineBreakMode = .byTruncatingTail
        l.isUserInteractionEnabled = false
        return l
    }()

    private let listSwitchIcon: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "chevron.up.chevron.down",
                                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)))
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.tintColor = CODDS.accent
        iv.contentMode = .scaleAspectFit
        iv.isUserInteractionEnabled = false
        iv.setContentHuggingPriority(.required, for: .horizontal)
        iv.setContentCompressionResistancePriority(.required, for: .horizontal)
        return iv
    }()

    private let listMetaLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 12, weight: .medium)
        l.textColor = CODDS.textSecond
        l.translatesAutoresizingMaskIntoConstraints = false
        l.lineBreakMode = .byTruncatingTail
        l.isUserInteractionEnabled = false
        return l
    }()

    /// Horizontal row of chips, one per list, each with a tiny progress ring.
    private let listChipsScroll: UIScrollView = {
        let s = UIScrollView()
        s.translatesAutoresizingMaskIntoConstraints = false
        s.showsHorizontalScrollIndicator = false
        s.showsVerticalScrollIndicator = false
        s.alwaysBounceHorizontal = true
        s.clipsToBounds = false
        return s
    }()

    private let listChipsStack: UIStackView = {
        let st = UIStackView()
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = 8
        st.alignment = .center
        return st
    }()

    private let newListChip: RSCodPressButton = {
        let b = RSCodPressButton(type: .system)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.setImage(UIImage(systemName: "plus",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)), for: .normal)
        b.tintColor = CODDS.textSecond
        b.backgroundColor = UIColor(white: 1, alpha: 0.04)
        b.layer.cornerRadius = 15
        b.layer.borderWidth  = 1
        b.layer.borderColor  = CODDS.border.cgColor
        b.accessibilityLabel = "New List"
        return b
    }()

    private var listChips: [RSCodListChip] = []

    // Header animation state
    private var didAnimateCardIn = false
    private var headerLastListID: UUID?
    private var headerWasComplete = false
    private enum CloudState { case idle, uploading, success, failed }
    private var cloudStateGeneration = 0

    // Collapsible categories: drag-hover auto-expand state
    private var hoverExpandSection: Int?
    private var hoverExpandWork: DispatchWorkItem?


    // MARK: UI
     let tableView: UITableView = {
        let tv = UITableView(frame: .zero, style: .insetGrouped)
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.backgroundColor = .clear
        tv.separatorColor = CODDS.border
        tv.separatorInset = UIEdgeInsets(top: 0, left: 58, bottom: 0, right: 0)
        tv.keyboardDismissMode = .onDrag
        return tv
    }()
    
    private lazy var emptyView: UIView = makeEmptyView()

    /// Holds the empty-state message below the header card (so the card, its
    /// list chips and the switcher stay usable on an empty list).
    private lazy var emptyFooter: UIView = {
        let wrap = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        wrap.backgroundColor = .clear
        let empty = self.emptyView
        wrap.addSubview(empty)
        NSLayoutConstraint.activate([
            empty.centerXAnchor.constraint(equalTo: wrap.centerXAnchor),
            empty.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 36),
        ])
        return wrap
    }()
    
    // MARK: - Lifecycle
    
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = CODDS.bgPrimary
        let bgView = CODDS.makeBackground()
        bgView.frame = view.bounds
        view.insertSubview(bgView, at: 0)
        title = nil
        setupNavigation()
        setupProfileHeader()
        setupLayout()
        loadLists()
        loadProfile()
        refreshEmpty()
        setupSync()
        installSmartImportButton()
        hookCloudStatusDot()
        refreshHeaderCard(animated: false)
                NotificationCenter.default.addObserver(self, selector: #selector(rscodListsDidChangeExternally),
                                               name: .rscodListsChanged, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startGlowBreathing()
        updateCloudStatusDot(connected: syncClient.isConnected)
        if !didAnimateCardIn {
            didAnimateCardIn = true
            animateCardIn()
        }
    }

    /// Chains onto the WiFi sync connection callback (set in setupSync) so the
    /// cloud button's green dot follows the Mac connection.
    private func hookCloudStatusDot() {
        let previous = syncClient.onConnectionChange
        syncClient.onConnectionChange = { [weak self] connected in
            previous?(connected)
            DispatchQueue.main.async { self?.updateCloudStatusDot(connected: connected) }
        }
    }
    
    // MARK: - Navigation Bar
    
    private func setupNavigation() {
        let appearance = UINavigationBarAppearance()
        // No bar background at all: the gradient shows through and the list scrolls under the buttons.
        appearance.configureWithTransparentBackground()
        appearance.backgroundEffect = nil
        appearance.backgroundColor  = .clear
        appearance.shadowColor      = .clear
        appearance.titleTextAttributes       = [.foregroundColor: CODDS.textPrimary]
        appearance.largeTitleTextAttributes  = [
            .foregroundColor: CODDS.textPrimary,
            .font: CODDS.rounded(32, .heavy)
        ]
        navigationController?.navigationBar.standardAppearance   = appearance
        navigationController?.navigationBar.scrollEdgeAppearance = appearance
        navigationController?.navigationBar.compactAppearance    = appearance
        navigationController?.navigationBar.tintColor = CODDS.accent
        navigationController?.navigationBar.prefersLargeTitles = false
        
        // Right side: Add (+) and Options (···)
        let addBtn = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            style: .plain, target: self, action: #selector(addItemTapped)
        )
        let optionsBtn = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            style: .plain, target: self, action: #selector(showOptionsMenu)
        )
        navigationItem.rightBarButtonItems = [addBtn, optionsBtn]

        // Left: category layout menu (Expand All / Collapse All)
        let layoutBtn = UIBarButtonItem(title: nil,
                                        image: UIImage(systemName: "rectangle.expand.vertical"),
                                        primaryAction: nil,
                                        menu: makeCategoryLayoutMenu())
        layoutBtn.accessibilityLabel = "Categories"
        navigationItem.leftBarButtonItem = layoutBtn
        // NOTE: syncBarButton is appended to rightBarButtonItems inside setupSync()
        //       (defined in RScodviewcontroller+sync.swift).
    }

    // MARK: - Options Menu (RSCodPopupHelper bottom-sheet)
    
    @objc private func showOptionsMenu() {
        RSCodPopupHelper.showOptionsMenu(on: self, config: .init(
            onNewList:      { [weak self] in self?.promptNewList() },
            onSwitchList:   { [weak self] in self?.showListSwitcher() },
            onDeleteList:   { [weak self] in self?.deleteActiveList() },
            onNewCategory:  { [weak self] in self?.showEditCategoriesSheet() },
            onExportJSON:   { [weak self] in self?.exportJSON() },
            onImportJSON:   { [weak self] in self?.importJSON() },
            onScreenshot:   { [weak self] in self?.takeScreenshot() },
            onClearChecked: { [weak self] in self?.clearChecked() },
            onClipboard:    { [weak self] in
                self?.navigationController?.pushViewController(ClipboardViewController(), animated: true)
            },
            onSmartImport:  { [weak self] in self?.openSmartImport() }
                   ))
        
    }
    
    // MARK: - Profile Header

    private func setupProfileHeader() {
        cameraBadge.addSubview(cameraIcon)
        avatarContainer.addSubview(avatarImageView)

        [profileGlow, avatarContainer, cameraBadge, usernameLabel, headerStatsLabel,
         cloudButton, cloudStatusDot, listPanel, listChipsScroll].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            profileCard.addSubview($0)
        }
        [listRing, listTitleLabel, listSwitchIcon, listMetaLabel].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            listPanel.addSubview($0)
        }
        listChipsScroll.addSubview(listChipsStack)
        listChipsStack.addArrangedSubview(newListChip)

        profileCard.translatesAutoresizingMaskIntoConstraints = false
        profileHeaderView.addSubview(profileCard)

        let pad: CGFloat = 14

        NSLayoutConstraint.activate([
            // Glow blob (top-right, breathes slowly)
            profileGlow.widthAnchor.constraint(equalToConstant: 160),
            profileGlow.heightAnchor.constraint(equalToConstant: 160),
            profileGlow.trailingAnchor.constraint(equalTo: profileCard.trailingAnchor, constant: 50),
            profileGlow.topAnchor.constraint(equalTo: profileCard.topAnchor, constant: -60),

            // Avatar
            avatarContainer.topAnchor.constraint(equalTo: profileCard.topAnchor, constant: pad),
            avatarContainer.leadingAnchor.constraint(equalTo: profileCard.leadingAnchor, constant: pad),
            avatarContainer.widthAnchor.constraint(equalToConstant: 52),
            avatarContainer.heightAnchor.constraint(equalToConstant: 52),

            avatarImageView.topAnchor.constraint(equalTo: avatarContainer.topAnchor),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor),

            // Camera badge
            cameraBadge.widthAnchor.constraint(equalToConstant: 20),
            cameraBadge.heightAnchor.constraint(equalToConstant: 20),
            cameraBadge.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor, constant: 3),
            cameraBadge.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor, constant: 3),

            cameraIcon.centerXAnchor.constraint(equalTo: cameraBadge.centerXAnchor),
            cameraIcon.centerYAnchor.constraint(equalTo: cameraBadge.centerYAnchor),
            cameraIcon.widthAnchor.constraint(equalToConstant: 10),
            cameraIcon.heightAnchor.constraint(equalToConstant: 10),

            // Cloud button (right, aligned with avatar)
            cloudButton.trailingAnchor.constraint(equalTo: profileCard.trailingAnchor, constant: -12),
            cloudButton.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),
            cloudButton.widthAnchor.constraint(equalToConstant: 38),
            cloudButton.heightAnchor.constraint(equalToConstant: 38),

            cloudStatusDot.widthAnchor.constraint(equalToConstant: 8),
            cloudStatusDot.heightAnchor.constraint(equalToConstant: 8),
            cloudStatusDot.topAnchor.constraint(equalTo: cloudButton.topAnchor, constant: 5),
            cloudStatusDot.trailingAnchor.constraint(equalTo: cloudButton.trailingAnchor, constant: -5),

            // Name + stats
            usernameLabel.leadingAnchor.constraint(equalTo: avatarContainer.trailingAnchor, constant: 12),
            usernameLabel.trailingAnchor.constraint(lessThanOrEqualTo: cloudButton.leadingAnchor, constant: -10),
            usernameLabel.bottomAnchor.constraint(equalTo: avatarContainer.centerYAnchor, constant: 1),

            headerStatsLabel.leadingAnchor.constraint(equalTo: usernameLabel.leadingAnchor),
            headerStatsLabel.trailingAnchor.constraint(lessThanOrEqualTo: cloudButton.leadingAnchor, constant: -10),
            headerStatsLabel.topAnchor.constraint(equalTo: avatarContainer.centerYAnchor, constant: 3),

            // Active list panel
            listPanel.topAnchor.constraint(equalTo: avatarContainer.bottomAnchor, constant: 12),
            listPanel.leadingAnchor.constraint(equalTo: profileCard.leadingAnchor, constant: 12),
            listPanel.trailingAnchor.constraint(equalTo: profileCard.trailingAnchor, constant: -12),
            listPanel.heightAnchor.constraint(equalToConstant: 66),

            listRing.leadingAnchor.constraint(equalTo: listPanel.leadingAnchor, constant: 10),
            listRing.centerYAnchor.constraint(equalTo: listPanel.centerYAnchor),
            listRing.widthAnchor.constraint(equalToConstant: 46),
            listRing.heightAnchor.constraint(equalToConstant: 46),

            listTitleLabel.leadingAnchor.constraint(equalTo: listRing.trailingAnchor, constant: 12),
            listTitleLabel.bottomAnchor.constraint(equalTo: listPanel.centerYAnchor, constant: 1),

            listSwitchIcon.leadingAnchor.constraint(equalTo: listTitleLabel.trailingAnchor, constant: 6),
            listSwitchIcon.centerYAnchor.constraint(equalTo: listTitleLabel.centerYAnchor),
            listSwitchIcon.trailingAnchor.constraint(lessThanOrEqualTo: listPanel.trailingAnchor, constant: -12),

            listMetaLabel.leadingAnchor.constraint(equalTo: listTitleLabel.leadingAnchor),
            listMetaLabel.topAnchor.constraint(equalTo: listPanel.centerYAnchor, constant: 4),
            listMetaLabel.trailingAnchor.constraint(lessThanOrEqualTo: listPanel.trailingAnchor, constant: -12),

            // Chips row (one tiny ring per list)
            listChipsScroll.topAnchor.constraint(equalTo: listPanel.bottomAnchor, constant: 10),
            listChipsScroll.leadingAnchor.constraint(equalTo: profileCard.leadingAnchor),
            listChipsScroll.trailingAnchor.constraint(equalTo: profileCard.trailingAnchor),
            listChipsScroll.heightAnchor.constraint(equalToConstant: 32),
            listChipsScroll.bottomAnchor.constraint(equalTo: profileCard.bottomAnchor, constant: -12),

            listChipsStack.topAnchor.constraint(equalTo: listChipsScroll.contentLayoutGuide.topAnchor),
            listChipsStack.bottomAnchor.constraint(equalTo: listChipsScroll.contentLayoutGuide.bottomAnchor),
            listChipsStack.leadingAnchor.constraint(equalTo: listChipsScroll.contentLayoutGuide.leadingAnchor, constant: 12),
            listChipsStack.trailingAnchor.constraint(equalTo: listChipsScroll.contentLayoutGuide.trailingAnchor, constant: -12),
            listChipsStack.heightAnchor.constraint(equalTo: listChipsScroll.frameLayoutGuide.heightAnchor),

            newListChip.widthAnchor.constraint(equalToConstant: 30),
            newListChip.heightAnchor.constraint(equalToConstant: 30),

            // Card
            profileCard.topAnchor.constraint(equalTo: profileHeaderView.topAnchor, constant: 10),
            profileCard.leadingAnchor.constraint(equalTo: profileHeaderView.leadingAnchor, constant: 16),
            profileCard.trailingAnchor.constraint(equalTo: profileHeaderView.trailingAnchor, constant: -16),
            profileCard.bottomAnchor.constraint(equalTo: profileHeaderView.bottomAnchor, constant: -10),
        ])

        // Long names give way before the switch chevron / count labels.
        listTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        usernameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Avatar tap → photo picker
        let avatarTap = UITapGestureRecognizer(target: self, action: #selector(avatarTapped))
        avatarContainer.isUserInteractionEnabled = true
        avatarContainer.addGestureRecognizer(avatarTap)

        // Username tap → edit name
        let nameTap = UITapGestureRecognizer(target: self, action: #selector(editUsernameTapped))
        usernameLabel.isUserInteractionEnabled = true
        usernameLabel.addGestureRecognizer(nameTap)

        // Active list panel → switcher sheet
        listPanel.addTarget(self, action: #selector(listPillTapped), for: .touchUpInside)

        // "+" chip → new list
        newListChip.addTarget(self, action: #selector(newListChipTapped), for: .touchUpInside)

        // Cloud button → menu (Drive + Mac). Menu is rebuilt every time it opens,
        // so the Mac connection state is always current.
        cloudButton.menu = makeCloudMenu()
        cloudButton.showsMenuAsPrimaryAction = true
    }

    private func installProfileHeader() {
        let targetWidth = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        profileHeaderView.frame.size.width = targetWidth
        let size = profileHeaderView.systemLayoutSizeFitting(
            CGSize(width: targetWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)
        profileHeaderView.frame.size.height = size.height
        tableView.tableHeaderView = profileHeaderView
    }

    /// Kept for older call sites (Smart Import, sync): now refreshes the whole card.
    func updateListPill() {
        refreshHeaderCard(animated: view.window != nil)
    }

    // MARK: - Header card refresh + animations

    /// Recomputes progress for every list and updates the card (rings, labels, chips).
    func refreshHeaderCard(animated: Bool) {
        let list: CODList? = lists.indices.contains(activeIndex) ? lists[activeIndex] : nil
        let counts = list?.progressCounts ?? (done: 0, total: 0)
        let done = counts.done
        let total = counts.total
        let fraction: CGFloat = total == 0 ? 0 : CGFloat(done) / CGFloat(total)
        let complete = total > 0 && done == total
        let tint = complete ? CODDS.success : CODDS.accent

        // Title
        let title = list?.name ?? "No List"
        if animated && listTitleLabel.text != title {
            let t = CATransition()
            t.type = .push
            t.subtype = .fromTop
            t.duration = 0.25
            t.timingFunction = CAMediaTimingFunction(name: .easeOut)
            listTitleLabel.layer.add(t, forKey: "rs.title")
        }
        listTitleLabel.text = title

        // Meta line
        let catCount = list?.categories.count ?? 0
        let catText = "\(catCount) categor\(catCount == 1 ? "y" : "ies")"
        let progressText: String
        if total == 0 {
            progressText = "No items yet"
        } else if complete {
            progressText = "All \(total) checked"
        } else {
            progressText = "\(done) of \(total) checked"
        }
        listMetaLabel.text = "\(progressText) · \(catText)"
        listMetaLabel.textColor = complete ? CODDS.success : CODDS.textSecond
        listPanel.accessibilityLabel = "\(title), \(progressText). Double-tap to switch list."

        // Big ring
        listRing.ringColor = tint
        listRing.setProgress(fraction, animated: animated)
        listRing.setCenter(text: total == 0 ? "–" : "\(Int((fraction * 100).rounded()))%",
                           complete: complete, animated: animated)
        listSwitchIcon.tintColor = CODDS.accent

        // Celebrate when the SAME list just reached 100 %.
        if animated, complete, !headerWasComplete, list?.id == headerLastListID {
            listRing.pulse()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        headerLastListID  = list?.id
        headerWasComplete = complete

        // Glow follows the state (accent → green when complete)
        UIView.animate(withDuration: animated ? 0.4 : 0) {
            self.profileGlow.backgroundColor = tint.withAlphaComponent(complete ? 0.16 : 0.10)
        }

        // Stats line under the name
        var allDone = 0, allTotal = 0
        for l in lists {
            let c = l.progressCounts
            allDone += c.done
            allTotal += c.total
        }
        headerStatsLabel.text = "\(lists.count) list\(lists.count == 1 ? "" : "s") · \(allDone)/\(allTotal) checked"

        refreshListChips(animated: animated)
    }

    private func refreshListChips(animated: Bool) {
        if listChips.count != lists.count {
            listChips.forEach { $0.removeFromSuperview() }
            listChips = lists.indices.map { _ -> RSCodListChip in
                let chip = RSCodListChip()
                chip.addTarget(self, action: #selector(listChipTapped(_:)), for: .touchUpInside)
                return chip
            }
            for (i, chip) in listChips.enumerated() {
                listChipsStack.insertArrangedSubview(chip, at: i)   // "+" chip stays last
            }
        }
        for (i, chip) in listChips.enumerated() {
            let c = lists[i].progressCounts
            chip.tag = i
            chip.configure(name: lists[i].name, done: c.done, total: c.total,
                           active: i == activeIndex, animated: animated)
        }
        scrollActiveChipIntoView(animated: animated)
    }

    private func scrollActiveChipIntoView(animated: Bool) {
        guard listChips.indices.contains(activeIndex) else { return }
        listChipsScroll.layoutIfNeeded()
        let chip = listChips[activeIndex]
        let rect = listChipsStack.convert(chip.frame, to: listChipsScroll).insetBy(dx: -12, dy: 0)
        listChipsScroll.scrollRectToVisible(rect, animated: animated)
    }

    @objc private func listChipTapped(_ sender: UIControl) {
        let i = sender.tag
        guard lists.indices.contains(i) else { return }
        guard i != activeIndex else { showListSwitcher(); return }   // tap the active chip = open switcher
        UISelectionFeedbackGenerator().selectionChanged()
        switchToList(i)
    }

    @objc private func newListChipTapped() {
        promptNewList()
    }

    /// First appearance: card springs in, rings sweep from 0, chips stagger in.
    private func animateCardIn() {
        profileCard.alpha = 0
        profileCard.transform = CGAffineTransform(translationX: 0, y: 16).scaledBy(x: 0.97, y: 0.97)
        UIView.animate(withDuration: 0.75, delay: 0.05,
                       usingSpringWithDamping: 0.8, initialSpringVelocity: 0.3,
                       options: [.allowUserInteraction],
                       animations: {
            self.profileCard.alpha = 1
            self.profileCard.transform = .identity
        })

        listRing.setProgress(0, animated: false)
        listChips.forEach { $0.ring.setProgress(0, animated: false) }

        var staggered: [UIView] = listChips
        staggered.append(newListChip)
        for (i, v) in staggered.enumerated() {
            v.alpha = 0
            v.transform = CGAffineTransform(translationX: 14, y: 0)
            UIView.animate(withDuration: 0.5, delay: 0.15 + 0.05 * Double(i),
                           usingSpringWithDamping: 0.75, initialSpringVelocity: 0.4,
                           options: [.allowUserInteraction],
                           animations: {
                v.alpha = 1
                v.transform = .identity
            })
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.refreshHeaderCard(animated: true)
        }
    }

    /// Slow "breathing" of the glow blob behind the card.
    private func startGlowBreathing() {
        let a = CABasicAnimation(keyPath: "transform.scale")
        a.fromValue = 0.9
        a.toValue   = 1.15
        a.duration  = 3.2
        a.autoreverses = true
        a.repeatCount  = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        profileGlow.layer.add(a, forKey: "rs.breathe")
    }

    // MARK: - Cloud button (Drive upload + WiFi push to Mac)

    private func makeCloudMenu() -> UIMenu {
        let deferred = UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self else { completion([]); return }
            let macOn = self.syncClient.isConnected

            let drive = UIAction(title: "Upload to Drive",
                                 image: UIImage(systemName: "icloud.and.arrow.up")) { [weak self] _ in
                self?.pushToDriveTapped()
            }
            drive.subtitle = GoogleAuth.shared.isSignedIn ? "All lists → Sync / Other"
                                                          : "Sign in under Drive Sync first"

            let pushAll = UIAction(title: "Push All Lists to Mac",
                                   image: UIImage(systemName: "desktopcomputer"),
                                   attributes: macOn ? [] : [.disabled]) { [weak self] _ in
                guard let self else { return }
                self.pushLocalTasks()
                self.showToast("Pushed to Mac ✓")
                self.setCloudState(.success)
            }
            let pick = UIAction(title: "Select Lists to Push…",
                                image: UIImage(systemName: "checklist"),
                                attributes: macOn ? [] : [.disabled]) { [weak self] _ in
                self?.showSyncListSelector()
            }
            let wifi = UIAction(title: macOn ? "WiFi Sync · Connected" : "WiFi Sync…",
                                image: UIImage(systemName: macOn ? "wifi" : "wifi.slash")) { [weak self] _ in
                self?.syncButtonTapped()
            }

            completion([
                UIMenu(title: "Google Drive", options: .displayInline, children: [drive]),
                UIMenu(title: "Mac (WiFi)", options: .displayInline, children: [pushAll, pick, wifi]),
            ])
        }
        return UIMenu(title: "", children: [deferred])
    }

    private func setCloudState(_ state: CloudState) {
        cloudStateGeneration += 1
        let generation = cloudStateGeneration
        let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        let imageName: String
        let tint: UIColor
        switch state {
        case .idle:      imageName = "icloud.and.arrow.up";          tint = CODDS.accent
        case .uploading: imageName = "arrow.triangle.2.circlepath";  tint = CODDS.accent
        case .success:   imageName = "checkmark";                    tint = CODDS.success
        case .failed:    imageName = "exclamationmark.icloud";       tint = CODDS.danger
        }

        cloudButton.imageView?.layer.removeAnimation(forKey: "rs.spin")
        UIView.transition(with: cloudButton, duration: 0.2,
                          options: [.transitionCrossDissolve, .allowUserInteraction],
                          animations: {
            self.cloudButton.setImage(UIImage(systemName: imageName, withConfiguration: cfg), for: .normal)
            self.cloudButton.tintColor = tint
            self.cloudButton.backgroundColor = tint.withAlphaComponent(0.12)
        })
        cloudButton.layer.borderColor = tint.withAlphaComponent(0.25).cgColor

        switch state {
        case .uploading:
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = CGFloat.pi * 2
            spin.duration = 0.9
            spin.repeatCount = .infinity
            cloudButton.imageView?.layer.add(spin, forKey: "rs.spin")
        case .success:
            cloudButton.rsPressAnimate(true, scale: 1.15)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.cloudButton.rsPressAnimate(false)
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                guard let self, self.cloudStateGeneration == generation else { return }
                self.setCloudState(.idle)
            }
        case .failed:
            cloudButton.rsShake()
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self, self.cloudStateGeneration == generation else { return }
                self.setCloudState(.idle)
            }
        case .idle:
            break
        }
    }

    /// Green dot on the cloud button while the Mac is connected over WiFi.
    private func updateCloudStatusDot(connected: Bool) {
        UIView.animate(withDuration: 0.35, delay: 0,
                       usingSpringWithDamping: 0.6, initialSpringVelocity: 0.5,
                       options: [.allowUserInteraction, .beginFromCurrentState],
                       animations: {
            self.cloudStatusDot.alpha = connected ? 1 : 0
            self.cloudStatusDot.transform = connected ? .identity : CGAffineTransform(scaleX: 0.2, y: 0.2)
        })
    }
    
    // Profile name + photo live in AppSettingsStore (Settings → Profile), so RScod,
    // Menu and Settings always show the same person.

    private func loadProfile() {
        let store = AppSettingsStore.shared
        migrateLegacyProfile(into: store)
        applyProfile(name: store.userName, image: store.profileImage)

        // Keep the header in sync if the profile changes while this screen is alive.
        settingsCancellables.removeAll()
        store.$userName
            .combineLatest(store.$profileImage)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] name, image in self?.applyProfile(name: name, image: image) }
            .store(in: &settingsCancellables)
    }

    private func applyProfile(name: String, image: UIImage?) {
        usernameLabel.text = name.isEmpty ? "Player One" : name
        if let image {
            avatarImageView.image     = image
            avatarImageView.tintColor = .clear
        } else {
            let cfg = UIImage.SymbolConfiguration(pointSize: 26, weight: .light)
            avatarImageView.image     = UIImage(systemName: "person.crop.circle.fill", withConfiguration: cfg)
            avatarImageView.tintColor = CODDS.accent.withAlphaComponent(0.7)
        }
    }

    /// One-time: carry a name/photo set in the old RScod header into the shared store.
    private func migrateLegacyProfile(into store: AppSettingsStore) {
        let d = UserDefaults.standard
        if store.userName.isEmpty, let old = d.string(forKey: usernameKey), !old.isEmpty {
            store.setUserName(old)
        }
        if store.profileImage == nil, let data = d.data(forKey: avatarKey), let img = UIImage(data: data) {
            store.setProfileImage(img)
        }
        d.removeObject(forKey: avatarKey)
        d.removeObject(forKey: usernameKey)
    }

    private func saveProfile(name: String? = nil, avatar: UIImage? = nil) {
        if let name { AppSettingsStore.shared.setUserName(name) }
        if let avatar { AppSettingsStore.shared.setProfileImage(avatar) }
        // The header refreshes through the store subscription in loadProfile().
    }
    
    @objc private func avatarTapped() {
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Choose Photo", style: .default) { [weak self] _ in
            let picker = UIImagePickerController()
            picker.delegate     = self
            picker.sourceType   = .photoLibrary
            picker.allowsEditing = true
            self?.present(picker, animated: true)
        })
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            sheet.addAction(UIAlertAction(title: "Take Photo", style: .default) { [weak self] _ in
                let picker = UIImagePickerController()
                picker.delegate     = self
                picker.sourceType   = .camera
                picker.allowsEditing = true
                self?.present(picker, animated: true)
            })
        }
        if AppSettingsStore.shared.profileImage != nil {
            sheet.addAction(UIAlertAction(title: "Remove Photo", style: .destructive) { _ in
                AppSettingsStore.shared.clearProfileImage()   // header refreshes via the store subscription
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(sheet, animated: true)
    }
    
    @objc private func editUsernameTapped() {
        let alert = UIAlertController(title: "Edit Username", message: nil, preferredStyle: .alert)
        alert.addTextField { [weak self] tf in
            tf.text                  = self?.usernameLabel.text
            tf.placeholder           = "Enter username"
            tf.autocapitalizationType = .words
            tf.tintColor             = CODDS.accent
            tf.clearButtonMode       = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            guard let name = alert.textFields?.first?.text,
                  !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            self?.saveProfile(name: name.trimmingCharacters(in: .whitespaces))
        })
        present(alert, animated: true) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                alert.textFields?.first?.becomeFirstResponder()
            }
        }
    }
    
    // MARK: UIImagePickerControllerDelegate
    
    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        let img = (info[.editedImage] ?? info[.originalImage]) as? UIImage
        if let img { saveProfile(avatar: img) }
    }
    
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }
    
    // MARK: - Layout
    
    private func setupLayout() {
        view.addSubview(tableView)
        tableView.showsVerticalScrollIndicator = false
        tableView.showsHorizontalScrollIndicator = false
        tableView.delegate   = self
        tableView.dataSource = self
        tableView.register(CODItemCell.self, forCellReuseIdentifier: CODItemCell.reuseID)
        tableView.register(CODCategoryHeaderView.self,
                           forHeaderFooterViewReuseIdentifier: CODCategoryHeaderView.reuseID)
        // Drag tasks between categories (drag is off by default on iPhone)
        tableView.dragInteractionEnabled = true
        tableView.dragDelegate = self
        tableView.dropDelegate = self
        
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        
        // Install after view hierarchy is set and a real width is available
        view.layoutIfNeeded()
        installProfileHeader()
    }
    
    private func makeEmptyView() -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        
        let iconConfig = UIImage.SymbolConfiguration(pointSize: 52, weight: .light)
        let icon = UIImageView(image: UIImage(systemName: "checklist", withConfiguration: iconConfig))
        icon.tintColor = CODDS.textMuted
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        
        let title = UILabel()
        title.text = "No Items Yet"
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.textColor = CODDS.textSecond
        title.translatesAutoresizingMaskIntoConstraints = false
        
        let sub = UILabel()
        sub.text = "Tap ··· to add a category, then + to add items"
        sub.font = .systemFont(ofSize: 14)
        sub.textColor = CODDS.textMuted
        sub.numberOfLines = 0
        sub.textAlignment = .center
        sub.translatesAutoresizingMaskIntoConstraints = false
        
        container.addSubview(icon)
        container.addSubview(title)
        container.addSubview(sub)
        
        NSLayoutConstraint.activate([
            icon.topAnchor.constraint(equalTo: container.topAnchor),
            icon.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            icon.widthAnchor.constraint(equalToConstant: 64),
            icon.heightAnchor.constraint(equalToConstant: 64),
            
            title.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 18),
            title.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            
            sub.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            sub.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            sub.widthAnchor.constraint(lessThanOrEqualToConstant: 260),
            sub.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }
    
    // MARK: - Persistence (multi-list)
    
    private func loadLists() {
        activeIndex = UserDefaults.standard.integer(forKey: activeIndexKey)
        
        if let raw = UserDefaults.standard.data(forKey: listsKey),
           let decoded = try? JSONDecoder().decode([CODList].self, from: raw) {
            lists = decoded
        } else if let legacy = UserDefaults.standard.data(forKey: "RSCodCategories"),
                  let cats = try? JSONDecoder().decode([CODCategory].self, from: legacy) {
            // Migrate old single-list data
            lists = [CODList(name: "My Setup", categories: cats)]
            UserDefaults.standard.removeObject(forKey: "RSCodCategories")
        } else {
            lists = [CODList(name: "My Setup", categories: [
                CODCategory(name: "Multiplayer", items: [
                    CODItem(name: "Sensitivity", value: "7"),
                    CODItem(name: "ADS Sensitivity", value: "5"),
                    CODItem(name: "Target Assist", value: "On"),
                ]),
            ])]
        }
        
        activeIndex = max(0, min(activeIndex, lists.count - 1))
        saveLists()
        updateListPill()
    }
    
     func saveLists() {
        if let encoded = try? JSONEncoder().encode(lists) {
            UserDefaults.standard.set(encoded, forKey: listsKey)
        }
        UserDefaults.standard.set(activeIndex, forKey: activeIndexKey)
        // Every data change goes through here → progress rings stay live.
        refreshHeaderCard(animated: view.window != nil)
    }
    
    // Alias so older call sites still compile.
    // pushLocalTasks() is defined in RScodviewcontroller+sync.swift.
    private func saveData() { saveLists() }
    
     func refreshEmpty() {
        let hasData = !lists.isEmpty && (!categories.isEmpty)
        emptyView.isHidden = hasData
        tableView.isHidden = false
        if hasData {
            if tableView.tableFooterView === emptyFooter { tableView.tableFooterView = nil }
        } else if tableView.tableFooterView !== emptyFooter {
            emptyFooter.frame.size.height = 240
            tableView.tableFooterView = emptyFooter
        }
        // Ensure header always stays visible
        if tableView.tableHeaderView == nil { installProfileHeader() }
    }
    
    // MARK: - List Management
    
    @objc private func listPillTapped() { showListSwitcher() }

    /// Uploads all RS COD lists to Drive → Sync/Other/rscod-lists.json (DriveSyncTarget.rscod).
    @objc private func pushToDriveTapped() {
        guard GoogleAuth.shared.isSignedIn else {
            setCloudState(.failed)
            showToast("Sign in under Drive Sync first")
            return
        }
        guard !DriveSyncEngine.shared.busy else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        saveLists()
        setCloudState(.uploading)
        showToast("Uploading to Drive…")
        Task { @MainActor [weak self] in
            await DriveSyncEngine.shared.sync(.rscod, upload: true)
            let status = DriveSyncEngine.shared.status[.rscod] ?? ""
            let ok = status.hasPrefix("Uploaded")
            self?.setCloudState(ok ? .success : .failed)
            self?.showToast(ok ? "Uploaded to Drive ✓" : status)
        }
    }

    /// A Drive download changed the saved lists: reload them.
    @objc private func rscodListsDidChangeExternally() {
        loadLists()
        tableView.reloadData()
        refreshEmpty()
    }
    
    private func promptNewList() {
        let alert = UIAlertController(title: "New List", message: nil, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.placeholder = "List name  (e.g. Ranked, Zombies)"
            tf.autocapitalizationType = .words
            tf.tintColor = CODDS.accent
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Create", style: .default) { [weak self] _ in
            guard let self,
                  let name = alert.textFields?.first?.text,
                  !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            let newList = CODList(name: name.trimmingCharacters(in: .whitespaces))
            self.lists.append(newList)
            self.activeIndex = self.lists.count - 1
            self.saveLists()
            self.updateListPill()
            self.tableView.reloadData()
            self.refreshEmpty()
        })
        present(alert, animated: true) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                alert.textFields?.first?.becomeFirstResponder()
            }
        }
    }
    
    private func showListSwitcher() {
        RSCodPopupHelper.showSwitchList(
            on: self,
            lists: lists.enumerated().map {
                .init(name: $0.element.name,
                      categoryCount: $0.element.categories.count,
                      isActive: $0.offset == activeIndex)
            },
            onSelect:  { [weak self] i in
                self?.switchToList(i)
            },
            onNew:     { [weak self] name in
                // Bypass the alert and create it directly since they already typed the name
                self?.createNewList(named: name)
            },
            onRename:  { [weak self] i, name in
                self?.lists[i].name = name
                self?.saveLists()
                if i == self?.activeIndex { self?.updateListPill() }
            },
            onDelete:  { [weak self] i in
                self?.deleteList(at: i)
            }
        )
    }
    // MARK: - List Actions (Triggered by Sheet)
    
    private func switchToList(_ index: Int) {
        activeIndex = index
        saveLists()          // also refreshes the header card (rings, chips)
        UIView.transition(with: tableView, duration: 0.28,
                          options: [.transitionCrossDissolve, .allowUserInteraction],
                          animations: { self.tableView.reloadData() })
        refreshEmpty()
    }
    
    private func createNewList(named name: String) {
        let cleanName = name.trimmingCharacters(in: .whitespaces)
        guard !cleanName.isEmpty else { return }
        
        let newList = CODList(name: cleanName)
        lists.append(newList)
        activeIndex = lists.count - 1
        
        saveLists()
        updateListPill()
        tableView.reloadData()
        refreshEmpty()
    }
    
    private func deleteList(at index: Int) {
        lists.remove(at: index)
        
        // Safely adjust the active index so we don't crash or land on a deleted list
        if activeIndex >= lists.count {
            activeIndex = max(0, lists.count - 1)
        } else if index < activeIndex {
            activeIndex -= 1
        }
        
        saveLists()
        updateListPill()
        tableView.reloadData()
        refreshEmpty()
    }
    private func deleteActiveList() {
        lists.remove(at: activeIndex)
        activeIndex = max(0, activeIndex - 1)
        saveLists()
        updateListPill()
        tableView.reloadData()
        refreshEmpty()
    }
    
    private func promptRenameActiveList() {
        let alert = UIAlertController(title: "Rename List", message: nil, preferredStyle: .alert)
        alert.addTextField { [weak self] tf in
            tf.text = self?.lists[self?.activeIndex ?? 0].name
            tf.autocapitalizationType = .words
            tf.tintColor = CODDS.accent
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            guard let self,
                  let name = alert.textFields?.first?.text,
                  !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            self.lists[self.activeIndex].name = name.trimmingCharacters(in: .whitespaces)
            self.saveLists()
            self.updateListPill()
        })
        present(alert, animated: true) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                alert.textFields?.first?.becomeFirstResponder()
            }
        }
    }
    
    // MARK: - UITableViewDataSource
    
    func numberOfSections(in tableView: UITableView) -> Int {
        categories.count
    }
    
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        isCategoryExpanded(section) ? categories[section].items.count : 0
    }
    
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: CODItemCell.reuseID, for: indexPath) as! CODItemCell
        let item = categories[indexPath.section].items[indexPath.row]
        cell.configure(with: item)
        cell.onToggle = { [weak self] in
            guard let self else { return }
            self.categories[indexPath.section].items[indexPath.row].isChecked.toggle()
            self.saveData()
            tableView.reloadRows(at: [indexPath], with: .none)
            self.refreshCategoryHeader(indexPath.section)
            if self.isSyncList {
                let updatedItem = self.categories[indexPath.section].items[indexPath.row]
                let catName     = self.categories[indexPath.section].name
                self.notifyItemToggled(item: updatedItem, category: catName)
            }
        }
        return cell
    }
    
    // MARK: - Section Headers (editable)
    
    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard categories.indices.contains(section) else { return nil }
        let header = (tableView.dequeueReusableHeaderFooterView(withIdentifier: CODCategoryHeaderView.reuseID)
                      as? CODCategoryHeaderView) ?? CODCategoryHeaderView(reuseIdentifier: CODCategoryHeaderView.reuseID)
        configureCategoryHeader(header, section: section)
        return header
    }

    private func makeBadge(count: Int) -> UIView {
        let bg = UIView()
        bg.translatesAutoresizingMaskIntoConstraints = false
        bg.backgroundColor = CODDS.accentDim
        bg.layer.cornerRadius = 8
        bg.layer.borderWidth  = 1
        bg.layer.borderColor  = CODDS.accentBorder.cgColor
        
        let label = UILabel()
        label.text = "\(count)"
        label.font = .systemFont(ofSize: 10, weight: .bold)
        label.textColor = CODDS.accent
        label.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(label)
        
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: bg.topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -2),
            label.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -6),
        ])
        return bg
    }
    
    private func iconButton(systemName: String, tag: Int, selector: Selector) -> UIButton {
        let btn = UIButton(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setImage(UIImage(systemName: systemName,
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)), for: .normal)
        btn.tintColor = CODDS.accent.withAlphaComponent(0.75)
        btn.backgroundColor = CODDS.accentDim
        btn.layer.cornerRadius = 8
        btn.layer.borderWidth  = 1
        btn.layer.borderColor  = CODDS.accentBorder.cgColor
        btn.tag = tag
        btn.addTarget(self, action: selector, for: .touchUpInside)
        return btn
    }
    
    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat { 48 }
    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat { 6 }
    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? { UIView() }
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { 58 }
    
    // MARK: - TableView Delegate
    
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        promptEditItem(at: indexPath)
    }
    
    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
    -> UISwipeActionsConfiguration? {
        
        let deleteAction = UIContextualAction(style: .destructive, title: nil) { [weak self] _, _, done in
            guard let self else { done(true); return }
            let removed = self.categories[indexPath.section].items[indexPath.row]
            let catName  = self.categories[indexPath.section].name
            self.categories[indexPath.section].items.remove(at: indexPath.row)
            tableView.deleteRows(at: [indexPath], with: .fade)
            self.saveData()
            tableView.reloadSections(IndexSet(integer: indexPath.section), with: .none)
            if self.isSyncList { self.notifyItemDeleted(item: removed, category: catName) }
            done(true)
        }
        deleteAction.image            = UIImage(systemName: "trash.fill")
        deleteAction.backgroundColor  = CODDS.danger
        
        return UISwipeActionsConfiguration(actions: [deleteAction])
    }
    
    func tableView(_ tableView: UITableView,
                   leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
    -> UISwipeActionsConfiguration? {
        
        let item = categories[indexPath.section].items[indexPath.row]
        let title = item.isChecked ? "Uncheck" : "Check"
        let icon  = item.isChecked ? "circle" : "checkmark.circle.fill"
        
        let checkAction = UIContextualAction(style: .normal, title: nil) { [weak self] _, _, done in
            guard let self else { done(true); return }
            self.categories[indexPath.section].items[indexPath.row].isChecked.toggle()
            self.saveData()
            tableView.reloadRows(at: [indexPath], with: .none)
            self.refreshCategoryHeader(indexPath.section)
            if self.isSyncList {
                let updatedItem = self.categories[indexPath.section].items[indexPath.row]
                let catName     = self.categories[indexPath.section].name
                self.notifyItemToggled(item: updatedItem, category: catName)
            }
            done(true)
        }
        checkAction.image            = UIImage(systemName: icon)
        checkAction.backgroundColor  = CODDS.accent
        checkAction.title            = title   // fallback label
        
        return UISwipeActionsConfiguration(actions: [checkAction])
    }
    
    // MARK: - Category Actions
    
    /// Opens the themed Edit Categories bottom-sheet.
    /// Called both from the pencil button in section headers AND from the ··· options menu.
    @objc private func editCategoryTapped(_ sender: UIButton) {
        showEditCategoriesSheet()
    }
    
    private func showEditCategoriesSheet() {
        RSCodPopupHelper.showEditCategories(
            on: self,
            rows: categories.map { .init(name: $0.name, itemCount: $0.items.count) },
            onAdd: { [weak self] name in
                guard let self else { return }
                self.categories.append(CODCategory(name: name))
                let newSection = self.categories.count - 1
                self.tableView.insertSections(IndexSet(integer: newSection), with: .fade)
                self.saveData()
                self.refreshEmpty()
            },
            onRename: { [weak self] index, name in
                guard let self, index < self.categories.count else { return }
                self.renameCategory(at: index, to: name)   // keeps collapse/colour state
            },
            onDelete: { [weak self] index in
                guard let self, index < self.categories.count else { return }
                self.deleteCategory(section: index)
            }
        )
    }
    
    private func deleteCategory(section: Int) {
        if let key = categoryKey(section) { RSCodCategoryPrefs.forget(key) }
        categories.remove(at: section)
        tableView.deleteSections(IndexSet(integer: section), with: .fade)
        saveData()
        refreshEmpty()
    }
    
    /// Kept as a legacy entry-point; now delegates to the themed sheet.
    private func promptAddCategory() {
        showEditCategoriesSheet()
    }
    
    // MARK: - Item Actions
    
    @objc private func addItemTapped() {
        guard !categories.isEmpty else {
            let a = UIAlertController(title: "No Categories",
                                      message: "Tap ··· → New Category first.", preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "OK", style: .default))
            present(a, animated: true)
            return
        }
        
        if categories.count == 1 {
            promptAddItem(toSection: 0)
        } else {
            // Themed "Add to…" category-picker sheet
            RSCodPopupHelper.showAddTo(
                on: self,
                categories: categories.map { $0.name }
            ) { [weak self] index in
                self?.promptAddItem(toSection: index)
            }
        }
    }
    
    @objc private func addToSectionTapped(_ sender: UIButton) {
        promptAddItem(toSection: sender.tag)
    }
    
    private func promptAddItem(toSection section: Int) {
        // Themed Add Item bottom-sheet
        RSCodPopupHelper.showAddItem(
            on: self,
            categories: categories.map { $0.name },
            preselected: section
        ) { [weak self] catIndex, name, value in
            guard let self else { return }
            let item = CODItem(name: name, value: value)
            if !self.isCategoryExpanded(catIndex) {
                // Collapsed → open it so the new task is visible.
                self.categories[catIndex].items.append(item)
                self.storeCategoryExpanded(true, section: catIndex)
                self.tableView.reloadSections(IndexSet(integer: catIndex), with: .fade)
                self.saveData()
                return
            }
            self.categories[catIndex].items.append(item)
            let row = IndexPath(row: self.categories[catIndex].items.count - 1, section: catIndex)
            self.tableView.insertRows(at: [row], with: .fade)
            self.tableView.reloadSections(IndexSet(integer: catIndex), with: .none)
            self.saveData()
        }
    }
    
    private func promptEditItem(at indexPath: IndexPath) {
        let item = categories[indexPath.section].items[indexPath.row]
        RSCodPopupHelper.showEditItem(
            on: self,
            name:  item.name,
            value: item.value
        ) { [weak self] name, value in
            guard let self else { return }
            self.categories[indexPath.section].items[indexPath.row].name  = name
            self.categories[indexPath.section].items[indexPath.row].value = value
            self.tableView.reloadRows(at: [indexPath], with: .none)
            self.saveData()
            if self.isSyncList {
                let updatedItem = self.categories[indexPath.section].items[indexPath.row]
                let catName     = self.categories[indexPath.section].name
                self.notifyItemEdited(item: updatedItem, category: catName)
            }
        }
    }
    
    // MARK: - Clear Checked
    
    private func clearChecked() {
        let total = categories.flatMap { $0.items }.filter { $0.isChecked }.count
        guard total > 0 else {
            let a = UIAlertController(title: "Nothing Checked", message: "No checked items to clear.", preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "OK", style: .default, handler: nil))
            present(a, animated: true)
            return
        }
        let conf = UIAlertController(
            title: "Clear Checked",
            message: "Remove \(total) checked item\(total == 1 ? "" : "s")?",
            preferredStyle: .alert)
        conf.addAction(UIAlertAction(title: "Cancel", style: .cancel, handler: nil))
        conf.addAction(UIAlertAction(title: "Remove", style: .destructive, handler: { [weak self] _ in
            guard let self else { return }
            for i in self.categories.indices {
                self.categories[i].items.removeAll { $0.isChecked }
            }
            self.tableView.reloadData()
            self.saveData()
        }))
        present(conf, animated: true)
    }
    
    // MARK: - Export JSON
    
    private func exportJSON() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let listName = lists.isEmpty ? "export" : lists[activeIndex].name
        guard let data = try? encoder.encode(categories) else { return }
        
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("RSCod_\(listName.replacingOccurrences(of: " ", with: "_"))_\(datestamp()).json")
        try? data.write(to: tmpURL)
        
        let vc = UIActivityViewController(activityItems: [tmpURL], applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: tmpURL)
        }
        present(vc, animated: true)
    }
    
    private func datestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmm"
        return f.string(from: Date())
    }
    
    // MARK: - Import JSON
    
    private func importJSON() {
        let picker: UIDocumentPickerViewController
        if #available(iOS 14.0, *) {
            picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.json])
        } else {
            picker = UIDocumentPickerViewController(documentTypes: ["public.json"], in: .import)
        }
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }
    
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        
        guard let data = try? Data(contentsOf: url) else {
            showAlert(title: "Import Failed", message: "Could not read the file.")
            return
        }
        
        // Try native RSCod format first, then RS SETUP legacy format
        let decoded: [CODCategory]
        if let native = try? JSONDecoder().decode([CODCategory].self, from: data) {
            decoded = native
        } else if let converted = RSSetupImporter.convert(from: data) {
            decoded = converted
        } else {
            showAlert(title: "Import Failed",
                      message: "Unrecognised format. Supported formats:\n• RS COD export JSON\n• RS SETUP JSON (meta/content/settings layout)")
            return
        }
        
        let title = "Import \(decoded.count) Categor\(decoded.count == 1 ? "y" : "ies")"
        let itemCount = decoded.flatMap { $0.items }.count
        let message = "\(itemCount) item\(itemCount == 1 ? "" : "s") total. Replace existing data or merge?"
        
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Merge", style: .default) { [weak self] _ in
            guard let self else { return }
            self.categories.append(contentsOf: decoded)
            self.tableView.reloadData()
            self.saveData()
            self.refreshEmpty()
        })
        alert.addAction(UIAlertAction(title: "Replace", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.categories = decoded
            self.tableView.reloadData()
            self.saveData()
            self.refreshEmpty()
        })
        present(alert, animated: true)
    }
    
    // MARK: - Helpers
    
    private func showAlert(title: String, message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        present(a, animated: true)
    }
    
    
    // MARK: - Screenshot
    
    private func takeScreenshot() {
        let scale: CGFloat  = UIScreen.main.scale
        let width: CGFloat  = view.bounds.width
        let hPad: CGFloat   = 16
        let cardRadius: CGFloat = 16
        let rowHeight: CGFloat  = 58
        let sectionHeaderH: CGFloat = 44
        let sectionFooterH: CGFloat = 6
        let topPad: CGFloat = 20
        let bottomPad: CGFloat = 32
        
        // ── 1. Measure total height ──────────────────────────────────────────
        // Profile card
        let profileH: CGFloat = 90 + 24          // card 90 + top/bottom margin 12+12
        var totalH: CGFloat = topPad + profileH
        
        for cat in categories {
            totalH += sectionHeaderH
            totalH += CGFloat(cat.items.count) * rowHeight
            totalH += sectionFooterH
            totalH += 8  // insetGrouped inter-section gap
        }
        totalH += bottomPad
        
        // ── 2. Render ────────────────────────────────────────────────────────
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: width, height: totalH), format: format)
        
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            
            // Background
            CODDS.bgPrimary.setFill()
            cg.fill(CGRect(x: 0, y: 0, width: width, height: totalH))
            
            var y: CGFloat = topPad
            
            // ── Profile card ─────────────────────────────────────────────────
            let cardRect = CGRect(x: hPad, y: y + 12,
                                  width: width - hPad * 2, height: 90)
            // Card background + border
            let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 20)
            CODDS.bgCard.setFill(); cardPath.fill()
            CODDS.border.setStroke()
            cardPath.lineWidth = 1; cardPath.stroke()
            
            // Glow blob
            let glowRect = CGRect(x: cardRect.maxX - 60, y: cardRect.minY - 30,
                                  width: 120, height: 120)
            let glowPath = UIBezierPath(ovalIn: glowRect)
            CODDS.accent.withAlphaComponent(0.10).setFill()
            glowPath.fill()
            
            // Avatar circle
            let avatarSize: CGFloat = 64
            let avatarRect = CGRect(x: cardRect.minX + 16,
                                    y: cardRect.midY - avatarSize / 2,
                                    width: avatarSize, height: avatarSize)
            let avatarPath = UIBezierPath(ovalIn: avatarRect)
            
            // Clip and draw avatar image or placeholder
            cg.saveGState()
            avatarPath.addClip()
            if let img = AppSettingsStore.shared.profileImage {
                img.draw(in: avatarRect)
            } else {
                CODDS.bgInput.setFill(); avatarPath.fill()
                let symCfg = UIImage.SymbolConfiguration(pointSize: 28, weight: .light)
                if let sym = UIImage(systemName: "person.crop.circle.fill",
                                     withConfiguration: symCfg) {
                    let tinted = sym.withTintColor(
                        CODDS.accent.withAlphaComponent(0.7),
                        renderingMode: .alwaysOriginal)
                    let inset: CGFloat = 6
                    tinted.draw(in: avatarRect.insetBy(dx: inset, dy: inset))
                }
            }
            cg.restoreGState()
            
            // Avatar ring
            CODDS.accent.withAlphaComponent(0.45).setStroke()
            avatarPath.lineWidth = 2; avatarPath.stroke()
            
            // Username
            let storedName = AppSettingsStore.shared.userName
            let username = storedName.isEmpty ? "Player One" : storedName
            let nameAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 17, weight: .semibold),
                .foregroundColor: CODDS.textPrimary,
            ]
            let nameSize = (username as NSString).size(withAttributes: nameAttrs)
            let nameX = avatarRect.maxX + 14
            let nameY = cardRect.midY - nameSize.height - 3
            (username as NSString).draw(at: CGPoint(x: nameX, y: nameY),
                                        withAttributes: nameAttrs)
            
            // List pill
            let listName = lists.isEmpty ? "No List" : lists[activeIndex].name
            let pillText = "\(listName)  ⌃⌄"
            let pillAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: CODDS.accent,
            ]
            let pillTextSize = (pillText as NSString).size(withAttributes: pillAttrs)
            let pillPadH: CGFloat = 10
            let pillPadV: CGFloat = 5
            let pillW = pillTextSize.width + pillPadH * 2
            let pillH = pillTextSize.height + pillPadV * 2
            let pillRect = CGRect(x: nameX, y: cardRect.midY + 5,
                                  width: pillW, height: pillH)
            let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: 10)
            CODDS.accent.withAlphaComponent(0.12).setFill(); pillPath.fill()
            CODDS.accent.withAlphaComponent(0.25).setStroke()
            pillPath.lineWidth = 1; pillPath.stroke()
            (pillText as NSString).draw(
                at: CGPoint(x: pillRect.minX + pillPadH, y: pillRect.minY + pillPadV),
                withAttributes: pillAttrs)

            // Progress ring (checked / total) on the right of the card
            let shotCounts = lists.indices.contains(activeIndex)
                ? lists[activeIndex].progressCounts : (done: 0, total: 0)
            let ringD: CGFloat = 46
            let ringLine: CGFloat = 5
            let ringCenter = CGPoint(x: cardRect.maxX - 16 - ringD / 2, y: cardRect.midY)
            let ringRadius = (ringD - ringLine) / 2
            let ringTrack = UIBezierPath(arcCenter: ringCenter, radius: ringRadius,
                                         startAngle: -CGFloat.pi / 2, endAngle: CGFloat.pi * 1.5,
                                         clockwise: true)
            ringTrack.lineWidth = ringLine
            UIColor(white: 1, alpha: 0.09).setStroke(); ringTrack.stroke()
            let shotComplete = shotCounts.total > 0 && shotCounts.done == shotCounts.total
            if shotCounts.total > 0 && shotCounts.done > 0 {
                let frac = CGFloat(shotCounts.done) / CGFloat(shotCounts.total)
                let ringArc = UIBezierPath(arcCenter: ringCenter, radius: ringRadius,
                                           startAngle: -CGFloat.pi / 2,
                                           endAngle: -CGFloat.pi / 2 + CGFloat.pi * 2 * frac,
                                           clockwise: true)
                ringArc.lineWidth = ringLine
                ringArc.lineCapStyle = .round
                (shotComplete ? CODDS.success : CODDS.accent).setStroke(); ringArc.stroke()
            }
            let ringText = shotCounts.total == 0 ? "–" : "\(shotCounts.done)/\(shotCounts.total)"
            let ringAttrs: [NSAttributedString.Key: Any] = [
                .font: CODDS.rounded(11, .heavy),
                .foregroundColor: shotComplete ? CODDS.success : CODDS.textPrimary,
            ]
            let ringTextSize = (ringText as NSString).size(withAttributes: ringAttrs)
            (ringText as NSString).draw(
                at: CGPoint(x: ringCenter.x - ringTextSize.width / 2,
                            y: ringCenter.y - ringTextSize.height / 2),
                withAttributes: ringAttrs)
            
            y += profileH
            
            // ── Sections ─────────────────────────────────────────────────────
            for cat in categories {
                
                // Section header
                let headerRect = CGRect(x: 0, y: y, width: width, height: sectionHeaderH)
                let catName = cat.name.uppercased()
                let headerAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: CODDS.textMuted,
                ]
                (catName as NSString).draw(
                    at: CGPoint(x: hPad + 4, y: headerRect.midY - 7),
                    withAttributes: headerAttrs)
                
                // Count badge
                let countStr = "\(cat.items.count)"
                let badgeAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 10, weight: .bold),
                    .foregroundColor: CODDS.accent,
                ]
                let badgeTextSize = (countStr as NSString).size(withAttributes: badgeAttrs)
                let badgePad: CGFloat = 6
                let badgeW = badgeTextSize.width + badgePad * 2
                let badgeH: CGFloat = 18
                let catNameSize = (catName as NSString).size(withAttributes: headerAttrs)
                let badgeX = hPad + 4 + catNameSize.width + 8
                let badgeY = headerRect.midY - badgeH / 2
                let badgeRect = CGRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)
                let badgePath = UIBezierPath(roundedRect: badgeRect, cornerRadius: 8)
                CODDS.accentDim.setFill(); badgePath.fill()
                CODDS.accentBorder.setStroke(); badgePath.lineWidth = 1; badgePath.stroke()
                (countStr as NSString).draw(
                    at: CGPoint(x: badgeRect.minX + badgePad,
                                y: badgeRect.midY - badgeTextSize.height / 2),
                    withAttributes: badgeAttrs)
                
                y += sectionHeaderH
                
                // Rows card background (insetGrouped look)
                let rowsCardH = CGFloat(cat.items.count) * rowHeight
                let rowsCardRect = CGRect(x: hPad, y: y,
                                          width: width - hPad * 2, height: rowsCardH)
                let rowsCardPath = UIBezierPath(roundedRect: rowsCardRect,
                                                cornerRadius: cardRadius)
                CODDS.bgCard.setFill(); rowsCardPath.fill()
                
                // Clip rows to card shape
                cg.saveGState()
                rowsCardPath.addClip()
                
                for (i, item) in cat.items.enumerated() {
                    let rowY = y + CGFloat(i) * rowHeight
                    let rowRect = CGRect(x: hPad, y: rowY,
                                         width: width - hPad * 2, height: rowHeight)
                    
                    // Row separator (not on last row)
                    if i > 0 {
                        CODDS.border.withAlphaComponent(0.5).setFill()
                        cg.fill(CGRect(x: hPad + 58, y: rowY, width: width - hPad * 2 - 58, height: 0.5))
                    }
                    
                    // Checkbox circle
                    let checkSize: CGFloat = 22
                    let checkX = rowRect.minX + 16
                    let checkY = rowRect.midY - checkSize / 2
                    let checkRect = CGRect(x: checkX, y: checkY, width: checkSize, height: checkSize)
                    let checkCfg = UIImage.SymbolConfiguration(pointSize: 20,
                                                               weight: item.isChecked ? .medium : .light)
                    let checkName = item.isChecked ? "checkmark.circle.fill" : "circle"
                    if let checkImg = UIImage(systemName: checkName, withConfiguration: checkCfg) {
                        let tintColor = item.isChecked ? CODDS.accent : CODDS.border
                        checkImg.withTintColor(tintColor, renderingMode: .alwaysOriginal)
                            .draw(in: checkRect)
                    }
                    
                    // Item name
                    let nameColor: UIColor
                    var nameFont = UIFont.systemFont(ofSize: 15, weight: .medium)
                    if item.isChecked {
                        let paraStyle = NSMutableParagraphStyle()
                        let strikeAttrs: [NSAttributedString.Key: Any] = [
                            .font: nameFont,
                            .foregroundColor: CODDS.textMuted,
                            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                            .strikethroughColor: CODDS.textMuted,
                        ]
                        let nameY2 = rowRect.midY - 10
                        NSAttributedString(string: item.name, attributes: strikeAttrs)
                            .draw(at: CGPoint(x: checkRect.maxX + 12, y: nameY2))
                    } else {
                        let itemAttrs: [NSAttributedString.Key: Any] = [
                            .font: nameFont,
                            .foregroundColor: CODDS.textPrimary,
                        ]
                        item.name.draw(at: CGPoint(x: checkRect.maxX + 12,
                                                   y: rowRect.midY - 10),
                                       withAttributes: itemAttrs)
                    }
                    
                    // Value pill
                    let val = item.value.trimmingCharacters(in: .whitespaces)
                    if !val.isEmpty {
                        let valAttrs: [NSAttributedString.Key: Any] = [
                            .font: UIFont.monospacedSystemFont(ofSize: 13, weight: .semibold),
                            .foregroundColor: item.isChecked ? CODDS.textMuted : CODDS.accent,
                        ]
                        let valSize = (val as NSString).size(withAttributes: valAttrs)
                        let vPad: CGFloat  = 5
                        let vPadH: CGFloat = 10
                        let pillW2 = valSize.width + vPadH * 2
                        let pillH2 = valSize.height + vPad * 2
                        let chevW: CGFloat = 18
                        let pillX = rowRect.maxX - chevW - 8 - pillW2
                        let pillY = rowRect.midY - pillH2 / 2
                        let vPillRect = CGRect(x: pillX, y: pillY, width: pillW2, height: pillH2)
                        let vPillPath = UIBezierPath(roundedRect: vPillRect, cornerRadius: 8)
                        
                        if item.isChecked {
                            CODDS.textMuted.withAlphaComponent(0.1).setFill()
                            CODDS.textMuted.withAlphaComponent(0.2).setStroke()
                        } else {
                            CODDS.accentDim.setFill()
                            CODDS.accentBorder.setStroke()
                        }
                        vPillPath.fill(); vPillPath.lineWidth = 1; vPillPath.stroke()
                        (val as NSString).draw(
                            at: CGPoint(x: vPillRect.minX + vPadH,
                                        y: vPillRect.midY - valSize.height / 2),
                            withAttributes: valAttrs)
                    }
                    
                    // Chevron
                    let chevCfg = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
                    if let chevImg = UIImage(systemName: "chevron.right", withConfiguration: chevCfg) {
                        let chevX = rowRect.maxX - 14 - 10
                        let chevY = rowRect.midY - 6
                        chevImg.withTintColor(
                            item.isChecked ? CODDS.textMuted.withAlphaComponent(0.3) : CODDS.textMuted,
                            renderingMode: .alwaysOriginal)
                        .draw(in: CGRect(x: chevX, y: chevY, width: 10, height: 12))
                    }
                }
                
                cg.restoreGState()
                
                // Card border
                CODDS.border.setStroke()
                rowsCardPath.lineWidth = 1; rowsCardPath.stroke()
                
                y += rowsCardH + sectionFooterH + 8
            }
        }
        
        // ── 3. Share ─────────────────────────────────────────────────────────
        let activity = UIActivityViewController(activityItems: [image],
                                                applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.barButtonItem = navigationItem.rightBarButtonItems?.last
        }
        present(activity, animated: true)
    }
}
// MARK: - Collapsible categories

extension RSCodViewController {

    // MARK: Saved state

    /// UserDefaults key for a category of the active list (list id + category id).
    fileprivate func categoryKey(_ section: Int) -> String? {
        guard lists.indices.contains(activeIndex), categories.indices.contains(section) else { return nil }
        return RSCodCategoryPrefs.key(list: lists[activeIndex], category: categories[section])
    }

    fileprivate func isCategoryExpanded(_ section: Int) -> Bool {
        guard let key = categoryKey(section) else { return true }
        return RSCodCategoryPrefs.isExpanded(key)
    }

    fileprivate func storeCategoryExpanded(_ expanded: Bool, section: Int) {
        guard let key = categoryKey(section) else { return }
        RSCodCategoryPrefs.setExpanded(expanded, key: key)
    }

    fileprivate func categoryColor(_ section: Int) -> RSCodCategoryColor {
        guard let key = categoryKey(section) else { return .accent }
        return RSCodCategoryPrefs.color(key)
    }

    fileprivate func sectionIndex(forCategory id: UUID) -> Int? {
        categories.firstIndex(where: { $0.id == id })
    }

    // MARK: Header

    fileprivate func configureCategoryHeader(_ header: CODCategoryHeaderView, section: Int) {
        let cat = categories[section]
        let id = cat.id
        let remaining = cat.items.reduce(0) { $0 + ($1.isChecked ? 0 : 1) }

        header.configure(title: cat.name,
                         color: categoryColor(section).color,
                         remaining: remaining,
                         total: cat.items.count,
                         expanded: isCategoryExpanded(section))

        header.onToggle = { [weak self] in
            guard let self, let s = self.sectionIndex(forCategory: id) else { return }
            self.setCategoryExpanded(!self.isCategoryExpanded(s), section: s, animated: true)
        }
        header.onAdd = { [weak self] in
            guard let self, let s = self.sectionIndex(forCategory: id) else { return }
            self.promptAddItem(toSection: s)
        }
        header.menuProvider = { [weak self] in
            self?.makeCategoryMenu(categoryID: id)
        }
        header.dragItemsProvider = { [weak self] in
            guard let self, let s = self.sectionIndex(forCategory: id) else { return [] }
            let provider = NSItemProvider(object: self.categories[s].name as NSString)
            let item = UIDragItem(itemProvider: provider)
            item.localObject = RSCodDragPayload.category(id)
            return [item]
        }
    }

    /// Updates the x/y pill of one header in place (no reload → no flicker).
    func refreshCategoryHeader(_ section: Int) {
        guard categories.indices.contains(section),
              let header = tableView.headerView(forSection: section) as? CODCategoryHeaderView else { return }
        let cat = categories[section]
        let remaining = cat.items.reduce(0) { $0 + ($1.isChecked ? 0 : 1) }
        header.updateCounts(remaining: remaining, total: cat.items.count, animated: true)
    }

    // MARK: Expand / collapse

    fileprivate func setCategoryExpanded(_ expanded: Bool, section: Int, animated: Bool) {
        guard categories.indices.contains(section), isCategoryExpanded(section) != expanded else { return }
        let paths = categories[section].items.indices.map { IndexPath(row: $0, section: section) }

        (tableView.headerView(forSection: section) as? CODCategoryHeaderView)?
            .setExpanded(expanded, animated: animated)

        if paths.isEmpty {
            storeCategoryExpanded(expanded, section: section)   // empty category: nothing to animate
            return
        }
        guard animated else {
            storeCategoryExpanded(expanded, section: section)
            UIView.performWithoutAnimation {
                tableView.reloadSections(IndexSet(integer: section), with: .none)
            }
            return
        }
        tableView.performBatchUpdates({
            self.storeCategoryExpanded(expanded, section: section)
            if expanded {
                self.tableView.insertRows(at: paths, with: .fade)
            } else {
                self.tableView.deleteRows(at: paths, with: .fade)
            }
        })
    }

    fileprivate func setAllCategoriesExpanded(_ expanded: Bool) {
        var changed: [Int] = []
        var paths: [IndexPath] = []
        for s in categories.indices where isCategoryExpanded(s) != expanded {
            changed.append(s)
            paths += categories[s].items.indices.map { IndexPath(row: $0, section: s) }
        }
        guard !changed.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        for s in changed {
            (tableView.headerView(forSection: s) as? CODCategoryHeaderView)?.setExpanded(expanded, animated: true)
        }
        tableView.performBatchUpdates({
            for s in changed { self.storeCategoryExpanded(expanded, section: s) }
            if expanded {
                self.tableView.insertRows(at: paths, with: .fade)
            } else {
                self.tableView.deleteRows(at: paths, with: .fade)
            }
        })
    }

    // MARK: Menus

    /// Left bar button menu (rebuilt each time it opens).
    fileprivate func makeCategoryLayoutMenu() -> UIMenu {
        let deferred = UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self else { completion([]); return }
            let hasCats = !self.categories.isEmpty
            let expand = UIAction(title: "Expand All Categories",
                                  image: UIImage(systemName: "rectangle.expand.vertical"),
                                  attributes: hasCats ? [] : [.disabled]) { [weak self] _ in
                self?.setAllCategoriesExpanded(true)
            }
            let collapse = UIAction(title: "Collapse All Categories",
                                    image: UIImage(systemName: "rectangle.compress.vertical"),
                                    attributes: hasCats ? [] : [.disabled]) { [weak self] _ in
                self?.setAllCategoriesExpanded(false)
            }
            let edit = UIAction(title: "Edit Categories…",
                                image: UIImage(systemName: "square.stack.3d.up")) { [weak self] _ in
                self?.showEditCategoriesSheet()
            }
            completion([
                UIMenu(options: .displayInline, children: [expand, collapse]),
                UIMenu(options: .displayInline, children: [edit]),
            ])
        }
        return UIMenu(title: "", children: [deferred])
    }

    /// Long-press menu on a category header.
    fileprivate func makeCategoryMenu(categoryID id: UUID) -> UIMenu? {
        guard let s = sectionIndex(forCategory: id) else { return nil }
        let cat = categories[s]
        let current = categoryColor(s)
        let expanded = isCategoryExpanded(s)

        let add = UIAction(title: "Add Task Here", image: UIImage(systemName: "plus.circle")) { [weak self] _ in
            guard let self, let s = self.sectionIndex(forCategory: id) else { return }
            self.promptAddItem(toSection: s)
        }
        let toggle = UIAction(title: expanded ? "Collapse" : "Expand",
                              image: UIImage(systemName: expanded ? "chevron.up" : "chevron.down")) { [weak self] _ in
            guard let self, let s = self.sectionIndex(forCategory: id) else { return }
            self.setCategoryExpanded(!expanded, section: s, animated: true)
        }
        let rename = UIAction(title: "Rename", image: UIImage(systemName: "pencil")) { [weak self] _ in
            self?.promptRenameCategory(id: id)
        }
        let colorActions: [UIMenuElement] = RSCodCategoryColor.allCases.map { c in
            UIAction(title: c.title, image: c.menuImage, state: c == current ? .on : .off) { [weak self] _ in
                self?.setCategoryColor(c, id: id)
            }
        }
        let colorMenu = UIMenu(title: "Change Color",
                               image: UIImage(systemName: "paintpalette"),
                               children: colorActions)
        let delete = UIAction(title: "Delete Category",
                              image: UIImage(systemName: "trash"),
                              attributes: .destructive) { [weak self] _ in
            self?.confirmDeleteCategory(id: id)
        }

        return UIMenu(title: cat.name, children: [
            UIMenu(options: .displayInline, children: [add, toggle]),
            UIMenu(options: .displayInline, children: [rename, colorMenu]),
            UIMenu(options: .displayInline, children: [delete]),
        ])
    }

    fileprivate func setCategoryColor(_ color: RSCodCategoryColor, id: UUID) {
        guard let s = sectionIndex(forCategory: id), let key = categoryKey(s) else { return }
        RSCodCategoryPrefs.setColor(color, key: key)
        UISelectionFeedbackGenerator().selectionChanged()
        (tableView.headerView(forSection: s) as? CODCategoryHeaderView)?.setColor(color.color, animated: true)
    }

    fileprivate func renameCategory(at s: Int, to name: String) {
        guard categories.indices.contains(s) else { return }
        let oldKey = categoryKey(s)
        categories[s].name = name
        if let oldKey, let newKey = categoryKey(s) { RSCodCategoryPrefs.move(from: oldKey, to: newKey) }
        tableView.reloadSections(IndexSet(integer: s), with: .none)
        saveData()
    }

    fileprivate func promptRenameCategory(id: UUID) {
        guard let s = sectionIndex(forCategory: id) else { return }
        let alert = UIAlertController(title: "Rename Category", message: nil, preferredStyle: .alert)
        let currentName = categories[s].name
        alert.addTextField { tf in
            tf.text = currentName
            tf.autocapitalizationType = .words
            tf.tintColor = CODDS.accent
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            guard let self, let raw = alert.textFields?.first?.text else { return }
            let name = raw.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, let s = self.sectionIndex(forCategory: id) else { return }
            self.renameCategory(at: s, to: name)
        })
        present(alert, animated: true) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                alert.textFields?.first?.becomeFirstResponder()
            }
        }
    }

    fileprivate func confirmDeleteCategory(id: UUID) {
        guard let s = sectionIndex(forCategory: id) else { return }
        let cat = categories[s]
        let n = cat.items.count
        let alert = UIAlertController(
            title: "Delete “\(cat.name)”?",
            message: n == 0 ? nil : "Its \(n) task\(n == 1 ? "" : "s") will be removed too.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self, let s = self.sectionIndex(forCategory: id) else { return }
            self.deleteCategory(section: s)
        })
        present(alert, animated: true)
    }

    // MARK: Drag-hover auto-expand (0.6 s)

    fileprivate func scheduleHoverExpand(section: Int) {
        if hoverExpandSection == section { return }
        cancelHoverExpand()
        hoverExpandSection = section
        (tableView.headerView(forSection: section) as? CODCategoryHeaderView)?.setDropHighlighted(true)

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.hoverExpandSection == section else { return }
            (self.tableView.headerView(forSection: section) as? CODCategoryHeaderView)?.setDropHighlighted(false)
            self.hoverExpandSection = nil
            self.hoverExpandWork = nil
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.setCategoryExpanded(true, section: section, animated: true)
        }
        hoverExpandWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    fileprivate func cancelHoverExpand() {
        hoverExpandWork?.cancel()
        hoverExpandWork = nil
        if let s = hoverExpandSection {
            (tableView.headerView(forSection: s) as? CODCategoryHeaderView)?.setDropHighlighted(false)
        }
        hoverExpandSection = nil
    }

    /// Section whose header contains the point (table coordinates).
    fileprivate func headerSection(at point: CGPoint) -> Int? {
        for s in categories.indices where tableView.rectForHeader(inSection: s).contains(point) {
            return s
        }
        return nil
    }

    /// Section under the point (header + rows); clamps above/below to first/last.
    fileprivate func sectionForCategoryDrop(at point: CGPoint) -> Int? {
        guard !categories.isEmpty else { return nil }
        for s in categories.indices where tableView.rect(forSection: s).contains(point) {
            return s
        }
        if point.y < tableView.rect(forSection: 0).minY { return 0 }
        return categories.count - 1
    }

    // MARK: Moves

    fileprivate func moveTask(itemID: UUID, fromCategory catID: UUID,
                              toSection: Int, row: Int, coordinatorItem: UITableViewDropItem?,
                              coordinator: UITableViewDropCoordinator) {
        guard let fromS = sectionIndex(forCategory: catID),
              let fromR = categories[fromS].items.firstIndex(where: { $0.id == itemID }),
              categories.indices.contains(toSection) else { return }

        let source = IndexPath(row: fromR, section: fromS)
        let sourceVisible = isCategoryExpanded(fromS)
        let destVisible = isCategoryExpanded(toSection)

        let item = categories[fromS].items.remove(at: fromR)
        let toR = max(0, min(row, categories[toSection].items.count))
        categories[toSection].items.insert(item, at: toR)
        let dest = IndexPath(row: toR, section: toSection)

        if source != dest {
            if sourceVisible && destVisible {
                tableView.moveRow(at: source, to: dest)
            } else if sourceVisible {
                tableView.deleteRows(at: [source], with: .fade)
            } else if destVisible {
                tableView.insertRows(at: [dest], with: .fade)
            }
        }
        if destVisible, let dropItem = coordinatorItem {
            _ = coordinator.drop(dropItem.dragItem, toRowAt: dest)
        }

        saveData()
        refreshCategoryHeader(fromS)
        if toSection != fromS { refreshCategoryHeader(toSection) }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        if isSyncList && toSection != fromS {
            notifyItemEdited(item: item, category: categories[toSection].name)
        }
    }

    fileprivate func moveCategory(id: UUID, toSection target: Int) {
        guard let from = sectionIndex(forCategory: id) else { return }
        let to = max(0, min(target, categories.count - 1))
        guard from != to else { return }
        let cat = categories.remove(at: from)
        categories.insert(cat, at: to)
        tableView.moveSection(from, toSection: to)
        saveData()
        UISelectionFeedbackGenerator().selectionChanged()
    }
}

// MARK: - Drag & drop (tasks between categories, category reorder)

extension RSCodViewController: UITableViewDragDelegate, UITableViewDropDelegate {

    func tableView(_ tableView: UITableView, itemsForBeginning session: UIDragSession,
                   at indexPath: IndexPath) -> [UIDragItem] {
        guard categories.indices.contains(indexPath.section),
              categories[indexPath.section].items.indices.contains(indexPath.row) else { return [] }
        let cat = categories[indexPath.section]
        let item = cat.items[indexPath.row]
        let dragItem = UIDragItem(itemProvider: NSItemProvider(object: item.name as NSString))
        dragItem.localObject = RSCodDragPayload.task(itemID: item.id, categoryID: cat.id)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        return [dragItem]
    }

    func tableView(_ tableView: UITableView,
                   dragPreviewParametersForRowAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        guard let cell = tableView.cellForRow(at: indexPath) else { return nil }
        let p = UIDragPreviewParameters()
        p.visiblePath = UIBezierPath(roundedRect: cell.bounds, cornerRadius: 12)
        p.backgroundColor = CODDS.bgElevated
        return p
    }

    func tableView(_ tableView: UITableView, canHandle session: UIDropSession) -> Bool {
        session.localDragSession != nil
    }

    func tableView(_ tableView: UITableView,
                   dropSessionDidUpdate session: UIDropSession,
                   withDestinationIndexPath destinationIndexPath: IndexPath?) -> UITableViewDropProposal {
        guard let payload = session.localDragSession?.items.first?.localObject as? RSCodDragPayload else {
            return UITableViewDropProposal(operation: .cancel)
        }
        let point = session.location(in: tableView)

        switch payload {
        case .category:
            cancelHoverExpand()
            return UITableViewDropProposal(operation: .move, intent: .unspecified)

        case .task:
            // Hovering a header: collapsed → auto-expand after 0.6 s.
            if let s = headerSection(at: point) {
                if !isCategoryExpanded(s) {
                    scheduleHoverExpand(section: s)
                    return UITableViewDropProposal(operation: .move, intent: .unspecified)
                }
                cancelHoverExpand()
                return UITableViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
            }
            cancelHoverExpand()
            // Never insert a visible row into a collapsed section.
            if let dest = destinationIndexPath,
               categories.indices.contains(dest.section),
               !isCategoryExpanded(dest.section) {
                return UITableViewDropProposal(operation: .move, intent: .unspecified)
            }
            return UITableViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
        }
    }

    func tableView(_ tableView: UITableView, dropSessionDidExit session: UIDropSession) {
        cancelHoverExpand()
    }

    func tableView(_ tableView: UITableView, dropSessionDidEnd session: UIDropSession) {
        cancelHoverExpand()
    }

    func tableView(_ tableView: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        let point = coordinator.session.location(in: tableView)
        let hoveredHeader = headerSection(at: point)
        cancelHoverExpand()

        guard let dropItem = coordinator.items.first,
              let payload = dropItem.dragItem.localObject as? RSCodDragPayload else { return }

        switch payload {
        case .category(let id):
            if let target = sectionForCategoryDrop(at: point) {
                moveCategory(id: id, toSection: target)
            }

        case .task(let itemID, let catID):
            let toSection: Int
            let row: Int
            if let s = hoveredHeader {
                // Dropped on a header: expanded → top of the category, collapsed → end.
                toSection = s
                row = isCategoryExpanded(s) ? 0 : categories[s].items.count
            } else if let dest = coordinator.destinationIndexPath, categories.indices.contains(dest.section) {
                toSection = dest.section
                row = isCategoryExpanded(dest.section) ? dest.row : categories[dest.section].items.count
            } else {
                return
            }
            moveTask(itemID: itemID, fromCategory: catID, toSection: toSection, row: row,
                     coordinatorItem: dropItem, coordinator: coordinator)
        }
    }
}

// MARK: - RS SETUP Legacy Format Importer


enum RSSetupImporter {

    private struct RSSetupRoot: Decodable {
        struct Content: Decodable {
            struct Entry: Decodable {
                let type: String
                let name: String
                let value: String?
            }
            let settings: [Entry]
        }
        let content: Content
    }

    /// Returns `nil` if `data` is not a recognisable RS SETUP JSON document.
    static func convert(from data: Data) -> [CODCategory]? {
        guard let root = try? JSONDecoder().decode(RSSetupRoot.self, from: data) else { return nil }

        var categories: [CODCategory] = []
        var current: CODCategory?

        for entry in root.content.settings {
            switch entry.type {
            case "category":
                if let prev = current { categories.append(prev) }
                current = CODCategory(name: entry.name)
            case "setting":
                guard current != nil else { continue }
                let item = CODItem(name: entry.name, value: entry.value ?? "")
                current!.items.append(item)
            default:
                break
            }
        }
        if let last = current { categories.append(last) }
        return categories.isEmpty ? nil : categories
    }
}

// MARK: - CODItemCell

class CODItemCell: UITableViewCell {
    static let reuseID = "CODItemCell"
    var onToggle: (() -> Void)?

    // Checkbox circle button
    private let checkButton: UIButton = {
        let b = UIButton(type: .custom)
        b.translatesAutoresizingMaskIntoConstraints = false
        return b
    }()

    // Name
    private let nameLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 15, weight: .medium)
        l.textColor = CODDS.textPrimary
        l.translatesAutoresizingMaskIntoConstraints = false
        l.setContentHuggingPriority(.defaultLow, for: .horizontal)
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }()

    // Value pill
    private let valuePill: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = CODDS.accent.withAlphaComponent(0.12)
        v.layer.cornerRadius = 8
        v.layer.borderWidth  = 1
        v.layer.borderColor  = CODDS.accent.withAlphaComponent(0.25).cgColor
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        return v
    }()

    private let valueLabel: UILabel = {
        let l = UILabel()
        l.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        l.textColor = CODDS.accent
        l.translatesAutoresizingMaskIntoConstraints = false
        l.setContentHuggingPriority(.required, for: .horizontal)
        return l
    }()

    // Chevron (edit hint)
    private let chevron: UIImageView = {
        let iv = UIImageView()
        iv.image = UIImage(systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        iv.tintColor = CODDS.textMuted
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.setContentHuggingPriority(.required, for: .horizontal)
        return iv
    }()

    // MARK: Init

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = CODDS.groupFill
        let sel = UIView(); sel.backgroundColor = UIColor(white: 1, alpha: 0.09); selectedBackgroundView = sel

        valuePill.addSubview(valueLabel)
        contentView.addSubview(checkButton)
        contentView.addSubview(nameLabel)
        contentView.addSubview(valuePill)
        contentView.addSubview(chevron)

        NSLayoutConstraint.activate([
            // Checkbox
            checkButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            checkButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            checkButton.widthAnchor.constraint(equalToConstant: 28),
            checkButton.heightAnchor.constraint(equalToConstant: 28),

            // Name
            nameLabel.leadingAnchor.constraint(equalTo: checkButton.trailingAnchor, constant: 12),
            nameLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            // Chevron
            chevron.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            chevron.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 10),

            // Value pill (between name and chevron)
            valuePill.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 8),
            valuePill.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -8),
            valuePill.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            // Value label inside pill
            valueLabel.topAnchor.constraint(equalTo: valuePill.topAnchor, constant: 5),
            valueLabel.bottomAnchor.constraint(equalTo: valuePill.bottomAnchor, constant: -5),
            valueLabel.leadingAnchor.constraint(equalTo: valuePill.leadingAnchor, constant: 10),
            valueLabel.trailingAnchor.constraint(equalTo: valuePill.trailingAnchor, constant: -10),
        ])

        checkButton.addTarget(self, action: #selector(checkTapped), for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Configure

    func configure(with item: CODItem) {
        let symConf = UIImage.SymbolConfiguration(pointSize: 20, weight: item.isChecked ? .medium : .light)

        if item.isChecked {
            checkButton.setImage(UIImage(systemName: "checkmark.circle.fill", withConfiguration: symConf), for: .normal)
            checkButton.tintColor = CODDS.accent

            // Strikethrough name
            let para = NSMutableAttributedString(string: item.name, attributes: [
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .strikethroughColor: CODDS.textMuted,
                .foregroundColor: CODDS.textMuted,
                .font: UIFont.systemFont(ofSize: 15, weight: .medium),
            ])
            nameLabel.attributedText = para

            valuePill.backgroundColor  = CODDS.textMuted.withAlphaComponent(0.1)
            valuePill.layer.borderColor = CODDS.textMuted.withAlphaComponent(0.2).cgColor
            valueLabel.textColor       = CODDS.textMuted
            chevron.alpha              = 0.3
        } else {
            checkButton.setImage(UIImage(systemName: "circle", withConfiguration: symConf), for: .normal)
            checkButton.tintColor = CODDS.border

            nameLabel.attributedText = nil
            nameLabel.text      = item.name
            nameLabel.textColor = CODDS.textPrimary
            nameLabel.font      = .systemFont(ofSize: 15, weight: .medium)

            valuePill.backgroundColor  = CODDS.accentDim
            valuePill.layer.borderColor = CODDS.accentBorder.cgColor
            valueLabel.textColor       = CODDS.accent
            chevron.alpha              = 1
        }

        // Show/hide value pill
        let hasValue = !item.value.trimmingCharacters(in: .whitespaces).isEmpty
        valuePill.isHidden = !hasValue
        chevron.isHidden   = false

        if item.value.contains("\n") {
            // Multi-line note: show a single-line preview, full text lives in the edit sheet.
            let firstLine = item.value
                .components(separatedBy: .newlines)
                .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? item.value
            valueLabel.text = firstLine + " …"
        } else {
            valueLabel.text = item.value
        }
    }

    @objc private func checkTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onToggle?()
    }
}
