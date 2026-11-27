//
//  RSCodCategoryColor.swift
//  Grim
//
//  Created by rs on 27/11/2026.
//


//
//  RSCodCategoryHeader.swift
//  Grim
//
//  Collapsible category support for the RS COD screen:
//  - RSCodCategoryColor  : colour choices for a category's dot
//  - RSCodCategoryPrefs  : per list + category saved state (expanded / colour) in UserDefaults
//  - RSCodDragPayload    : what is being dragged (a task or a whole category)
//  - CODCategoryHeaderView : header with drag handle, colour dot, title, x/y pill,
//                            rotating chevron, + button, long-press menu
//

import UIKit

// MARK: - Category colour

enum RSCodCategoryColor: String, CaseIterable {
    case accent, red, orange, yellow, green, teal, blue, purple, pink, gray

    var title: String {
        switch self {
        case .accent: return "Theme"
        case .red:    return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green:  return "Green"
        case .teal:   return "Teal"
        case .blue:   return "Blue"
        case .purple: return "Purple"
        case .pink:   return "Pink"
        case .gray:   return "Gray"
        }
    }

    var color: UIColor {
        switch self {
        case .accent: return CODDS.accent
        case .red:    return CODDS.danger
        case .orange: return CODDS.cod
        case .yellow: return UIColor(red: 0.961, green: 0.784, blue: 0.341, alpha: 1)
        case .green:  return UIColor(red: 0.420, green: 0.820, blue: 0.420, alpha: 1)
        case .teal:   return CODDS.success
        case .blue:   return CODDS.blue
        case .purple: return UIColor(red: 0.690, green: 0.553, blue: 0.957, alpha: 1)
        case .pink:   return UIColor(red: 0.957, green: 0.553, blue: 0.761, alpha: 1)
        case .gray:   return CODDS.textSecond
        }
    }

    /// Small filled dot for menus.
    var menuImage: UIImage? {
        UIImage(systemName: "circle.fill")?.withTintColor(color, renderingMode: .alwaysOriginal)
    }
}

// MARK: - Saved per-category state (UserDefaults, keyed by list + category)

enum RSCodCategoryPrefs {
    private static let collapsedKey = "RSCodCollapsedCategories"   // [String]  (keys of collapsed categories)
    private static let colorsKey    = "RSCodCategoryColors"        // [String: String]

    /// The Mac TASK Sync list rebuilds its categories (new UUIDs) on every sync,
    /// so for that list the category NAME is used instead of its id.
    private static let syncListName = "📋 TASK Sync"

    static func key(list: CODList, category: CODCategory) -> String {
        if list.name == syncListName {
            return "\(list.id.uuidString)|name:\(category.name)"
        }
        return "\(list.id.uuidString)|\(category.id.uuidString)"
    }

    // In-memory caches (UserDefaults is the source of truth across launches).
    private static var collapsedCache: Set<String>?
    private static var colorCache: [String: String]?

    private static var collapsed: Set<String> {
        get {
            if let c = collapsedCache { return c }
            let c = Set(UserDefaults.standard.stringArray(forKey: collapsedKey) ?? [])
            collapsedCache = c
            return c
        }
        set {
            collapsedCache = newValue
            UserDefaults.standard.set(Array(newValue), forKey: collapsedKey)
        }
    }

    private static var colors: [String: String] {
        get {
            if let c = colorCache { return c }
            let c = (UserDefaults.standard.dictionary(forKey: colorsKey) as? [String: String]) ?? [:]
            colorCache = c
            return c
        }
        set {
            colorCache = newValue
            UserDefaults.standard.set(newValue, forKey: colorsKey)
        }
    }

    /// Categories are expanded unless the user collapsed them.
    static func isExpanded(_ key: String) -> Bool { !collapsed.contains(key) }

    static func setExpanded(_ expanded: Bool, key: String) {
        var s = collapsed
        if expanded { s.remove(key) } else { s.insert(key) }
        collapsed = s
    }

    static func color(_ key: String) -> RSCodCategoryColor {
        guard let raw = colors[key], let c = RSCodCategoryColor(rawValue: raw) else { return .accent }
        return c
    }

    static func setColor(_ color: RSCodCategoryColor, key: String) {
        var d = colors
        d[key] = color == .accent ? nil : color.rawValue
        colors = d
    }

