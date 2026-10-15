import UIKit

@MainActor
final class ElementsPanelViewController: UIViewController, InspectorPanel {

    private let inspector: WebInspector
    private let theme = InspectorTheme.current

    private var roots: [DOMNode] = []
    private var rows: [DOMNode] = []
    private var selectedID: Int?
    private var picking = false
    private var didAutoExpand = false
    private var refreshing = false
    private var refreshAgain = false

    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"
    ]

    private let table = UITableView(frame: .zero, style: .plain)
    private let hostLabel = UILabel()
    private lazy var pickButton = InspectorUI.iconButton("scope", theme: theme, size: 32)
    private lazy var refreshButton = InspectorUI.iconButton("arrow.clockwise", theme: theme, size: 32)
    private lazy var emptyState = InspectorUI.emptyState(symbol: "square.stack.3d.up", text: "No document loaded", theme: theme)
    private lazy var domCoalescer = Coalescer(delay: .milliseconds(250)) { [weak self] in self?.refresh() }

    init(inspector: WebInspector) {
        self.inspector = inspector
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: InspectorPanel

    func panelWillShow() {
        inspector.onDOMChange = { [weak self] in self?.domCoalescer.fire() }
        inspector.onNavigation = { [weak self] isReady in
            guard let self else { return }
            if isReady {
                self.refresh()
            } else {
                self.roots = []
                self.rows = []
                self.didAutoExpand = false
                self.selectedID = nil
                self.reloadTable()
            }
        }
        hostLabel.text = inspector.pageURL?.host ?? inspector.pageTitle ?? ""
        refresh()
    }

    func panelDidHide() {
        inspector.onDOMChange = nil
        inspector.onNavigation = nil
        domCoalescer.cancel()
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background

        hostLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        hostLabel.textColor = theme.secondaryText
        hostLabel.lineBreakMode = .byTruncatingMiddle

        pickButton.addAction(UIAction { [weak self] _ in self?.togglePicking() }, for: .touchUpInside)
        refreshButton.addAction(UIAction { [weak self] _ in self?.refresh() }, for: .touchUpInside)

        let bar = UIStackView(arrangedSubviews: [hostLabel, pickButton, refreshButton])
        bar.axis = .horizontal
        bar.spacing = 6
        bar.alignment = .center
        bar.translatesAutoresizingMaskIntoConstraints = false
        hostLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let line = InspectorUI.separator(theme: theme)

        table.translatesAutoresizingMaskIntoConstraints = false
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.dataSource = self
        table.delegate = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 28
        table.register(ElementCell.self, forCellReuseIdentifier: ElementCell.reuseID)

        view.addSubview(bar)
        view.addSubview(line)
        view.addSubview(table)
        view.addSubview(emptyState)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            line.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 10),
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            table.topAnchor.constraint(equalTo: line.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyState.centerXAnchor.constraint(equalTo: table.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: table.centerYAnchor)
        ])
    }

    // MARK: Picker

    private func togglePicking() {
        picking.toggle()
        inspector.setPicking(picking)
        InspectorUI.setActive(pickButton, picking, theme: theme)
        if picking, let sheet = navigationController?.sheetPresentationController {
            // Drop to half height so the page is visible to tap.
            sheet.animateChanges { sheet.selectedDetentIdentifier = .medium }
        }
    }

    /// Called by the container when the user tapped an element in the page while picking.
    func didPick(_ id: Int) {
        picking = false
        InspectorUI.setActive(pickButton, false, theme: theme)
        Task {
            guard let chain = try? await inspector.domChain(id) else { return }
            if roots.isEmpty { await refreshAll() }
            var level = roots
            for ancestorID in chain.dropLast() {
                guard let node = level.first(where: { $0.id == ancestorID }) else { break }
                if !node.isLoaded { await reloadChildren(of: node) }
                node.isExpanded = true
                level = node.children
            }
            selectedID = id
            rebuildRows()
            if let index = rows.firstIndex(where: { $0.id == id }) {
                table.scrollToRow(at: IndexPath(row: index, section: 0), at: .middle, animated: true)
            }
        }
    }

    // MARK: Loading

    private func refresh() {
        guard isViewLoaded else { return }
        if refreshing { refreshAgain = true; return }
        refreshing = true
        Task {
            repeat {
                refreshAgain = false
                await refreshAll()
            } while refreshAgain
            refreshing = false
        }
    }

    private func refreshAll() async {
        guard let dtos = try? await inspector.domChildren(of: 0) else { return }
        roots = merge(old: roots, dtos: dtos, parent: nil)
        for node in roots where node.isExpanded { await reloadChildren(of: node) }

        if !didAutoExpand, let html = roots.first(where: { $0.dto.tag == "html" }) {
            didAutoExpand = true
            await reloadChildren(of: html)
            html.isExpanded = true
        }
        rebuildRows()
    }

    private func reloadChildren(of node: DOMNode) async {
        guard let dtos = try? await inspector.domChildren(of: node.id) else { return }
        node.children = merge(old: node.children, dtos: dtos, parent: node)
        node.isLoaded = true
        for child in node.children where child.isExpanded { await reloadChildren(of: child) }
    }

    /// Reuses existing node objects (keeps expansion state) when ids match.
    private func merge(old: [DOMNode], dtos: [DOMNodeDTO], parent: DOMNode?) -> [DOMNode] {
        let depth = (parent?.depth ?? -1) + 1
        let byID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return dtos.map { dto in
            if let existing = byID[dto.id] {
                existing.dto = dto
                existing.parent = parent
                return existing
            }
            return DOMNode(dto: dto, depth: depth, parent: parent)
        }
    }

    private func rebuildRows() {
        var out: [DOMNode] = []
        func flatten(_ nodes: [DOMNode]) {
            for n in nodes {
                out.append(n)
                if n.isExpanded && n.isExpandable { flatten(n.children) }
            }
        }
        flatten(roots)
        rows = out
        reloadTable()
    }

    private func reloadTable() {
        guard isViewLoaded else { return }
        table.reloadData()
        emptyState.isHidden = !rows.isEmpty
    }

    private func toggle(_ node: DOMNode) {
        if node.isExpanded {
            node.isExpanded = false
            rebuildRows()
            return
        }
        Task {
            if !node.isLoaded { await reloadChildren(of: node) }
            node.isExpanded = true
            rebuildRows()
        }
    }

    // MARK: Row text

    private func attributed(for node: DOMNode) -> NSAttributedString {
        let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let out = NSMutableAttributedString()
        func add(_ s: String, _ color: UIColor) {
            out.append(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color]))
        }
        let dto = node.dto

        switch dto.type {
        case 1:
            let tag = dto.tag ?? "?"
            func closeTag() {
                add("</", theme.punctuation); add(tag, theme.syntaxTag); add(">", theme.punctuation)
            }
            add("<", theme.punctuation)
            add(tag, theme.syntaxTag)
            for pair in dto.attrs ?? [] where pair.count == 2 {
                add(" ", theme.text)
                add(pair[0], theme.syntaxAttr)
                if !pair[1].isEmpty {
                    add("=\"", theme.punctuation)
                    add(pair[1], theme.syntaxValue)
                    add("\"", theme.punctuation)
                }
            }
            add(">", theme.punctuation)
            if let text = dto.text {
                add(text, theme.text)
                closeTag()
            } else if dto.n > 0 {
                if !node.isExpanded {
                    add("…", theme.secondaryText)
                    closeTag()
                }
            } else if !Self.voidTags.contains(tag) {
                closeTag()
            }
        case 3:
            add("\"" + (dto.text ?? "") + "\"", theme.text)
        case 8:
            add("<!-- " + (dto.text ?? "") + " -->", theme.syntaxComment)
        default:
            add(dto.text ?? "", theme.secondaryText)
        }
        return out
    }
}

