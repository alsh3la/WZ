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
    private let profileHeaderView: UIView = {
        let v = UIView(); v.backgroundColor = .clear; return v
    }()
    
    private let profileCard: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.layer.cornerRadius = CODDS.radiusGroup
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
        v.layer.cornerRadius = 70
        return v
    }()
    
    private let avatarContainer: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.layer.cornerRadius = 32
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
        let cfg = UIImage.SymbolConfiguration(pointSize: 28, weight: .light)
        iv.image = UIImage(systemName: "person.crop.circle.fill", withConfiguration: cfg)
        iv.tintColor = CODDS.accent.withAlphaComponent(0.7)
        return iv
    }()
    
    private let cameraBadge: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = CODDS.accent
        v.layer.cornerRadius = 11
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
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .medium))
        return iv
    }()
    
    private let usernameLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 17, weight: .semibold)
        l.textColor = CODDS.textPrimary
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()
    
    // List switcher pill
    private let listPill: UIButton = {
        let b = UIButton(type: .system)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.backgroundColor = CODDS.accent.withAlphaComponent(0.12)
        b.layer.cornerRadius = 10
        b.layer.borderWidth  = 1
        b.layer.borderColor  = CODDS.accent.withAlphaComponent(0.25).cgColor
        b.contentEdgeInsets  = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 8)
        b.titleLabel?.font   = .systemFont(ofSize: 12, weight: .medium)
        b.setTitleColor(CODDS.accent, for: .normal)
        b.setImage(UIImage(systemName: "chevron.up.chevron.down",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)), for: .normal)
        b.tintColor = CODDS.accent
        b.semanticContentAttribute = .forceRightToLeft
        b.imageEdgeInsets = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
        return b
    }()
    
    // Push-to-Drive icon, sits right of the list pill (uploads RS COD lists to Drive "Other").
    private let listPushButton: UIButton = {
        let b = UIButton(type: .system)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.setImage(UIImage(systemName: "icloud.and.arrow.up",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)), for: .normal)
        b.tintColor = CODDS.accent
        b.backgroundColor = CODDS.accent.withAlphaComponent(0.12)
        b.layer.cornerRadius = 10
        b.layer.borderWidth  = 1
        b.layer.borderColor  = CODDS.accent.withAlphaComponent(0.25).cgColor
        return b
    }()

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
                NotificationCenter.default.addObserver(self, selector: #selector(rscodListsDidChangeExternally),
                                               name: .rscodListsChanged, object: nil)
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
        cameraIcon.translatesAutoresizingMaskIntoConstraints = false
        cameraBadge.addSubview(cameraIcon)
        
        avatarImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarContainer.addSubview(avatarImageView)
        
        [profileGlow, avatarContainer, cameraBadge, usernameLabel, listPill, listPushButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            profileCard.addSubview($0)
        }
        
        profileCard.translatesAutoresizingMaskIntoConstraints = false
        profileHeaderView.addSubview(profileCard)
        
        NSLayoutConstraint.activate([
            // Glow blob
            profileGlow.widthAnchor.constraint(equalToConstant: 120),
            profileGlow.heightAnchor.constraint(equalToConstant: 120),
            profileGlow.trailingAnchor.constraint(equalTo: profileCard.trailingAnchor, constant: 30),
            profileGlow.topAnchor.constraint(equalTo: profileCard.topAnchor, constant: -30),
            
            // Avatar
            avatarContainer.leadingAnchor.constraint(equalTo: profileCard.leadingAnchor, constant: 16),
            avatarContainer.centerYAnchor.constraint(equalTo: profileCard.centerYAnchor),
            avatarContainer.widthAnchor.constraint(equalToConstant: 64),
            avatarContainer.heightAnchor.constraint(equalToConstant: 64),
            
            avatarImageView.topAnchor.constraint(equalTo: avatarContainer.topAnchor),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor),
            
            // Camera badge
            cameraBadge.widthAnchor.constraint(equalToConstant: 22),
            cameraBadge.heightAnchor.constraint(equalToConstant: 22),
            cameraBadge.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor, constant: 4),
            cameraBadge.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor, constant: 4),
            
            cameraIcon.centerXAnchor.constraint(equalTo: cameraBadge.centerXAnchor),
            cameraIcon.centerYAnchor.constraint(equalTo: cameraBadge.centerYAnchor),
            cameraIcon.widthAnchor.constraint(equalToConstant: 11),
            cameraIcon.heightAnchor.constraint(equalToConstant: 11),
            
            // Username — upper half of text area
            usernameLabel.leadingAnchor.constraint(equalTo: avatarContainer.trailingAnchor, constant: 14),
            usernameLabel.trailingAnchor.constraint(equalTo: profileCard.trailingAnchor, constant: -16),
            usernameLabel.bottomAnchor.constraint(equalTo: profileCard.centerYAnchor, constant: -3),
            
            // List pill — lower half
            listPill.leadingAnchor.constraint(equalTo: usernameLabel.leadingAnchor),
            listPill.topAnchor.constraint(equalTo: profileCard.centerYAnchor, constant: 5),

            // Push icon — right of the list pill
            listPushButton.leadingAnchor.constraint(equalTo: listPill.trailingAnchor, constant: 8),
            listPushButton.centerYAnchor.constraint(equalTo: listPill.centerYAnchor),
            listPushButton.widthAnchor.constraint(equalToConstant: 30),
            listPushButton.heightAnchor.constraint(equalToConstant: 30),
            listPushButton.trailingAnchor.constraint(lessThanOrEqualTo: profileCard.trailingAnchor, constant: -12),
            
            // Card
            profileCard.heightAnchor.constraint(equalToConstant: 90),
            profileCard.topAnchor.constraint(equalTo: profileHeaderView.topAnchor, constant: 12),
            profileCard.leadingAnchor.constraint(equalTo: profileHeaderView.leadingAnchor, constant: 16),
            profileCard.trailingAnchor.constraint(equalTo: profileHeaderView.trailingAnchor, constant: -16),
            profileCard.bottomAnchor.constraint(equalTo: profileHeaderView.bottomAnchor, constant: -12),
        ])
        
        // Avatar tap → photo picker
        let avatarTap = UITapGestureRecognizer(target: self, action: #selector(avatarTapped))
        avatarContainer.isUserInteractionEnabled = true
        avatarContainer.addGestureRecognizer(avatarTap)
        
        // Username tap → edit name
        let nameTap = UITapGestureRecognizer(target: self, action: #selector(editUsernameTapped))
        usernameLabel.isUserInteractionEnabled = true
        usernameLabel.addGestureRecognizer(nameTap)
        
        // List pill tap → switcher
        listPill.addTarget(self, action: #selector(listPillTapped), for: .touchUpInside)
        listPushButton.addTarget(self, action: #selector(pushToDriveTapped), for: .touchUpInside)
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
    
     func updateListPill() {
        let name = lists.isEmpty ? "No List" : lists[activeIndex].name
        listPill.setTitle(name, for: .normal)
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
            let cfg = UIImage.SymbolConfiguration(pointSize: 28, weight: .light)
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
        view.addSubview(emptyView)
        tableView.showsVerticalScrollIndicator = false
        tableView.showsHorizontalScrollIndicator = false
        tableView.delegate   = self
        tableView.dataSource = self
        tableView.register(CODItemCell.self, forCellReuseIdentifier: CODItemCell.reuseID)
        
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            
            emptyView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -40),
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
    }
    
    // Alias so older call sites still compile.
    // pushLocalTasks() is defined in RScodviewcontroller+sync.swift.
    private func saveData() { saveLists() }
    
     func refreshEmpty() {
        let hasData = !lists.isEmpty && (!categories.isEmpty)
        emptyView.isHidden = hasData
        tableView.isHidden = !hasData
        // Ensure header always stays visible
        if tableView.tableHeaderView == nil { installProfileHeader() }
    }
    
    // MARK: - List Management
    
    @objc private func listPillTapped() { showListSwitcher() }

    /// Uploads all RS COD lists to Drive → Sync/Other/rscod-lists.json (DriveSyncTarget.rscod).
    @objc private func pushToDriveTapped() {
        guard GoogleAuth.shared.isSignedIn else { showToast("Sign in under Drive Sync first"); return }
        guard !DriveSyncEngine.shared.busy else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        saveLists()
        showToast("Uploading to Drive…")
        Task { @MainActor [weak self] in
            await DriveSyncEngine.shared.sync(.rscod, upload: true)
            let status = DriveSyncEngine.shared.status[.rscod] ?? ""
            self?.showToast(status.hasPrefix("Uploaded") ? "Uploaded to Drive ✓" : status)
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
        saveLists()
        updateListPill()
        tableView.reloadData()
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
        categories[section].items.count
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
        let cat = categories[section]
        
        let container = UIView()
        container.backgroundColor = .clear
        
        // Category name
        let nameLabel = UILabel()
        nameLabel.text = cat.name.uppercased()
        nameLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        nameLabel.textColor = CODDS.textMuted
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        
        // Item count badge
        let countBadge = makeBadge(count: cat.items.count)
        
        // Edit button
        let editBtn = iconButton(systemName: "pencil", tag: section, selector: #selector(editCategoryTapped(_:)))
        
        // Add-to-section button
        let addBtn = iconButton(systemName: "plus", tag: section, selector: #selector(addToSectionTapped(_:)))
        
        [nameLabel, countBadge, editBtn, addBtn].forEach { container.addSubview($0) }
        
        NSLayoutConstraint.activate([
            nameLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            nameLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            
            countBadge.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 8),
            countBadge.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            
            addBtn.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            addBtn.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            addBtn.widthAnchor.constraint(equalToConstant: 28),
            addBtn.heightAnchor.constraint(equalToConstant: 28),
            
            editBtn.trailingAnchor.constraint(equalTo: addBtn.leadingAnchor, constant: -2),
            editBtn.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            editBtn.widthAnchor.constraint(equalToConstant: 28),
            editBtn.heightAnchor.constraint(equalToConstant: 28),
        ])
        
        return container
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
    
    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat { 44 }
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
                self.categories[index].name = name
                self.tableView.reloadSections(IndexSet(integer: index), with: .none)
                self.saveData()
            },
            onDelete: { [weak self] index in
                guard let self, index < self.categories.count else { return }
                self.deleteCategory(section: index)
            }
        )
    }
    
    private func deleteCategory(section: Int) {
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
