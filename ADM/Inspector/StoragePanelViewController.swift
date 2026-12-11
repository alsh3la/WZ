import UIKit

@MainActor
final class StoragePanelViewController: UIViewController, InspectorPanel {

    private enum Scope: Int {
        case local, session, cookies

        var kind: StorageKind? {
            switch self {
            case .local: return .local
            case .session: return .session
            case .cookies: return nil
            }
        }
    }

    private let inspector: WebInspector
    private let theme = InspectorTheme.current

    private var scope: Scope = .local
    private var items: [(key: String, value: String)] = []
    private var cookies: [HTTPCookie] = []
    private var errorText: String?
    private var query = ""

    private let table = UITableView(frame: .zero, style: .plain)
    private let segment = UISegmentedControl(items: ["Local", "Session", "Cookies"])
    private lazy var searchField = InspectorUI.searchField(placeholder: "Filter", theme: theme)
    private lazy var addButton = InspectorUI.iconButton("plus", theme: theme, size: 32)
    private lazy var refreshButton = InspectorUI.iconButton("arrow.clockwise", theme: theme, size: 32)
    private lazy var clearButton = InspectorUI.iconButton("trash", theme: theme, size: 32)
    private let emptyLabel = UILabel()

    init(inspector: WebInspector) {
        self.inspector = inspector
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: InspectorPanel

    func panelWillShow() {
        inspector.onNavigation = { [weak self] isReady in
            if isReady { self?.reload() }
        }
        reload()
    }

    func panelDidHide() {
        inspector.onNavigation = nil
        searchField.resignFirstResponder()
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background

        segment.selectedSegmentIndex = 0
        segment.translatesAutoresizingMaskIntoConstraints = false
        segment.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.scope = Scope(rawValue: self.segment.selectedSegmentIndex) ?? .local
            self.reload()
        }, for: .valueChanged)

        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.query = self.searchField.text ?? ""
            self.table.reloadData()
            self.updateEmptyState()
        }, for: .editingChanged)

        addButton.addAction(UIAction { [weak self] _ in self?.promptNew() }, for: .touchUpInside)
        refreshButton.addAction(UIAction { [weak self] _ in self?.reload() }, for: .touchUpInside)
        clearButton.addAction(UIAction { [weak self] _ in self?.confirmClear() }, for: .touchUpInside)

        let bar = UIStackView(arrangedSubviews: [searchField, addButton, refreshButton, clearButton])
        bar.axis = .horizontal
        bar.spacing = 6
        bar.alignment = .center
        bar.translatesAutoresizingMaskIntoConstraints = false

        let line = InspectorUI.separator(theme: theme)

        table.translatesAutoresizingMaskIntoConstraints = false
        table.backgroundColor = .clear
        table.separatorColor = theme.separator.withAlphaComponent(0.5)
        table.dataSource = self
        table.delegate = self
        table.keyboardDismissMode = .interactive
        table.register(UITableViewCell.self, forCellReuseIdentifier: "cell")

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = theme.secondaryText.withAlphaComponent(0.8)
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0

        view.addSubview(segment)
        view.addSubview(bar)
        view.addSubview(line)
        view.addSubview(table)
        view.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            segment.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            segment.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            segment.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            bar.topAnchor.constraint(equalTo: segment.bottomAnchor, constant: 8),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            line.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            table.topAnchor.constraint(equalTo: line.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: table.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: table.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24)
        ])
    }

    // MARK: Data

    private var filteredItems: [(key: String, value: String)] {
        query.isEmpty ? items : items.filter {
            $0.key.localizedCaseInsensitiveContains(query) || $0.value.localizedCaseInsensitiveContains(query)
        }
    }

    private var filteredCookies: [HTTPCookie] {
        query.isEmpty ? cookies : cookies.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.value.localizedCaseInsensitiveContains(query)
        }
    }

    private func reload() {
        guard isViewLoaded else { return }
        Task { await reloadAsync() }
    }

    private func reloadAsync() async {
        if let kind = scope.kind {
            let result = await inspector.storageItems(kind)
            items = result.items
            errorText = result.error
        } else {
            cookies = await inspector.cookies()
            errorText = nil
        }
        table.reloadData()
        updateEmptyState()
    }

    private func updateEmptyState() {
        let count = scope == .cookies ? filteredCookies.count : filteredItems.count
        emptyLabel.isHidden = count > 0
        if let errorText {
            emptyLabel.text = errorText
        } else {
            emptyLabel.text = query.isEmpty ? "Nothing stored" : "No matches"
        }
    }

    // MARK: Actions

    private func promptNew() {
        let isCookie = scope == .cookies
        let ac = UIAlertController(title: isCookie ? "New Cookie" : "New Item", message: nil, preferredStyle: .alert)
        for placeholder in [isCookie ? "name" : "key", "value"] {
            ac.addTextField {
                $0.placeholder = placeholder
                $0.autocapitalizationType = .none
                $0.autocorrectionType = .no
            }
        }
        ac.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        ac.addAction(UIAlertAction(title: "Add", style: .default) { [weak self, weak ac] _ in
            guard let self,
                  let key = ac?.textFields?[0].text, !key.isEmpty,
                  let value = ac?.textFields?[1].text else { return }
            Task {
                if let kind = self.scope.kind {
                    if let error = await self.inspector.setStorage(kind, key: key, value: value) {
                        InspectorUI.alert("Couldn't save", error, from: self)
                    }
                } else if let host = self.inspector.webView?.url?.host {
                    let props: [HTTPCookiePropertyKey: Any] = [.name: key, .value: value, .domain: host, .path: "/"]
                    if let cookie = HTTPCookie(properties: props) { await self.inspector.setCookie(cookie) }
                }
                await self.reloadAsync()
            }
        })
        present(ac, animated: true)
    }

    private func confirmClear() {
        let title = scope == .cookies ? "Delete all cookies for this site?" : "Clear all items?"
        let ac = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        ac.addAction(UIAlertAction(title: "Clear", style: .destructive) { [weak self] _ in
            guard let self else { return }
            Task {
                if let kind = self.scope.kind {
                    _ = await self.inspector.clearStorage(kind)
                } else {
                    for cookie in self.cookies { await self.inspector.deleteCookie(cookie) }
                }
                await self.reloadAsync()
            }
        })
        present(ac, animated: true)
    }

    private func edit(row: Int) {
        if let kind = scope.kind {
            let key = filteredItems[row].key
            Task {
                let value = await inspector.storageValue(kind, key: key) ?? ""
                let editor = TextEditorViewController(title: key, text: value) { [weak self] newValue in
                    guard let self else { return nil }
                    let error = await self.inspector.setStorage(kind, key: key, value: newValue)
                    if error == nil { await self.reloadAsync() }
                    return error
                }
                navigationController?.pushViewController(editor, animated: true)
            }
        } else {
            let cookie = filteredCookies[row]
            let editor = TextEditorViewController(title: cookie.name, text: cookie.value) { [weak self] newValue in
                guard let self else { return nil }
                var props = cookie.properties ?? [:]
                props[.value] = newValue
                guard let updated = HTTPCookie(properties: props) else { return "Couldn't rebuild cookie" }
                await self.inspector.setCookie(updated)
                await self.reloadAsync()
                return nil
            }
            navigationController?.pushViewController(editor, animated: true)
        }
    }

    private func delete(row: Int) {
        Task {
            if let kind = scope.kind {
                _ = await inspector.removeStorage(kind, key: filteredItems[row].key)
            } else {
                await inspector.deleteCookie(filteredCookies[row])
            }
            await reloadAsync()
        }
    }

    private func cookieMeta(_ c: HTTPCookie) -> String {
        var parts = [c.domain, c.path]
        if let e = c.expiresDate {
            parts.append("exp " + e.formatted(date: .abbreviated, time: .shortened))
        } else {
            parts.append("session")
        }
        if c.isSecure { parts.append("Secure") }
        if c.isHTTPOnly { parts.append("HttpOnly") }
        if let s = c.sameSitePolicy { parts.append("SameSite=\(s.rawValue)") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Table

extension StoragePanelViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        scope == .cookies ? filteredCookies.count : filteredItems.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.backgroundColor = .clear
        let selected = UIView()
        selected.backgroundColor = UIColor.white.withAlphaComponent(0.06)
        cell.selectedBackgroundView = selected

        var c = UIListContentConfiguration.subtitleCell()
        c.textProperties.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        c.textProperties.color = theme.syntaxAttr
        c.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        c.secondaryTextProperties.color = theme.text
        c.secondaryTextProperties.numberOfLines = 3

        if scope == .cookies {
            let cookie = filteredCookies[indexPath.row]
            c.text = cookie.name
            c.secondaryText = cookie.value + "\n" + cookieMeta(cookie)
        } else {
            let item = filteredItems[indexPath.row]
            c.text = item.key
            c.secondaryText = item.value
        }
        cell.contentConfiguration = c
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        edit(row: indexPath.row)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, done in
            self?.delete(row: indexPath.row)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let row = indexPath.row
        let name: String
        let value: String
        if scope == .cookies {
            name = filteredCookies[row].name
            value = filteredCookies[row].value
        } else {
            name = filteredItems[row].key
            value = filteredItems[row].value
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(title: "Copy Name", image: UIImage(systemName: "textformat")) { _ in UIPasteboard.general.string = name },
                UIAction(title: "Copy Value", image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = value }
            ])
        }
    }
}