// MARK: - Table

extension ElementsPanelViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ElementCell.reuseID, for: indexPath) as! ElementCell
        let node = rows[indexPath.row]
        cell.configure(
            text: attributed(for: node),
            depth: node.depth,
            expandable: node.isExpandable,
            expanded: node.isExpanded,
            selected: node.id == selectedID,
            showsInfo: node.isElement,
            theme: theme
        )
        cell.onToggle = { [weak self, weak node] in
            guard let self, let node else { return }
            self.toggle(node)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        let node = rows[indexPath.row]
        guard node.isElement else { return }
        selectedID = node.id
        inspector.highlight(node.id)
        tableView.reloadData()
    }

    func tableView(_ tableView: UITableView, accessoryButtonTappedForRowWith indexPath: IndexPath) {
        let node = rows[indexPath.row]
        guard node.isElement else { return }
        selectedID = node.id
        inspector.highlight(node.id)
        let detail = ElementDetailViewController(inspector: inspector, nodeID: node.id) { [weak self] in
            self?.refresh()
        }
        navigationController?.pushViewController(detail, animated: true)
    }
}

// MARK: - Cell

private final class ElementCell: UITableViewCell {
    static let reuseID = "ElementCell"

    private let chevron = UIButton(type: .system)
    private let label = UILabel()
    private var chevronLeading: NSLayoutConstraint!
    var onToggle: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none

        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 3
        label.lineBreakMode = .byCharWrapping

