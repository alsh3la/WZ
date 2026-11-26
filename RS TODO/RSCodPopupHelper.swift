//
//  RSCodPopupHelper.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  DS.swift
//  RS Infinity
//
//  Created by RS on 24/03/2026.
//


import UIKit


// MARK: - RSCodPopupHelper (namespace)

enum RSCodPopupHelper {

    // MARK: Options Menu (replaces ··· nav-bar UIMenu)

    struct OptionsMenuConfig {
        var onNewList:       () -> Void
        var onSwitchList:    () -> Void
        var onDeleteList:    () -> Void
        var onNewCategory:   () -> Void
        var onExportJSON:    () -> Void
        var onImportJSON:    () -> Void
        var onScreenshot:    () -> Void
        var onClearChecked:  () -> Void
        var onClipboard:     () -> Void
        var onSmartImport:   () -> Void = {}
    }

    static func showOptionsMenu(on parent: UIViewController, config: OptionsMenuConfig) {
        let vc = OptionsMenuViewController(config: config)
        present(vc, on: parent)
    }

    // MARK: Switch List

    struct ListRow {
        var name: String
        var categoryCount: Int
        var isActive: Bool
    }

    static func showSwitchList(on parent: UIViewController,
                               lists: [ListRow],
                               onSelect:  @escaping (Int) -> Void,
                               onNew:     @escaping (String) -> Void,
                               onRename:  @escaping (Int, String) -> Void,
                               onDelete:  @escaping (Int) -> Void) {
        let vc = SwitchListViewController(lists: lists,
                                          onSelect: onSelect,
                                          onNew: onNew,
                                          onRename: onRename,
                                          onDelete: onDelete)
        present(vc, on: parent)
    }

    // MARK: Add to… (category picker before adding item)

    static func showAddTo(on parent: UIViewController,
                          categories: [String],
                          completion: @escaping (Int) -> Void) {
        let vc = AddToViewController(categories: categories, completion: completion)
        present(vc, on: parent)
    }

    // MARK: Edit Categories

    struct CategoryRow {
        var name: String
        var itemCount: Int
    }

    static func showEditCategories(on parent: UIViewController,
                                   rows: [CategoryRow],
                                   onAdd:    @escaping (String) -> Void,
                                   onRename: @escaping (Int, String) -> Void,
                                   onDelete: @escaping (Int) -> Void) {
        let vc = EditCategoriesViewController(rows: rows,
                                              onAdd: onAdd,
                                              onRename: onRename,
                                              onDelete: onDelete)
        present(vc, on: parent)
    }

    // MARK: Add Item

    static func showAddItem(on parent: UIViewController,
                            categories: [String],
                            preselected: Int = 0,
                            completion: @escaping (_ categoryIndex: Int, _ name: String, _ value: String) -> Void) {
        let vc = AddItemViewController(categories: categories,
                                       preselected: preselected,
                                       completion: completion)
        present(vc, on: parent)
    }

    // MARK: Edit Item

    static func showEditItem(on parent: UIViewController,
                             name: String,
                             value: String,
                             completion: @escaping (_ name: String, _ value: String) -> Void) {
        let vc = EditItemViewController(itemName: name, itemValue: value, completion: completion)
        present(vc, on: parent)
    }

    // MARK: - Internal sheet presenter

    private static func present(_ sheet: RSCodSheetViewController, on parent: UIViewController) {
        sheet.modalPresentationStyle = .overFullScreen
        sheet.modalTransitionStyle   = .crossDissolve
        parent.present(sheet, animated: false) {
            sheet.animateIn()
        }
    }
}

// MARK: - Base Sheet ViewController

class RSCodSheetViewController: UIViewController {

    // Dim overlay
    private let dimView: UIView = {
        let v = UIView()
        v.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        v.alpha = 0
        return v
    }()

    // Draggable card
    let card: UIView = {
        let v = UIView()
        v.backgroundColor = CODDS.bgCard
        v.layer.cornerRadius = 24
        v.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        v.layer.borderWidth = 1
        v.layer.borderColor = CODDS.border.cgColor
        v.clipsToBounds = true
        return v
    }()

    // Drag handle
    private let handle: UIView = {
        let v = UIView()
        v.backgroundColor = CODDS.border
        v.layer.cornerRadius = 2.5
        return v
    }()

    // Content area (subclasses add views here)
    let contentStack: UIStackView = {
        let sv = UIStackView()
        sv.axis      = .vertical
        sv.spacing   = 0
        sv.alignment = .fill
        return sv
    }()

