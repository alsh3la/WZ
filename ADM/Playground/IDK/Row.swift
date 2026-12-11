//
//  Row.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  RowListViewController.swift
//  Addon Playground — Stage 3 (reconstructed UI base)
//
//  Settings-style list used by the step editor: `Row`, `RowSection` and a base
//  controller with the small helpers the editor calls (prompt / choose / toast / show).
//  Rebuilt from call sites; assumes InspectorTheme exposes
//  background, raised, text, secondaryText, accent, error, separator.
//

import UIKit

// MARK: - Model

struct Row {
    var title: String
    var subtitle: String?
    var symbol: String?
    /// Colours the icon and title (nil = default).
    var tint: UIColor?
    var mono: Bool
    var disclosure: Bool
    /// (current state, handler) — shows a switch.
    var toggle: (Bool, (Bool) -> Void)?
    var onTap: (() -> Void)?
    var onDelete: (() -> Void)?
    var menu: UIMenu?

    init(title: String, subtitle: String? = nil, symbol: String? = nil, tint: UIColor? = nil,
         mono: Bool = false, disclosure: Bool = false, toggle: (Bool, (Bool) -> Void)? = nil,
         onTap: (() -> Void)? = nil, onDelete: (() -> Void)? = nil, menu: UIMenu? = nil) {
        self.title = title; self.subtitle = subtitle; self.symbol = symbol; self.tint = tint
        self.mono = mono; self.disclosure = disclosure; self.toggle = toggle
        self.onTap = onTap; self.onDelete = onDelete; self.menu = menu
    }
}

struct RowSection {
    var header: String?
    var footer: String?
    var rows: [Row]

    init(header: String? = nil, footer: String? = nil, rows: [Row]) {
        self.header = header; self.footer = footer; self.rows = rows
    }
}

// MARK: - Base controller

@MainActor
class RowListViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    let theme = InspectorTheme.current
    private(set) var sections: [RowSection] = []
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private var toastView: UIView?

    /// Subclasses return the current content; called on every `reload()`.
    func buildSections() -> [RowSection] { [] }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background
        table.backgroundColor = theme.background
        table.separatorColor = theme.separator.withAlphaComponent(0.5)
        table.dataSource = self
        table.delegate = self
        table.cellLayoutMarginsFollowReadableWidth = true
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        reload()
    }

    func reload() {
        sections = buildSections()
        guard isViewLoaded else { return }
        table.reloadData()
    }

    // MARK: Table

    func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].header }
    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { sections[section].footer }

    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        (view as? UITableViewHeaderFooterView)?.textLabel?.textColor = theme.secondaryText
    }

    func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        (view as? UITableViewHeaderFooterView)?.textLabel?.textColor = theme.secondaryText
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].rows[indexPath.row]
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = theme.raised

        var c = UIListContentConfiguration.subtitleCell()
        c.text = row.title
        c.secondaryText = row.subtitle
        c.textProperties.color = row.tint ?? theme.text
        c.textProperties.numberOfLines = 0
        c.secondaryTextProperties.color = theme.secondaryText
        c.secondaryTextProperties.numberOfLines = 0
        if row.mono {
            c.textProperties.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
            c.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        }
        if let symbol = row.symbol {
            c.image = UIImage(systemName: symbol)
            c.imageProperties.tintColor = row.tint ?? theme.accent
        }
        cell.contentConfiguration = c

        if let toggle = row.toggle {
            let sw = UISwitch()
            sw.isOn = toggle.0
            let handler = toggle.1
            sw.addAction(UIAction { action in
                if let s = action.sender as? UISwitch { handler(s.isOn) }
            }, for: .valueChanged)
            cell.accessoryView = sw
            cell.selectionStyle = .none
        } else {
            cell.accessoryType = row.disclosure ? .disclosureIndicator : .none
            cell.selectionStyle = row.onTap == nil ? .none : .default
            let selected = UIView()
            selected.backgroundColor = theme.raised.withAlphaComponent(0.6)
            cell.selectedBackgroundView = selected
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        sections[indexPath.section].rows[indexPath.row].onTap?()
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let delete = sections[indexPath.section].rows[indexPath.row].onDelete else { return nil }
        let action = UIContextualAction(style: .destructive, title: "Delete") { _, _, done in
            delete()
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [action])
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard let menu = sections[indexPath.section].rows[indexPath.row].menu else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    // MARK: Helpers

    func prompt(_ title: String, message: String? = nil, text: String = "", placeholder: String = "",
                _ done: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = text
            field.placeholder = placeholder
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
            done(alert?.textFields?.first?.text ?? "")
        })
        present(alert, animated: true)
    }

    func choose(_ title: String, message: String? = nil,
                options: [(title: String, destructive: Bool, action: () -> Void)]) {
        guard !options.isEmpty else { return }
        let sheet = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
        for option in options {
            sheet.addAction(UIAlertAction(title: option.title, style: option.destructive ? .destructive : .default) { _ in
                option.action()
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        present(sheet, animated: true)
    }

    func toast(_ text: String) {
        toastView?.removeFromSuperview()

        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = theme.text
        label.translatesAutoresizingMaskIntoConstraints = false

        let box = UIView()
        box.backgroundColor = theme.raised
        box.layer.cornerRadius = 12
        box.layer.borderWidth = 0.5
        box.layer.borderColor = theme.separator.cgColor
        box.alpha = 0
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        view.addSubview(box)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            box.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            box.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            box.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48)
        ])
        toastView = box

        UIView.animate(withDuration: 0.2) { box.alpha = 1 }
        UIView.animate(withDuration: 0.3, delay: 1.8, options: []) { box.alpha = 0 } completion: { [weak self, weak box] _ in
            box?.removeFromSuperview()
            if self?.toastView === box { self?.toastView = nil }
        }
    }

    func show(text: String, title: String) {
        let viewer = RowTextViewerViewController(text: text, title: title, theme: theme)
        if let nav = navigationController {
            nav.pushViewController(viewer, animated: true)
        } else {
            present(UINavigationController(rootViewController: viewer), animated: true)
        }
    }
}

// MARK: - Plain text viewer

@MainActor
private final class RowTextViewerViewController: UIViewController {
    private let text: String
    private let theme: InspectorTheme

    init(text: String, title: String, theme: InspectorTheme) {
        self.text = text
        self.theme = theme
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background
        let textView = UITextView()
        textView.isEditable = false
        textView.text = text
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = theme.text
        textView.backgroundColor = theme.background
        textView.alwaysBounceVertical = true
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        let copy = text
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Copy", image: nil, primaryAction: UIAction { _ in
            UIPasteboard.general.string = copy
        }, menu: nil)
    }
}