    /// Carry saved state over to a new key (used when a TASK Sync category is renamed).
    static func move(from old: String, to new: String) {
        guard old != new else { return }
        if !isExpanded(old) { setExpanded(false, key: new) }
        setExpanded(true, key: old)
        let c = color(old)
        if c != .accent { setColor(c, key: new) }
        setColor(.accent, key: old)
    }

    /// Drop saved state for a deleted category.
    static func forget(_ key: String) {
        setExpanded(true, key: key)
        setColor(.accent, key: key)
    }
}

// MARK: - Drag payload

enum RSCodDragPayload {
    case task(itemID: UUID, categoryID: UUID)
    case category(UUID)
}

// MARK: - Category header

final class CODCategoryHeaderView: UITableViewHeaderFooterView,
                                   UIContextMenuInteractionDelegate, UIDragInteractionDelegate {

    static let reuseID = "CODCategoryHeaderView"

    // Callbacks (set by the view controller in viewForHeaderInSection)
    var onToggle: (() -> Void)?
    var onAdd: (() -> Void)?
    var menuProvider: (() -> UIMenu?)?
    var dragItemsProvider: (() -> [UIDragItem])?

    private(set) var isExpanded = true

    private let card: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.layer.cornerRadius = 12
        v.layer.cornerCurve  = .continuous
        v.backgroundColor = .clear
        return v
    }()

    private let handleView: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "line.3.horizontal",
                                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.tintColor = CODDS.textMuted
        iv.contentMode = .center
        iv.isUserInteractionEnabled = true
        iv.accessibilityLabel = "Reorder category"
        return iv
    }()

    private let dotView: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.layer.cornerRadius = 4.5
        v.isUserInteractionEnabled = false
        return v
    }()

    private let titleLabel: UILabel = {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.font = .systemFont(ofSize: 12, weight: .bold)
        l.textColor = CODDS.textSecond
        l.lineBreakMode = .byTruncatingTail
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }()

    private let pill: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.layer.cornerRadius = 8
        v.layer.borderWidth  = 1
        v.isUserInteractionEnabled = false
        return v
    }()

    private let pillLabel: UILabel = {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.font = .monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        l.setContentCompressionResistancePriority(.required, for: .horizontal)
        return l
    }()

    private let chevron: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "chevron.right",
                                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)))
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.tintColor = CODDS.textMuted
        iv.contentMode = .center
        iv.isUserInteractionEnabled = false
        return iv
    }()

    private let addButton: RSCodPressButton = {
        let b = RSCodPressButton(type: .system)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.setImage(UIImage(systemName: "plus",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)), for: .normal)
        b.tintColor = CODDS.accent.withAlphaComponent(0.8)
        b.backgroundColor = CODDS.accentDim
        b.layer.cornerRadius = 8
        b.layer.borderWidth  = 1
        b.layer.borderColor  = CODDS.accentBorder.cgColor
        b.accessibilityLabel = "Add task"
        return b
    }()

    // MARK: Init

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        backgroundConfiguration = .clear()

        contentView.addSubview(card)
        [handleView, dotView, titleLabel, pill, chevron, addButton].forEach { card.addSubview($0) }
        pill.addSubview(pillLabel)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),

            handleView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 2),
            handleView.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            handleView.widthAnchor.constraint(equalToConstant: 30),
            handleView.heightAnchor.constraint(equalToConstant: 36),

            dotView.leadingAnchor.constraint(equalTo: handleView.trailingAnchor, constant: 2),
            dotView.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            dotView.widthAnchor.constraint(equalToConstant: 9),
            dotView.heightAnchor.constraint(equalToConstant: 9),

            titleLabel.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: card.centerYAnchor),

            pill.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            pill.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            pill.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -8),

            pillLabel.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2),
            pillLabel.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2),
            pillLabel.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 6),
            pillLabel.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -6),

            addButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            addButton.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 28),
            addButton.heightAnchor.constraint(equalToConstant: 28),

            chevron.trailingAnchor.constraint(equalTo: addButton.leadingAnchor, constant: -8),
            chevron.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 20),
            chevron.heightAnchor.constraint(equalToConstant: 20),
        ])

        // Tap anywhere (except + and the handle) → expand / collapse
        let tap = UITapGestureRecognizer(target: self, action: #selector(headerTapped))
        card.addGestureRecognizer(tap)

        addButton.addTarget(self, action: #selector(addTapped), for: .touchUpInside)

        // Long-press → rename / colour / add / delete
        card.addInteraction(UIContextMenuInteraction(delegate: self))

        // Drag handle → reorder categories (drag interactions are off by default on iPhone)
        let drag = UIDragInteraction(delegate: self)
        drag.isEnabled = true
        handleView.addInteraction(drag)

        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        onToggle = nil
        onAdd = nil
        menuProvider = nil
        dragItemsProvider = nil
        chevron.layer.removeAllAnimations()
        setDropHighlighted(false)
    }

    // MARK: Configure

    func configure(title: String, color: UIColor, remaining: Int, total: Int, expanded: Bool) {
        titleLabel.text = title.uppercased()
        dotView.backgroundColor = color
        updateCounts(remaining: remaining, total: total, animated: false)
        setExpanded(expanded, animated: false)
    }

    /// Pill shows open tasks / total (e.g. 2/5). Turns green when everything is checked.
    func updateCounts(remaining: Int, total: Int, animated: Bool) {
        let text = "\(remaining)/\(total)"
        let done = total > 0 && remaining == 0
        let tint = done ? CODDS.success : CODDS.accent

        if animated && pillLabel.text != text {
            let t = CATransition()
            t.type = .push
            t.subtype = .fromTop
            t.duration = 0.2
            pillLabel.layer.add(t, forKey: "rs.count")
            pill.rsPressAnimate(true, scale: 1.12)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.pill.rsPressAnimate(false)
            }
        }
        pillLabel.text = text
        pillLabel.textColor     = tint
        pill.backgroundColor    = tint.withAlphaComponent(0.12)
        pill.layer.borderColor  = tint.withAlphaComponent(0.25).cgColor
        accessibilityLabel = "\(titleLabel.text ?? ""), \(remaining) of \(total) open"
    }

    func setColor(_ color: UIColor, animated: Bool) {
        UIView.animate(withDuration: animated ? 0.25 : 0) { self.dotView.backgroundColor = color }
    }

    /// Chevron rotates 90° (spring) between collapsed (→) and expanded (↓).
    func setExpanded(_ expanded: Bool, animated: Bool) {
        isExpanded = expanded
        let transform: CGAffineTransform = expanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
        let changes = {
            self.chevron.transform = transform
            self.chevron.tintColor = expanded ? CODDS.textSecond : CODDS.textMuted
            self.titleLabel.textColor = expanded ? CODDS.textSecond : CODDS.textMuted
        }
        if animated {
            UIView.animate(withDuration: 0.45, delay: 0,
                           usingSpringWithDamping: 0.62, initialSpringVelocity: 0.6,
                           options: [.allowUserInteraction, .beginFromCurrentState],
                           animations: changes)
        } else {
            changes()
        }
        card.accessibilityHint = expanded ? "Double-tap to collapse" : "Double-tap to expand"
    }

    /// Highlight while a dragged task hovers the header (before it auto-expands).
    func setDropHighlighted(_ on: Bool) {
        UIView.animate(withDuration: 0.2) {
            self.card.backgroundColor = on ? CODDS.accent.withAlphaComponent(0.14) : .clear
            self.card.layer.borderWidth = on ? 1 : 0
        }
        card.layer.borderColor = CODDS.accent.withAlphaComponent(0.4).cgColor
    }

    // MARK: Actions

    @objc private func headerTapped() {
        UISelectionFeedbackGenerator().selectionChanged()
        onToggle?()
    }

    @objc private func addTapped() {
        onAdd?()
    }

    // MARK: UIContextMenuInteractionDelegate

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let provider = menuProvider else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in provider() }
    }

    // MARK: UIDragInteractionDelegate (category reorder)

    func dragInteraction(_ interaction: UIDragInteraction,
                         itemsForBeginning session: UIDragSession) -> [UIDragItem] {
        let items = dragItemsProvider?() ?? []
        if !items.isEmpty { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        return items
    }

    func dragInteraction(_ interaction: UIDragInteraction,
                         previewForLifting item: UIDragItem,
                         session: UIDragSession) -> UITargetedDragPreview? {
        guard card.window != nil else { return nil }
        let params = UIDragPreviewParameters()
        params.visiblePath = UIBezierPath(roundedRect: card.bounds, cornerRadius: 12)
        params.backgroundColor = CODDS.bgElevated
        return UITargetedDragPreview(view: card, parameters: params)
    }
}