    var cardBottomConstraint: NSLayoutConstraint!

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupBase()
    }

    private func setupBase() {
        view.addSubview(dimView)
        view.addSubview(card)
        card.addSubview(handle)
        card.addSubview(contentStack)

        dimView.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        handle.translatesAutoresizingMaskIntoConstraints = false
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        cardBottomConstraint = card.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: 600)

        NSLayoutConstraint.activate([
            dimView.topAnchor.constraint(equalTo: view.topAnchor),
            dimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            card.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cardBottomConstraint,

            handle.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            handle.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            handle.widthAnchor.constraint(equalToConstant: 36),
            handle.heightAnchor.constraint(equalToConstant: 5),

            contentStack.topAnchor.constraint(equalTo: handle.bottomAnchor, constant: 8),
            contentStack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: card.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])

        // Dismiss on dim tap
        let tap = UITapGestureRecognizer(target: self, action: #selector(dimTapped))
        dimView.addGestureRecognizer(tap)

        // Tap anywhere on the card to dismiss the keyboard
        let keyboardDismissTap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        keyboardDismissTap.cancelsTouchesInView = false
        card.addGestureRecognizer(keyboardDismissTap)

       
        // Pan-to-dismiss
                let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
                card.addGestureRecognizer(pan)

                // Keyboard observers
                NotificationCenter.default.addObserver(
                    self, selector: #selector(keyboardWillShow(_:)),
                    name: UIResponder.keyboardWillShowNotification, object: nil)
                NotificationCenter.default.addObserver(
                    self, selector: #selector(keyboardWillHide(_:)),
                    name: UIResponder.keyboardWillHideNotification, object: nil)
            }

            @objc func dismissKeyboard() {
                view.endEditing(true)
            }

            @objc func keyboardWillShow(_ notification: Notification) {
                guard let info = notification.userInfo,
                      let frame = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
                
                let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
                
                UIView.animate(withDuration: duration, delay: 0, options: .curveEaseOut) {
                    // Push the card up by exactly the keyboard's height
                    self.cardBottomConstraint.constant = -frame.height
                    self.view.layoutIfNeeded()
                }
            }

            @objc func keyboardWillHide(_ notification: Notification) {
                let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
                
                UIView.animate(withDuration: duration, delay: 0, options: .curveEaseIn) {
                    // Drop it back down to the bottom
                    self.cardBottomConstraint.constant = 0
                    self.view.layoutIfNeeded()
                }
            }

            deinit {
                NotificationCenter.default.removeObserver(self)
            }

    

    func animateIn() {
        view.layoutIfNeeded()
        cardBottomConstraint.constant = 0
        UIView.animate(withDuration: 0.32, delay: 0,
                       usingSpringWithDamping: 0.85, initialSpringVelocity: 0.4) {
            self.dimView.alpha = 1
            self.view.layoutIfNeeded()
        }
    }

   

    func animateOut(completion: (() -> Void)? = nil) {
        view.endEditing(true)
        cardBottomConstraint.constant = card.frame.height + 40
        UIView.animate(withDuration: 0.28, delay: 0, options: .curveEaseIn) {
            self.dimView.alpha = 0
            self.view.layoutIfNeeded()
        } completion: { _ in
            self.dismiss(animated: false, completion: completion)
        }
    }

    @objc private func dimTapped() { animateOut() }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: view)
        switch gesture.state {
        case .changed:
            if translation.y > 0 {
                cardBottomConstraint.constant = translation.y
                let progress = min(translation.y / 200, 1)
                dimView.alpha = 1 - (progress * 0.6)
                view.layoutIfNeeded()
            }
        case .ended:
            if translation.y > 120 || gesture.velocity(in: view).y > 600 {
                animateOut()
            } else {
                cardBottomConstraint.constant = 0
                UIView.animate(withDuration: 0.3, delay: 0,
                               usingSpringWithDamping: 0.8, initialSpringVelocity: 0.3) {
                    self.dimView.alpha = 1
                    self.view.layoutIfNeeded()
                }
            }
        default: break
        }
    }

    // MARK: Shared builder helpers

    func makeHeader(title: String, subtitle: String? = nil) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear

        let titleLabel = UILabel()
        titleLabel.text      = title
        titleLabel.font      = CODDS.rounded(17, .bold)
        titleLabel.textColor = CODDS.textPrimary

        let closeBtn = UIButton(type: .system)
        let cfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        closeBtn.setImage(UIImage(systemName: "xmark", withConfiguration: cfg), for: .normal)
        closeBtn.tintColor = CODDS.textSecond
        closeBtn.backgroundColor = CODDS.bgInput
        closeBtn.layer.cornerRadius = 14
        closeBtn.layer.borderWidth  = 1
        closeBtn.layer.borderColor  = CODDS.border.cgColor
        closeBtn.addTarget(self, action: #selector(dimTapped), for: .touchUpInside)

        container.addSubview(titleLabel)
        container.addSubview(closeBtn)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.translatesAutoresizingMaskIntoConstraints   = false

        var constraints: [NSLayoutConstraint] = [
            titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            titleLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            closeBtn.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            closeBtn.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 28),
            closeBtn.heightAnchor.constraint(equalToConstant: 28),
        ]

        if let subtitle = subtitle {
            let sub = UILabel()
            sub.text      = subtitle
            sub.font      = .systemFont(ofSize: 13)
            sub.textColor = CODDS.textSecond
            container.addSubview(sub)
            sub.translatesAutoresizingMaskIntoConstraints = false
            constraints += [
                sub.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
                sub.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
                sub.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            ]
        } else {
            constraints.append(titleLabel.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14))
        }

        NSLayoutConstraint.activate(constraints)

        let divider = UIView()
        divider.backgroundColor = CODDS.border
        container.addSubview(divider)
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 0.5),
        ])

        return container
    }

    func makeInput(placeholder: String, text: String = "", keyboard: UIKeyboardType = .default) -> UITextField {
        let tf = UITextField()
        tf.placeholder = placeholder
        tf.text        = text
        tf.keyboardType      = keyboard
        tf.returnKeyType     = .done
        tf.backgroundColor   = CODDS.bgInput
        tf.textColor         = CODDS.textPrimary
        tf.font              = .systemFont(ofSize: 15)
        tf.tintColor         = CODDS.accent
        tf.layer.cornerRadius = 10
        tf.layer.borderWidth  = 1
        tf.layer.borderColor  = CODDS.border.cgColor

        tf.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: CODDS.textMuted])

        let paddingView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 44))
        tf.leftView      = paddingView
        tf.leftViewMode  = .always
        tf.rightView     = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 44))
        tf.rightViewMode = .always

        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.heightAnchor.constraint(equalToConstant: 46).isActive = true
        return tf
    }

    func makeFieldLabel(_ text: String) -> UILabel {
        let l = UILabel()
        l.text      = text.uppercased()
        l.font      = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = CODDS.textSecond
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }

    func makePrimaryButton(title: String, target: Any?, action: Selector) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        b.setTitleColor(.white, for: .normal)
        b.backgroundColor = CODDS.accent
        b.layer.cornerRadius = 13
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 50).isActive = true
        b.addTarget(target, action: action, for: .touchUpInside)
        return b
    }

    func makeCancelButton(target: Any?, action: Selector) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle("Cancel", for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        b.setTitleColor(CODDS.textSecond, for: .normal)
        b.backgroundColor = CODDS.bgElevated
        b.layer.cornerRadius = 13
        b.layer.borderWidth  = 1
        b.layer.borderColor  = CODDS.border.cgColor
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 50).isActive = true
        b.addTarget(target, action: action, for: .touchUpInside)
        return b
    }

    func padding(_ amount: CGFloat) -> UIView {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.heightAnchor.constraint(equalToConstant: amount).isActive = true
        return v
    }

    func hDivider() -> UIView {
        let v = UIView()
        v.backgroundColor = CODDS.border
        v.translatesAutoresizingMaskIntoConstraints = false
        v.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        return v
    }

    func hPadded(_ view: UIView, h: CGFloat = 20) -> UIView {
        let wrap = UIView()
        wrap.backgroundColor = .clear
        wrap.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: wrap.topAnchor),
            view.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: h),
            view.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -h),
        ])
        return wrap
    }
}

// MARK: - OptionsMenuViewController

private class OptionsMenuViewController: RSCodSheetViewController {

    private let config: RSCodPopupHelper.OptionsMenuConfig

    init(config: RSCodPopupHelper.OptionsMenuConfig) {
        self.config = config
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        build()
    }

    private func build() {
        contentStack.addArrangedSubview(makeHeader(title: "Options"))
        contentStack.addArrangedSubview(padding(8))

        let items: [(String, String, String, (() -> Void), Bool)] = [
            ("plus.rectangle.on.rectangle", "purple", "New List",          config.onNewList,      false),
            ("list.bullet.indent",          "blue",   "Switch List",       config.onSwitchList,   false),
            ("trash",                       "danger", "Delete List",       config.onDeleteList,   true),
            ("folder.badge.plus",           "purple", "New Category",      config.onNewCategory,  false),
            ("square.and.arrow.up",         "green",  "Export JSON",       config.onExportJSON,   false),
            ("square.and.arrow.down",       "green",  "Import JSON",       config.onImportJSON,   false),
            ("text.badge.plus",             "purple", "Smart Import",      config.onSmartImport,  false),
            ("doc.on.clipboard",            "blue",   "Cloud Clipboard",   config.onClipboard,    false),
            ("camera.viewfinder",           "blue",   "Screenshot",        config.onScreenshot,   false),
            ("checkmark.circle",            "danger", "Clear All Checked", config.onClearChecked, true),
        ]
        let separatorIndices: Set<Int> = [1, 3, 7, 9]

        for (i, item) in items.enumerated() {
            let (icon, color, title, action, isDanger) = item

            if separatorIndices.contains(i) {
                contentStack.addArrangedSubview(padding(4))
                contentStack.addArrangedSubview(hDivider())
                contentStack.addArrangedSubview(padding(4))
            }

            contentStack.addArrangedSubview(
                makeMenuItem(icon: icon, color: color, title: title, isDanger: isDanger, action: action)
            )
        }

        contentStack.addArrangedSubview(padding(12))
    }