        contentView.addSubview(chevron)
        contentView.addSubview(label)
        chevronLeading = chevron.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6)
        NSLayoutConstraint.activate([
            chevronLeading,
            chevron.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            chevron.widthAnchor.constraint(equalToConstant: 26),
            chevron.heightAnchor.constraint(equalToConstant: 26),
            label.leadingAnchor.constraint(equalTo: chevron.trailingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: NSAttributedString, depth: Int, expandable: Bool, expanded: Bool, selected: Bool, showsInfo: Bool, theme: InspectorTheme) {
        label.attributedText = text
        chevronLeading.constant = 6 + CGFloat(min(depth, 12)) * 12
        chevron.setImage(UIImage(systemName: expanded ? "chevron.down" : "chevron.right",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)), for: .normal)
        chevron.tintColor = theme.secondaryText
        chevron.alpha = expandable ? 1 : 0
        chevron.isUserInteractionEnabled = expandable
        contentView.backgroundColor = selected ? theme.accent.withAlphaComponent(0.20) : .clear
        accessoryType = showsInfo ? .detailButton : .none
        tintColor = theme.accent
    }
}

// MARK: - Element detail

@MainActor
final class ElementDetailViewController: InspectorDetailViewController {

    private enum Section: Int, CaseIterable {
        case selector, attributes, layout, computed

        var title: String {
            switch self {
            case .selector: return "Selector"
            case .attributes: return "Attributes"
            case .layout: return "Layout (viewport coordinates)"
            case .computed: return "Computed styles"
            }
        }
    }

    private let inspector: WebInspector
    private let nodeID: Int
    private let onChange: () -> Void
    private var info: DOMInfo?
    private var errorText: String?
    private var replaced = false
    private let table = UITableView(frame: .zero, style: .insetGrouped)