    private func makeMenuItem(icon: String,
                               color: String,
                               title: String,
                               isDanger: Bool,
                               action: @escaping () -> Void) -> UIView {

        let container = UIControl()
        container.backgroundColor = .clear

        // Icon badge
        let iconBg = UIView()
        iconBg.layer.cornerRadius = 8
        switch color {
        case "purple": iconBg.backgroundColor = CODDS.accent.withAlphaComponent(0.12)
        case "green":  iconBg.backgroundColor = CODDS.success.withAlphaComponent(0.12)
        case "blue":   iconBg.backgroundColor = CODDS.blue.withAlphaComponent(0.12)
        case "danger": iconBg.backgroundColor = CODDS.danger.withAlphaComponent(0.12)
        default:       iconBg.backgroundColor = CODDS.border
        }

        let iconView = UIImageView()
        let cfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        iconView.image = UIImage(systemName: icon, withConfiguration: cfg)
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = isDanger ? CODDS.danger :
                             color == "green" ? CODDS.success :
                             color == "blue"  ? CODDS.blue :
                             CODDS.accent

        let titleLabel = UILabel()
        titleLabel.text      = title
        titleLabel.font      = .systemFont(ofSize: 15, weight: .medium)
        titleLabel.textColor = isDanger ? CODDS.danger : CODDS.textPrimary

        [iconBg, iconView, titleLabel].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview($0)
        }

        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 50),

            iconBg.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            iconBg.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            iconBg.widthAnchor.constraint(equalToConstant: 34),
            iconBg.heightAnchor.constraint(equalToConstant: 34),

            iconView.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 17),
            iconView.heightAnchor.constraint(equalToConstant: 17),

            titleLabel.leadingAnchor.constraint(equalTo: iconBg.trailingAnchor, constant: 12),
            titleLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])

        // Highlight
        container.addTarget(self, action: #selector(menuItemHighlight(_:)), for: .touchDown)
        container.addTarget(self, action: #selector(menuItemUnhighlight(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        // Store action
        let closure = ClosureWrapper(action)
        objc_setAssociatedObject(container, &AssociatedKeys.action, closure, .OBJC_ASSOCIATION_RETAIN)
        container.addTarget(self, action: #selector(menuItemTapped(_:)), for: .touchUpInside)

        return container
    }

    @objc private func menuItemHighlight(_ sender: UIControl) {
        UIView.animate(withDuration: 0.1) {
            sender.backgroundColor = CODDS.bgElevated
        }
    }
    @objc private func menuItemUnhighlight(_ sender: UIControl) {
        UIView.animate(withDuration: 0.15) {
            sender.backgroundColor = .clear
        }
    }
    @objc private func menuItemTapped(_ sender: UIControl) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard let wrapper = objc_getAssociatedObject(sender, &AssociatedKeys.action) as? ClosureWrapper else { return }
        animateOut { wrapper.closure() }
    }
}

// MARK: - SwitchListViewController

private class SwitchListViewController: RSCodSheetViewController,
    UITableViewDelegate, UITableViewDataSource {

    private var lists:     [RSCodPopupHelper.ListRow]
    private let onSelect:  (Int) -> Void
    private let onNew:     (String) -> Void
    private let onRename:  (Int, String) -> Void
    private let onDelete:  (Int) -> Void

    private let tableView  = UITableView(frame: .zero, style: .plain)
    private let newField   = UITextField()
    private let createBtn  = UIButton(type: .system)

    // Tracks which row is showing its action buttons
    private var expandedIndex: Int? = nil

    init(lists:     [RSCodPopupHelper.ListRow],
         onSelect:  @escaping (Int) -> Void,
         onNew:     @escaping (String) -> Void,
         onRename:  @escaping (Int, String) -> Void,
         onDelete:  @escaping (Int) -> Void) {
        self.lists    = lists
        self.onSelect = onSelect
        self.onNew    = onNew
        self.onRename = onRename
        self.onDelete = onDelete
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        build()
    }

    // MARK: Build

    private func build() {
        contentStack.addArrangedSubview(makeHeader(
            title: "My Lists",
            subtitle: "\(lists.count) list\(lists.count == 1 ? "" : "s")"))
        contentStack.addArrangedSubview(padding(8))

        // List table
        tableView.delegate        = self
        tableView.dataSource      = self
        tableView.register(ListCell.self, forCellReuseIdentifier: ListCell.id)
        tableView.backgroundColor = .clear
        tableView.separatorStyle  = .none
        tableView.isScrollEnabled = false
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.heightAnchor.constraint(
            equalToConstant: CGFloat(lists.count) * ListCell.rowH).isActive = true
        contentStack.addArrangedSubview(tableView)

        contentStack.addArrangedSubview(hDivider())
        contentStack.addArrangedSubview(padding(12))

        // New-list row
        buildNewListRow()
        contentStack.addArrangedSubview(padding(16))
    }

    private func buildNewListRow() {
        // Field
        newField.placeholder = "New list name…"
        newField.backgroundColor    = CODDS.bgInput
        newField.textColor          = CODDS.textPrimary
        newField.tintColor          = CODDS.accent
        newField.font               = .systemFont(ofSize: 14)
        newField.layer.cornerRadius = 10
        newField.layer.borderWidth  = 1
        newField.layer.borderColor  = CODDS.border.cgColor
        newField.attributedPlaceholder = NSAttributedString(
            string: "New list name…",
            attributes: [.foregroundColor: CODDS.textMuted])
        let pad = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 42))
        newField.leftView      = pad
        newField.leftViewMode  = .always
        newField.rightView     = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 42))
        newField.rightViewMode = .always
        newField.returnKeyType = .done
        newField.delegate      = self
        newField.translatesAutoresizingMaskIntoConstraints = false
        newField.heightAnchor.constraint(equalToConstant: 42).isActive = true

        // Create button
        createBtn.setTitle("+ Create", for: .normal)
        createBtn.titleLabel?.font    = .systemFont(ofSize: 14, weight: .semibold)
        createBtn.setTitleColor(.white, for: .normal)
        createBtn.backgroundColor    = CODDS.accent
        createBtn.layer.cornerRadius = 10
        createBtn.translatesAutoresizingMaskIntoConstraints = false
        createBtn.heightAnchor.constraint(equalToConstant: 42).isActive = true
        createBtn.widthAnchor.constraint(equalToConstant: 88).isActive = true
        createBtn.addTarget(self, action: #selector(createTapped), for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [newField, createBtn])
        row.axis    = .horizontal
        row.spacing = 8
        contentStack.addArrangedSubview(hPadded(row))
    }

    // MARK: Create

    @objc private func createTapped() {
        guard let name = newField.text?.trimmingCharacters(in: .whitespaces),
              !name.isEmpty else { shakeField(); return }

        let newRow = RSCodPopupHelper.ListRow(name: name, categoryCount: 0, isActive: false)
        lists.append(newRow)

        let insertIP = IndexPath(row: lists.count - 1, section: 0)
        tableView.insertRows(at: [insertIP], with: .fade)

        // Grow table height
        tableView.constraints
            .first { $0.firstAttribute == .height }?
            .constant = CGFloat(lists.count) * ListCell.rowH

        newField.text = ""
        newField.resignFirstResponder()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onNew(name)
    }

    private func shakeField() {
        let anim = CAKeyframeAnimation(keyPath: "position.x")
        anim.values    = [0, -8, 8, -6, 6, 0]
        anim.keyTimes  = [0, 0.1, 0.3, 0.5, 0.7, 1.0]
        anim.duration  = 0.35
        anim.isAdditive = true
        newField.layer.add(anim, forKey: "shake")
        newField.layer.borderColor = CODDS.danger.cgColor
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.newField.layer.borderColor = CODDS.border.cgColor
        }
    }

    // MARK: UITableViewDataSource

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        lists.count
    }

    func tableView(_ tableView: UITableView,
                   cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(
            withIdentifier: ListCell.id, for: indexPath) as! ListCell
        let row     = lists[indexPath.row]
        let isOpen  = expandedIndex == indexPath.row

        cell.configure(name: row.name, categoryCount: row.categoryCount,
                       isActive: row.isActive, isExpanded: isOpen)

        cell.onRename = { [weak self] in self?.promptRename(at: indexPath.row) }
        cell.onDelete = { [weak self] in self?.confirmDelete(at: indexPath.row) }
        return cell
    }

    func tableView(_ tableView: UITableView,
                   heightForRowAt indexPath: IndexPath) -> CGFloat { ListCell.rowH }

    // MARK: UITableViewDelegate — tap row to select or toggle actions

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)

        if lists[indexPath.row].isActive {
            // Already active: toggle the edit-actions expansion
            let wasExpanded = expandedIndex == indexPath.row
            expandedIndex = wasExpanded ? nil : indexPath.row
            tableView.reloadRows(at: [indexPath], with: .none)
        } else {
            // Switch to this list
            let prevActive = lists.firstIndex { $0.isActive }
            for i in lists.indices { lists[i].isActive = (i == indexPath.row) }
            expandedIndex = nil

            var reload = [indexPath]
            if let prev = prevActive { reload.append(IndexPath(row: prev, section: 0)) }
            tableView.reloadRows(at: reload, with: .none)

            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            animateOut { [weak self] in self?.onSelect(indexPath.row) }
        }
    }

    // MARK: Rename / Delete

    private func promptRename(at index: Int) {
        let alert = UIAlertController(title: "Rename List", message: nil, preferredStyle: .alert)
        alert.addTextField { [weak self] tf in
            tf.text      = self?.lists[index].name
            tf.tintColor = CODDS.accent
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            guard let self,
                  let name = alert.textFields?.first?.text?
                      .trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
            self.lists[index].name = name
            self.tableView.reloadRows(at: [IndexPath(row: index, section: 0)], with: .none)
            self.onRename(index, name)
        })
        present(alert, animated: true)
    }

    private func confirmDelete(at index: Int) {
        guard lists.count > 1 else {
            let a = UIAlertController(title: "Can't Delete",
                                      message: "You need at least one list.",
                                      preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "OK", style: .default))
            present(a, animated: true)
            return
        }
        let name  = lists[index].name
        let alert = UIAlertController(title: "Delete \"\(name)\"?",
                                      message: "All categories and items inside will be removed.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.lists.remove(at: index)
            self.expandedIndex = nil
            self.tableView.deleteRows(at: [IndexPath(row: index, section: 0)], with: .fade)
            self.tableView.constraints
                .first { $0.firstAttribute == .height }?
                .constant = CGFloat(self.lists.count) * ListCell.rowH
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self.onDelete(index)
        })
        present(alert, animated: true)
    }

    // MARK: - ListCell

    class ListCell: UITableViewCell {
        static let id   = "ListCell"
        static let rowH: CGFloat = 62

        var onRename: (() -> Void)?
        var onDelete: (() -> Void)?

        // Main row
        private let activeBar   = UIView()       // left accent stripe
        private let nameLabel   = UILabel()
        private let metaLabel   = UILabel()
        private let checkmark   = UIImageView()
        private let chevron     = UIImageView()

        // Expanded action buttons
        private let actionRow   = UIStackView()
        private let renameBtn   = UIButton(type: .system)
        private let deleteBtn   = UIButton(type: .system)

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            backgroundColor = .clear
            selectionStyle  = .none
            buildLayout()
        }
        required init?(coder: NSCoder) { fatalError() }

        private func buildLayout() {
            // Active bar
            activeBar.backgroundColor   = CODDS.accent
            activeBar.layer.cornerRadius = 2

            // Name
            nameLabel.font      = .systemFont(ofSize: 15, weight: .semibold)
            nameLabel.textColor = CODDS.textPrimary

            // Meta (category count)
            metaLabel.font      = .systemFont(ofSize: 12)
            metaLabel.textColor = CODDS.textSecond

            // Checkmark (active indicator)
            let chkCfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
            checkmark.image     = UIImage(systemName: "checkmark.circle.fill", withConfiguration: chkCfg)
            checkmark.tintColor = CODDS.accent

            // Chevron (expand hint on active row)
            let chvCfg = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            chevron.image     = UIImage(systemName: "chevron.down", withConfiguration: chvCfg)
            chevron.tintColor = CODDS.textMuted

            // Action buttons
            styleActionBtn(renameBtn, title: "Rename",
                           icon: "pencil", color: CODDS.accent)
            styleActionBtn(deleteBtn, title: "Delete",
                           icon: "trash",  color: CODDS.danger)
            renameBtn.addTarget(self, action: #selector(renameTapped), for: .touchUpInside)
            deleteBtn.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)

            actionRow.axis         = .horizontal
            actionRow.distribution = .fillEqually
            actionRow.spacing      = 8
            actionRow.addArrangedSubview(renameBtn)
            actionRow.addArrangedSubview(deleteBtn)
            actionRow.isHidden = true

            [activeBar, nameLabel, metaLabel, checkmark, chevron, actionRow].forEach {
                $0.translatesAutoresizingMaskIntoConstraints = false
                contentView.addSubview($0)
            }

            NSLayoutConstraint.activate([
                // Active bar
                activeBar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
                activeBar.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                activeBar.widthAnchor.constraint(equalToConstant: 3),
                activeBar.heightAnchor.constraint(equalToConstant: 28),

                // Name
                nameLabel.leadingAnchor.constraint(equalTo: activeBar.trailingAnchor, constant: 12),
                nameLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),

                // Meta
                metaLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
                metaLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),

                // Checkmark / chevron (trailing)
                checkmark.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
                checkmark.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                checkmark.widthAnchor.constraint(equalToConstant: 20),
                checkmark.heightAnchor.constraint(equalToConstant: 20),

                chevron.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
                chevron.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                chevron.widthAnchor.constraint(equalToConstant: 14),
                chevron.heightAnchor.constraint(equalToConstant: 14),

                // Action row (sits below, revealed when expanded)
                actionRow.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
                actionRow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
                actionRow.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
                actionRow.heightAnchor.constraint(equalToConstant: 30),
            ])
        }

        private func styleActionBtn(_ btn: UIButton, title: String,
                                    icon: String, color: UIColor) {
            let img = UIImage(systemName: icon,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium))
            btn.setImage(img, for: .normal)
            btn.setTitle("  \(title)", for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
            btn.tintColor        = color
            btn.setTitleColor(color, for: .normal)
            btn.backgroundColor   = color.withAlphaComponent(0.10)
            btn.layer.cornerRadius = 7
            btn.layer.borderWidth  = 1
            btn.layer.borderColor  = color.withAlphaComponent(0.22).cgColor
        }

        func configure(name: String, categoryCount: Int,
                       isActive: Bool, isExpanded: Bool) {
            nameLabel.text = name
            metaLabel.text = "\(categoryCount) categor\(categoryCount == 1 ? "y" : "ies")"

            // Active bar & tint
            activeBar.isHidden  = !isActive
            activeBar.alpha     = isActive ? 1 : 0

            // Trailing indicator
            checkmark.isHidden = !isActive
            chevron.isHidden   = !isActive

            // Chevron rotation when expanded
            chevron.transform = isExpanded
                ? CGAffineTransform(rotationAngle: .pi)
                : .identity

            // Name style
            nameLabel.textColor = isActive ? CODDS.textPrimary : CODDS.textSecond
            nameLabel.font      = .systemFont(ofSize: 15, weight: isActive ? .semibold : .medium)

            // Action row
            actionRow.isHidden = !isExpanded

            // Background tint for active row
            contentView.backgroundColor = isActive
                ? CODDS.accent.withAlphaComponent(0.06)
                : .clear
        }

        @objc private func renameTapped() {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onRename?()
        }
        @objc private func deleteTapped() {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onDelete?()
        }
    }
}

extension SwitchListViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        createTapped(); return true
    }
}