    init(inspector: WebInspector, nodeID: Int, onChange: @escaping () -> Void) {
        self.inspector = inspector
        self.nodeID = nodeID
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        table.translatesAutoresizingMaskIntoConstraints = false
        table.backgroundColor = theme.background
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        Task { await reload() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if replaced {   // outerHTML was replaced -> this node id is gone
            onChange()
            navigationController?.popViewController(animated: true)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent { inspector.clearHighlight() }
    }

    // MARK: Data

    private func reload() async {
        do {
            let result = try await inspector.domInfo(nodeID)
            if result.ok {
                info = result
                errorText = nil
                title = "<\(result.tag ?? "node")>"
                navigationItem.rightBarButtonItem = UIBarButtonItem(title: nil, image: UIImage(systemName: "ellipsis.circle"), primaryAction: nil, menu: makeMenu())
            } else {
                info = nil
                errorText = result.error ?? "Element not available"
            }
        } catch {
            info = nil
            errorText = WebInspector.describe(error)
        }
        table.reloadData()
    }

    private func makeMenu() -> UIMenu {
        let id = nodeID
        let inspector = inspector
        return UIMenu(children: [
            UIAction(title: "Edit HTML", image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { [weak self] _ in self?.editHTML() },
            UIAction(title: "Replace Text Content", image: UIImage(systemName: "textformat")) { [weak self] _ in self?.editText() },
            UIAction(title: "Copy HTML", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in UIPasteboard.general.string = self?.info?.html },
            UIAction(title: "Copy Selector", image: UIImage(systemName: "number")) { [weak self] _ in UIPasteboard.general.string = self?.info?.selector },
            UIAction(title: "Scroll Into View", image: UIImage(systemName: "viewfinder")) { _ in inspector.highlight(id, scroll: true) },
            UIAction(title: "Delete Element", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.deleteNode() }
        ])
    }

    // MARK: Mutations

    private func mutate(_ function: String, _ args: [Any]) {
        Task {
            if let error = await inspector.perform(function, [nodeID] + args) {
                InspectorUI.alert("Couldn't update", error, from: self)
            } else {
                await reload()
                onChange()
            }
        }
    }

    private func editHTML() {
        let editor = TextEditorViewController(title: "Edit HTML", text: info?.html ?? "") { [weak self] html in
            guard let self else { return nil }
            let error = await self.inspector.perform("setHTML", [self.nodeID, html])
            if error == nil { self.replaced = true }
            return error
        }
        navigationController?.pushViewController(editor, animated: true)
    }

    private func editText() {
        let ac = UIAlertController(title: "Replace Text Content", message: "Removes all child nodes of this element.", preferredStyle: .alert)
        ac.addTextField { $0.placeholder = "Text" }
        ac.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        ac.addAction(UIAlertAction(title: "Apply", style: .default) { [weak self, weak ac] _ in
            self?.mutate("setText", [ac?.textFields?.first?.text ?? ""])
        })
        present(ac, animated: true)
    }

    private func deleteNode() {
        Task {
            if let error = await inspector.perform("remove", [nodeID]) {
                InspectorUI.alert("Couldn't delete", error, from: self)
            } else {
                onChange()
                navigationController?.popViewController(animated: true)
            }
        }
    }

    private func promptAttribute(name: String?, value: String?) {
        let ac = UIAlertController(title: name == nil ? "Add Attribute" : "Edit Attribute", message: nil, preferredStyle: .alert)
        ac.addTextField {
            $0.placeholder = "name"
            $0.text = name
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
            $0.isEnabled = name == nil
        }
        ac.addTextField {
            $0.placeholder = "value"
            $0.text = value
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
        }
        ac.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        ac.addAction(UIAlertAction(title: "Save", style: .default) { [weak self, weak ac] _ in
            guard let n = ac?.textFields?[0].text, !n.isEmpty, let v = ac?.textFields?[1].text else { return }
            self?.mutate("setAttr", [n, v])
        })
        present(ac, animated: true)
    }
}

extension ElementDetailViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        info == nil ? 1 : Section.allCases.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let info, let s = Section(rawValue: section) else { return 1 }
        switch s {
        case .selector: return 1
        case .attributes: return (info.attrs?.count ?? 0) + 1
        case .layout: return info.rect == nil ? 0 : 1
        case .computed: return info.computed?.count ?? 0
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard info != nil, let s = Section(rawValue: section) else { return nil }
        if s == .layout && info?.rect == nil { return nil }
        return s.title
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.backgroundColor = theme.surface
        var c = UIListContentConfiguration.subtitleCell()
        let mono = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let monoBold = UIFont.monospacedSystemFont(ofSize: 12, weight: .semibold)

        guard let info, let section = Section(rawValue: indexPath.section) else {
            c.text = errorText ?? "Loading…"
            c.textProperties.color = theme.secondaryText
            cell.contentConfiguration = c
            return cell
        }

        switch section {
        case .selector:
            c.text = info.selector ?? ""
            c.textProperties.font = mono
            c.textProperties.color = theme.text
        case .attributes:
            let attrs = info.attrs ?? []
            if indexPath.row < attrs.count, attrs[indexPath.row].count == 2 {
                c.text = attrs[indexPath.row][0]
                c.textProperties.font = monoBold
                c.textProperties.color = theme.syntaxAttr
                c.secondaryText = attrs[indexPath.row][1]
                c.secondaryTextProperties.font = mono
                c.secondaryTextProperties.color = theme.syntaxValue
                c.secondaryTextProperties.numberOfLines = 4
            } else {
                c.text = "Add attribute…"
                c.textProperties.color = theme.accent
                c.image = UIImage(systemName: "plus.circle")
                c.imageProperties.tintColor = theme.accent
            }
        case .layout:
            let r = info.rect ?? []
            if r.count == 4 {
                c.text = "x \(Int(r[0]))  y \(Int(r[1]))  \(Int(r[2])) × \(Int(r[3]))"
            }
            c.textProperties.font = mono
            c.textProperties.color = theme.text
        case .computed:
            let pair = (info.computed ?? [])[indexPath.row]
            c.text = pair.first ?? ""
            c.textProperties.font = monoBold
            c.textProperties.color = theme.syntaxAttr
            c.secondaryText = pair.count > 1 ? pair[1] : ""
            c.secondaryTextProperties.font = mono
            c.secondaryTextProperties.color = theme.text
        }
        cell.contentConfiguration = c
        return cell
    }

    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        (view as? UITableViewHeaderFooterView)?.textLabel?.textColor = theme.secondaryText
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let info, let section = Section(rawValue: indexPath.section) else { return }
        switch section {
        case .selector:
            UIPasteboard.general.string = info.selector
        case .attributes:
            let attrs = info.attrs ?? []
            if indexPath.row < attrs.count, attrs[indexPath.row].count == 2 {
                promptAttribute(name: attrs[indexPath.row][0], value: attrs[indexPath.row][1])
            } else {
                promptAttribute(name: nil, value: nil)
            }
        default:
            break
        }
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let info, Section(rawValue: indexPath.section) == .attributes else { return nil }
        let attrs = info.attrs ?? []
        guard indexPath.row < attrs.count, attrs[indexPath.row].count == 2 else { return nil }
        let name = attrs[indexPath.row][0]
        let delete = UIContextualAction(style: .destructive, title: "Remove") { [weak self] _, _, done in
            self?.mutate("removeAttr", [name])
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}