// MARK: - AddToViewController ("Add to…" category picker)

private class AddToViewController: RSCodSheetViewController {

    private let categories: [String]
    private let completion: (Int) -> Void

    init(categories: [String], completion: @escaping (Int) -> Void) {
        self.categories = categories
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        build()
    }

    private func build() {
        contentStack.addArrangedSubview(makeHeader(title: "Add to…",
                                                   subtitle: "Choose a category"))
        contentStack.addArrangedSubview(padding(6))

        for (i, name) in categories.enumerated() {
            contentStack.addArrangedSubview(makeCategoryRow(index: i, name: name))
        }

        contentStack.addArrangedSubview(padding(12))
        contentStack.addArrangedSubview(hPadded(makeCancelButton(target: self, action: #selector(cancel))))
        contentStack.addArrangedSubview(padding(8))
    }

    private func makeCategoryRow(index: Int, name: String) -> UIView {
        let btn = UIButton(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(equalToConstant: 52).isActive = true
        btn.tag = index

        let iconView = UIImageView()
        let cfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        iconView.image       = UIImage(systemName: "folder.fill", withConfiguration: cfg)
        iconView.tintColor   = CODDS.accent
        iconView.contentMode = .scaleAspectFit

        let label = UILabel()
        label.text      = name
        label.font      = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = CODDS.textPrimary

        let chevron = UIImageView()
        let chCfg = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        chevron.image     = UIImage(systemName: "chevron.right", withConfiguration: chCfg)
        chevron.tintColor = CODDS.textMuted

        [iconView, label, chevron].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            btn.addSubview($0)
        }

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 20),
            iconView.centerYAnchor.constraint(equalTo: btn.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),

            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: btn.centerYAnchor),

            chevron.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -20),
            chevron.centerYAnchor.constraint(equalTo: btn.centerYAnchor),
        ])

        btn.addTarget(self, action: #selector(rowTapped(_:)), for: .touchUpInside)
        return btn
    }

    @objc private func rowTapped(_ sender: UIButton) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let index = sender.tag
        animateOut { [weak self] in self?.completion(index) }
    }

    @objc private func cancel() { animateOut() }
}

// MARK: - EditCategoriesViewController

private class EditCategoriesViewController: RSCodSheetViewController,
    UITableViewDelegate, UITableViewDataSource {

    private var rows: [RSCodPopupHelper.CategoryRow]
    private let onAdd:    (String) -> Void
    private let onRename: (Int, String) -> Void
    private let onDelete: (Int) -> Void

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let addField: UITextField
    private let addBtn   = UIButton(type: .system)

    init(rows: [RSCodPopupHelper.CategoryRow],
         onAdd:    @escaping (String) -> Void,
         onRename: @escaping (Int, String) -> Void,
         onDelete: @escaping (Int) -> Void) {
        self.rows     = rows
        self.onAdd    = onAdd
        self.onRename = onRename
        self.onDelete = onDelete

        addField = UITextField()
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        build()
    }

    private func build() {
        // Header
        contentStack.addArrangedSubview(makeHeader(title: "Edit Categories",
                                                   subtitle: "\(rows.count) categor\(rows.count == 1 ? "y" : "ies")"))
        contentStack.addArrangedSubview(padding(8))

        // Table
        tableView.delegate   = self
        tableView.dataSource = self
        tableView.register(CatCell.self, forCellReuseIdentifier: CatCell.id)
        tableView.backgroundColor    = .clear
        tableView.separatorStyle     = .none
        tableView.isScrollEnabled    = false
        tableView.translatesAutoresizingMaskIntoConstraints = false

        let tableHeight = CGFloat(rows.count) * 54 + 8
        tableView.heightAnchor.constraint(equalToConstant: tableHeight).isActive = true

        contentStack.addArrangedSubview(tableView)
        contentStack.addArrangedSubview(hDivider())
        contentStack.addArrangedSubview(padding(12))

        // Add row
        styleAddField()
        styleAddBtn()

        let addRow = UIStackView(arrangedSubviews: [addField, addBtn])
        addRow.axis    = .horizontal
        addRow.spacing = 8

        contentStack.addArrangedSubview(hPadded(addRow))
        contentStack.addArrangedSubview(padding(16))
    }

    private func styleAddField() {
        addField.placeholder = "New category name…"
        addField.backgroundColor   = CODDS.bgInput
        addField.textColor         = CODDS.textPrimary
        addField.tintColor         = CODDS.accent
        addField.font              = .systemFont(ofSize: 14)
        addField.layer.cornerRadius = 10
        addField.layer.borderWidth  = 1
        addField.layer.borderColor  = CODDS.border.cgColor
        addField.attributedPlaceholder = NSAttributedString(
            string: "New category name…",
            attributes: [.foregroundColor: CODDS.textMuted])
        let pad = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 40))
        addField.leftView      = pad
        addField.leftViewMode  = .always
        addField.rightView     = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 40))
        addField.rightViewMode = .always
        addField.returnKeyType = .done
        addField.delegate      = self
        addField.translatesAutoresizingMaskIntoConstraints = false
        addField.heightAnchor.constraint(equalToConstant: 42).isActive = true
    }

    private func styleAddBtn() {
        addBtn.setTitle("+ Add", for: .normal)
        addBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        addBtn.setTitleColor(.white, for: .normal)
        addBtn.backgroundColor   = CODDS.accent
        addBtn.layer.cornerRadius = 10
        addBtn.translatesAutoresizingMaskIntoConstraints = false
        addBtn.heightAnchor.constraint(equalToConstant: 42).isActive = true
        addBtn.widthAnchor.constraint(equalToConstant: 72).isActive = true
        addBtn.addTarget(self, action: #selector(addTapped), for: .touchUpInside)
    }

    @objc private func addTapped() {
        guard let name = addField.text?.trimmingCharacters(in: .whitespaces),
              !name.isEmpty else {
            shakeField(addField); return
        }
        addField.text = ""
        addField.resignFirstResponder()

        rows.append(.init(name: name, itemCount: 0))
        tableView.insertRows(at: [IndexPath(row: rows.count - 1, section: 0)], with: .fade)
        let newH = CGFloat(rows.count) * 54 + 8
        tableView.constraints.first { $0.firstAttribute == .height }?.constant = newH

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onAdd(name)
    }

    private func shakeField(_ field: UITextField) {
        let anim = CAKeyframeAnimation(keyPath: "position.x")
        anim.values   = [0, -8, 8, -6, 6, 0]
        anim.keyTimes = [0, 0.1, 0.3, 0.5, 0.7, 1.0]
        anim.duration = 0.35
        anim.isAdditive = true
        field.layer.add(anim, forKey: "shake")
        field.layer.borderColor = CODDS.danger.cgColor
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            field.layer.borderColor = CODDS.border.cgColor
        }
    }

    // MARK: TableView

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: CatCell.id, for: indexPath) as! CatCell
        let row  = rows[indexPath.row]
        cell.configure(name: row.name, count: row.itemCount)

        cell.onEdit = { [weak self] in
            self?.promptRename(at: indexPath.row)
        }
        cell.onDelete = { [weak self] in
            self?.confirmDelete(at: indexPath.row)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { 54 }

    private func promptRename(at index: Int) {
        let alert = UIAlertController(title: "Rename Category", message: nil, preferredStyle: .alert)
        alert.addTextField { [weak self] tf in
            tf.text = self?.rows[index].name
            tf.tintColor = CODDS.accent
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            guard let self,
                  let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespaces),
                  !name.isEmpty else { return }
            self.rows[index].name = name
            self.tableView.reloadRows(at: [IndexPath(row: index, section: 0)], with: .none)
            self.onRename(index, name)
        })
        present(alert, animated: true)
    }

    private func confirmDelete(at index: Int) {
        let name  = rows[index].name
        let count = rows[index].itemCount
        let msg   = count > 0
            ? "Also deletes \(count) item\(count == 1 ? "" : "s") inside."
            : nil
        let alert = UIAlertController(title: "Delete \"\(name)\"?",
                                      message: msg, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.rows.remove(at: index)
            self.tableView.deleteRows(at: [IndexPath(row: index, section: 0)], with: .fade)
            let newH = CGFloat(self.rows.count) * 54 + 8
            self.tableView.constraints.first { $0.firstAttribute == .height }?.constant = newH
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self.onDelete(index)
        })
        present(alert, animated: true)
    }

    // MARK: - CatCell

    class CatCell: UITableViewCell {
        static let id = "CatCell"
        var onEdit:   (() -> Void)?
        var onDelete: (() -> Void)?

        private let nameLabel  = UILabel()
        private let countPill  = UIView()
        private let countLabel = UILabel()
        private let editBtn    = UIButton(type: .system)
        private let deleteBtn  = UIButton(type: .system)

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            backgroundColor = .clear
            selectionStyle  = .none

            nameLabel.font      = .systemFont(ofSize: 14, weight: .medium)
            nameLabel.textColor = CODDS.textPrimary

            countPill.backgroundColor   = CODDS.accent.withAlphaComponent(0.12)
            countPill.layer.cornerRadius = 8
            countPill.layer.borderWidth  = 1
            countPill.layer.borderColor  = CODDS.accent.withAlphaComponent(0.25).cgColor

            countLabel.font      = .monospacedSystemFont(ofSize: 11, weight: .bold)
            countLabel.textColor = CODDS.accent

            let editCfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            editBtn.setImage(UIImage(systemName: "pencil", withConfiguration: editCfg), for: .normal)
            editBtn.tintColor = CODDS.accent.withAlphaComponent(0.75)
            editBtn.backgroundColor   = CODDS.accent.withAlphaComponent(0.12)
            editBtn.layer.cornerRadius = 8
            editBtn.layer.borderWidth  = 1
            editBtn.layer.borderColor  = CODDS.accent.withAlphaComponent(0.25).cgColor
            editBtn.addTarget(self, action: #selector(editTapped), for: .touchUpInside)

            let delCfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            deleteBtn.setImage(UIImage(systemName: "trash", withConfiguration: delCfg), for: .normal)
            deleteBtn.tintColor = CODDS.danger.withAlphaComponent(0.7)
            deleteBtn.backgroundColor   = CODDS.danger.withAlphaComponent(0.10)
            deleteBtn.layer.cornerRadius = 8
            deleteBtn.layer.borderWidth  = 1
            deleteBtn.layer.borderColor  = CODDS.danger.withAlphaComponent(0.18).cgColor
            deleteBtn.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)

            countPill.addSubview(countLabel)
            [nameLabel, countPill, editBtn, deleteBtn].forEach {
                $0.translatesAutoresizingMaskIntoConstraints = false
                contentView.addSubview($0)
            }
            countLabel.translatesAutoresizingMaskIntoConstraints = false

            NSLayoutConstraint.activate([
                nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
                nameLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

                countPill.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 8),
                countPill.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                countLabel.topAnchor.constraint(equalTo: countPill.topAnchor, constant: 3),
                countLabel.bottomAnchor.constraint(equalTo: countPill.bottomAnchor, constant: -3),
                countLabel.leadingAnchor.constraint(equalTo: countPill.leadingAnchor, constant: 7),
                countLabel.trailingAnchor.constraint(equalTo: countPill.trailingAnchor, constant: -7),

                deleteBtn.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
                deleteBtn.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                deleteBtn.widthAnchor.constraint(equalToConstant: 30),
                deleteBtn.heightAnchor.constraint(equalToConstant: 30),

                editBtn.trailingAnchor.constraint(equalTo: deleteBtn.leadingAnchor, constant: -6),
                editBtn.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                editBtn.widthAnchor.constraint(equalToConstant: 30),
                editBtn.heightAnchor.constraint(equalToConstant: 30),
            ])
        }

        required init?(coder: NSCoder) { fatalError() }

        func configure(name: String, count: Int) {
            nameLabel.text  = name
            countLabel.text = "\(count)"
        }

        @objc private func editTapped()   { UIImpactFeedbackGenerator(style: .light).impactOccurred(); onEdit?() }
        @objc private func deleteTapped() { UIImpactFeedbackGenerator(style: .medium).impactOccurred(); onDelete?() }
    }
}

extension EditCategoriesViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        addTapped(); return true
    }
}

// MARK: - AddItemViewController

private class AddItemViewController: RSCodSheetViewController {

    private let categories: [String]
    private var selectedCategory: Int
    private let completion: (Int, String, String) -> Void

    private var nameField:  UITextField!
    private var valueField: UITextField!
    private var previewPill: UIView!
    private var previewLabel: UILabel!
    private var categoryPicker: UISegmentedControl!
    private var catScrollContainer: UIScrollView!

    // Value / Note toggle
    private var valueModeControl: UISegmentedControl!
    private var valueContainer: UIView!
    private var noteContainer: UIView!
    private var noteTextView: UITextView!
    private var notePlaceholderLabel: UILabel!
    private let noteplaceholderText = "Type a longer note here… (tips, reminders, full setup details, anything that needs more room)"

    init(categories: [String],
         preselected: Int,
         completion: @escaping (Int, String, String) -> Void) {
        self.categories       = categories
        self.selectedCategory = preselected
        self.completion       = completion
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        build()
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillShow(_:)),
            name: UIResponder.keyboardWillShowNotification, object: nil)
    }

    private func build() {
        contentStack.addArrangedSubview(makeHeader(title: "Add Item",
                                                   subtitle: categories.isEmpty ? nil : categories[selectedCategory]))
        contentStack.addArrangedSubview(padding(12))

        // Category chips (horizontal scroll if many)
        if categories.count > 1 {
            buildCategoryChips()
            contentStack.addArrangedSubview(padding(12))
        }

        // Name
        let nameBlock = UIStackView()
        nameBlock.axis    = .vertical
        nameBlock.spacing = 6
        nameField = makeInput(placeholder: "e.g. Sensitivity, ADS Sens, Target Assist…")
        nameField.autocapitalizationType = .words
        nameField.returnKeyType = .next
        nameField.delegate = self
        nameBlock.addArrangedSubview(makeFieldLabel("Setting Name"))
        nameBlock.addArrangedSubview(nameField)
        contentStack.addArrangedSubview(hPadded(nameBlock))
        contentStack.addArrangedSubview(padding(12))

        // Value + preview
        buildValueRow()
        contentStack.addArrangedSubview(padding(20))

        // Buttons
        let btnRow = UIStackView(arrangedSubviews: [
            makeCancelButton(target: self, action: #selector(cancel)),
            makePrimaryButton(title: "Add Item", target: self, action: #selector(confirmAdd)),
        ])
        btnRow.axis    = .horizontal
        btnRow.spacing = 10
        contentStack.addArrangedSubview(hPadded(btnRow))
        contentStack.addArrangedSubview(padding(8))
    }

    private func buildCategoryChips() {
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let stack = UIStackView()
        stack.axis    = .horizontal
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -20),
            stack.heightAnchor.constraint(equalTo: scroll.heightAnchor),
        ])

        for (i, name) in categories.enumerated() {
            let chip = makeChip(title: name, index: i, selected: i == selectedCategory)
            stack.addArrangedSubview(chip)
        }

        contentStack.addArrangedSubview(scroll)
        catScrollContainer = scroll
    }

    private func makeChip(title: String, index: Int, selected: Bool) -> UIButton {
        var cfg = UIButton.Configuration.plain()
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
        cfg.title = title
        cfg.baseForegroundColor = selected ? CODDS.accent : CODDS.textSecond
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs; a.font = .systemFont(ofSize: 13, weight: .medium); return a
        }
        let b = UIButton(configuration: cfg)
        b.tag = index
        b.layer.cornerRadius = 10
        b.translatesAutoresizingMaskIntoConstraints = false

        if selected {
            b.backgroundColor = CODDS.accent.withAlphaComponent(0.18)
            b.layer.borderWidth = 1
            b.layer.borderColor = CODDS.accent.withAlphaComponent(0.4).cgColor
        } else {
            b.backgroundColor = CODDS.bgInput
            b.layer.borderWidth = 1
            b.layer.borderColor = CODDS.border.cgColor
        }

        b.addTarget(self, action: #selector(chipTapped(_:)), for: .touchUpInside)
        return b
    }

    @objc private func chipTapped(_ sender: UIButton) {
        selectedCategory = sender.tag
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard let scroll = catScrollContainer,
              let stack = scroll.subviews.first as? UIStackView else { return }
        for view in stack.arrangedSubviews {
            guard let chip = view as? UIButton else { continue }
            let sel = chip.tag == selectedCategory
            UIView.animate(withDuration: 0.15) {
                chip.backgroundColor = sel
                    ? CODDS.accent.withAlphaComponent(0.18)
                    : CODDS.bgInput
                chip.layer.borderColor = sel
                    ? CODDS.accent.withAlphaComponent(0.4).cgColor
                    : CODDS.border.cgColor
                chip.configuration?.baseForegroundColor = sel
                    ? CODDS.accent
                    : CODDS.textSecond
            }
        }
    }

    private func buildValueRow() {
        let container = UIStackView()
        container.axis    = .vertical
        container.spacing = 8

        // ── Value / Note mode toggle ────────────────────────────────────
        container.addArrangedSubview(makeFieldLabel("Value or Note"))

        let modeControl = UISegmentedControl(items: ["Value", "Note"])
        modeControl.selectedSegmentIndex = 0
        modeControl.backgroundColor = CODDS.bgInput
        modeControl.selectedSegmentTintColor = CODDS.accent
        modeControl.setTitleTextAttributes([
            .foregroundColor: CODDS.textSecond,
            .font: UIFont.systemFont(ofSize: 13, weight: .medium),
        ], for: .normal)
        modeControl.setTitleTextAttributes([
            .foregroundColor: UIColor.white,
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
        ], for: .selected)
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.heightAnchor.constraint(equalToConstant: 32).isActive = true
        modeControl.addTarget(self, action: #selector(valueModeChanged), for: .valueChanged)
        valueModeControl = modeControl
        container.addArrangedSubview(modeControl)
        container.setCustomSpacing(10, after: modeControl)

        // ── Value mode: short field + live preview pill ────────────────
        valueContainer = buildShortValueRow()
        container.addArrangedSubview(valueContainer)

        // ── Note mode: full-length multi-line text view ─────────────────
        noteContainer = buildNoteRow()
        noteContainer.isHidden = true
        container.addArrangedSubview(noteContainer)

        contentStack.addArrangedSubview(hPadded(container))
    }

    private func buildShortValueRow() -> UIView {
        let row = UIStackView()
        row.axis    = .horizontal
        row.spacing = 10
        row.alignment = .center

        valueField = makeInput(placeholder: "e.g. 7", keyboard: .default)
        valueField.font         = .monospacedSystemFont(ofSize: 15, weight: .regular)
        valueField.returnKeyType = .done
        valueField.delegate     = self
        valueField.addTarget(self, action: #selector(valueChanged), for: .editingChanged)
        valueField.translatesAutoresizingMaskIntoConstraints = false
        valueField.widthAnchor.constraint(equalToConstant: 100).isActive = true

        // Preview pill
        previewPill = UIView()
        previewPill.backgroundColor   = CODDS.accent.withAlphaComponent(0.12)
        previewPill.layer.cornerRadius = 8
        previewPill.layer.borderWidth  = 1
        previewPill.layer.borderColor  = CODDS.accent.withAlphaComponent(0.25).cgColor

        previewLabel = UILabel()
        previewLabel.text      = "—"
        previewLabel.font      = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        previewLabel.textColor = CODDS.accent
        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        previewPill.addSubview(previewLabel)

        NSLayoutConstraint.activate([
            previewLabel.topAnchor.constraint(equalTo: previewPill.topAnchor, constant: 6),
            previewLabel.bottomAnchor.constraint(equalTo: previewPill.bottomAnchor, constant: -6),
            previewLabel.leadingAnchor.constraint(equalTo: previewPill.leadingAnchor, constant: 10),
            previewLabel.trailingAnchor.constraint(equalTo: previewPill.trailingAnchor, constant: -10),
        ])

        let hintLabel = UILabel()
        hintLabel.text      = "Preview"
        hintLabel.font      = .systemFont(ofSize: 11)
        hintLabel.textColor = CODDS.textMuted

        let previewStack = UIStackView(arrangedSubviews: [hintLabel, previewPill])
        previewStack.axis    = .vertical
        previewStack.spacing = 4

        row.addArrangedSubview(valueField)
        row.addArrangedSubview(previewStack)
        row.addArrangedSubview(UIView()) // spacer

        return row
    }

    private func buildNoteRow() -> UIView {
        let tv = UITextView()
        tv.backgroundColor    = CODDS.bgInput
        tv.textColor          = CODDS.textPrimary
        tv.font               = .systemFont(ofSize: 15)
        tv.tintColor          = CODDS.accent
        tv.layer.cornerRadius = 10
        tv.layer.borderWidth  = 1
        tv.layer.borderColor  = CODDS.border.cgColor
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        tv.isScrollEnabled    = true
        tv.returnKeyType      = .default
        tv.delegate           = self
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.heightAnchor.constraint(equalToConstant: 130).isActive = true
        noteTextView = tv

        let placeholder = UILabel()
        placeholder.text          = noteplaceholderText
        placeholder.font          = .systemFont(ofSize: 15)
        placeholder.textColor     = CODDS.textMuted
        placeholder.numberOfLines = 0
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        notePlaceholderLabel = placeholder

        tv.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.topAnchor.constraint(equalTo: tv.topAnchor, constant: 12),
            placeholder.leadingAnchor.constraint(equalTo: tv.leadingAnchor, constant: 14),
            placeholder.trailingAnchor.constraint(equalTo: tv.trailingAnchor, constant: -14),
        ])

        return tv
    }

    @objc private func valueModeChanged() {
        let isNote = valueModeControl.selectedSegmentIndex == 1
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        valueContainer.isHidden = isNote
        noteContainer.isHidden  = !isNote
        if isNote {
            noteTextView.becomeFirstResponder()
        } else {
            valueField.becomeFirstResponder()
        }
    }

    @objc private func valueChanged() {
        let v = valueField.text?.trimmingCharacters(in: .whitespaces) ?? ""
        previewLabel.text = v.isEmpty ? "—" : v
    }

    @objc private func confirmAdd() {
        guard let name = nameField.text?.trimmingCharacters(in: .whitespaces),
              !name.isEmpty else {
            nameField.layer.borderColor = CODDS.danger.cgColor
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.nameField.layer.borderColor = CODDS.border.cgColor
            }
            return
        }

        let value: String
        if valueModeControl.selectedSegmentIndex == 1 {
            value = noteTextView.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } else {
            value = valueField.text?.trimmingCharacters(in: .whitespaces) ?? ""
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        animateOut { [weak self] in
            guard let self else { return }
            self.completion(self.selectedCategory, name, value)
        }
    }

    @objc private func cancel() { animateOut() }

    @objc override func keyboardWillShow(_ notification: Notification) {
            guard let info = notification.userInfo,
                  let frame = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
            
            let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
            
            UIView.animate(withDuration: duration, delay: 0, options: .curveEaseOut) {
                // Push the card up by exactly the keyboard's height
                self.cardBottomConstraint.constant = -frame.height
                self.view.layoutIfNeeded()
            }
        }

    @objc override func keyboardWillHide(_ notification: Notification) {
            let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
            
            UIView.animate(withDuration: duration, delay: 0, options: .curveEaseIn) {
                // Drop it back down to the bottom
                self.cardBottomConstraint.constant = 0
                self.view.layoutIfNeeded()
            }
        }
}

extension AddItemViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField == nameField { valueField.becomeFirstResponder() }
        else { textField.resignFirstResponder() }
        return true
    }
}

extension AddItemViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        notePlaceholderLabel.isHidden = !textView.text.isEmpty
    }
}

// MARK: - EditItemViewController

private class EditItemViewController: RSCodSheetViewController {

    private let initialName:  String
    private let initialValue: String
    private let completion:   (String, String) -> Void

    private var nameField:  UITextField!
    private var valueField: UITextField!

    // Value / Note toggle
    private var valueModeControl: UISegmentedControl!
    private var valueContainer: UIView!
    private var noteContainer: UIView!
    private var noteTextView: UITextView!
    private var notePlaceholderLabel: UILabel!
    private let noteplaceholderText = "Type a longer note here… (tips, reminders, full setup details, anything that needs more room)"

    /// A stored value reads as a "note" if it's long or spans multiple lines.
    private var looksLikeNote: Bool {
        initialValue.contains("\n") || initialValue.count > 40
    }

    init(itemName: String, itemValue: String, completion: @escaping (String, String) -> Void) {
        self.initialName  = itemName
        self.initialValue = itemValue
        self.completion   = completion
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        build()
       
    }

    private func build() {
        contentStack.addArrangedSubview(makeHeader(title: "Edit Item"))
        contentStack.addArrangedSubview(padding(12))

        let nameBlock = UIStackView()
        nameBlock.axis    = .vertical
        nameBlock.spacing = 6
        nameField = makeInput(placeholder: "Name", text: initialName)
        nameField.autocapitalizationType = .words
        nameField.returnKeyType = .next
        nameField.delegate = self
        nameBlock.addArrangedSubview(makeFieldLabel("Name"))
        nameBlock.addArrangedSubview(nameField)
        contentStack.addArrangedSubview(hPadded(nameBlock))
        contentStack.addArrangedSubview(padding(12))

        let valueBlock = UIStackView()
        valueBlock.axis    = .vertical
        valueBlock.spacing = 8
        valueBlock.addArrangedSubview(makeFieldLabel("Value or Note"))

        let modeControl = UISegmentedControl(items: ["Value", "Note"])
        modeControl.selectedSegmentIndex = looksLikeNote ? 1 : 0
        modeControl.backgroundColor = CODDS.bgInput
        modeControl.selectedSegmentTintColor = CODDS.accent
        modeControl.setTitleTextAttributes([
            .foregroundColor: CODDS.textSecond,
            .font: UIFont.systemFont(ofSize: 13, weight: .medium),
        ], for: .normal)
        modeControl.setTitleTextAttributes([
            .foregroundColor: UIColor.white,
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
        ], for: .selected)
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.heightAnchor.constraint(equalToConstant: 32).isActive = true
        modeControl.addTarget(self, action: #selector(valueModeChanged), for: .valueChanged)
        valueModeControl = modeControl
        valueBlock.addArrangedSubview(modeControl)
        valueBlock.setCustomSpacing(10, after: modeControl)

        // Value mode
        valueField = makeInput(placeholder: "e.g. 7", text: looksLikeNote ? "" : initialValue)
        valueField.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        valueField.returnKeyType = .done
        valueField.delegate = self
        valueContainer = valueField
        valueContainer.isHidden = looksLikeNote
        valueBlock.addArrangedSubview(valueContainer)

        // Note mode
        noteContainer = buildNoteRow(initialText: looksLikeNote ? initialValue : "")
        noteContainer.isHidden = !looksLikeNote
        valueBlock.addArrangedSubview(noteContainer)

        contentStack.addArrangedSubview(hPadded(valueBlock))
        contentStack.addArrangedSubview(padding(20))

        let btnRow = UIStackView(arrangedSubviews: [
            makeCancelButton(target: self, action: #selector(cancel)),
            makePrimaryButton(title: "Save", target: self, action: #selector(confirmSave)),
        ])
        btnRow.axis    = .horizontal
        btnRow.spacing = 10
        contentStack.addArrangedSubview(hPadded(btnRow))
        contentStack.addArrangedSubview(padding(8))
    }

    private func buildNoteRow(initialText: String) -> UIView {
        let tv = UITextView()
        tv.backgroundColor    = CODDS.bgInput
        tv.textColor          = CODDS.textPrimary
        tv.font               = .systemFont(ofSize: 15)
        tv.tintColor          = CODDS.accent
        tv.layer.cornerRadius = 10
        tv.layer.borderWidth  = 1
        tv.layer.borderColor  = CODDS.border.cgColor
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        tv.isScrollEnabled    = true
        tv.returnKeyType      = .default
        tv.text               = initialText
        tv.delegate           = self
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.heightAnchor.constraint(equalToConstant: 130).isActive = true
        noteTextView = tv

        let placeholder = UILabel()
        placeholder.text          = noteplaceholderText
        placeholder.font          = .systemFont(ofSize: 15)
        placeholder.textColor     = CODDS.textMuted
        placeholder.numberOfLines = 0
        placeholder.isHidden      = !initialText.isEmpty
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        notePlaceholderLabel = placeholder

        tv.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.topAnchor.constraint(equalTo: tv.topAnchor, constant: 12),
            placeholder.leadingAnchor.constraint(equalTo: tv.leadingAnchor, constant: 14),
            placeholder.trailingAnchor.constraint(equalTo: tv.trailingAnchor, constant: -14),
        ])

        return tv
    }

    @objc private func valueModeChanged() {
        let isNote = valueModeControl.selectedSegmentIndex == 1
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        valueContainer.isHidden = isNote
        noteContainer.isHidden  = !isNote
        if isNote {
            noteTextView.becomeFirstResponder()
        } else {
            valueField.becomeFirstResponder()
        }
    }

    @objc private func confirmSave() {
        guard let name = nameField.text?.trimmingCharacters(in: .whitespaces),
              !name.isEmpty else {
            nameField.layer.borderColor = CODDS.danger.cgColor
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.nameField.layer.borderColor = CODDS.border.cgColor
            }
            return
        }

        let value: String
        if valueModeControl.selectedSegmentIndex == 1 {
            value = noteTextView.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } else {
            value = valueField.text?.trimmingCharacters(in: .whitespaces) ?? ""
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        animateOut { [weak self] in self?.completion(name, value) }
    }

    @objc private func cancel() { animateOut() }
}

extension EditItemViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField == nameField { valueField.becomeFirstResponder() }
        else { confirmSave() }
        return true
    }
}

extension EditItemViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        notePlaceholderLabel.isHidden = !textView.text.isEmpty
    }
}

// MARK: - Utilities

private struct AssociatedKeys {
    static var action = "RSCodAction"
}

private class ClosureWrapper {
    let closure: () -> Void
    init(_ closure: @escaping () -> Void) { self.closure = closure }
}
