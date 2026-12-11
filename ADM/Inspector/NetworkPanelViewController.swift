import UIKit

@MainActor
final class NetworkPanelViewController: UIViewController, InspectorPanel {

    enum Filter: String, CaseIterable {
        case all = "All"
        case api = "Fetch / XHR"
        case assets = "Documents & Assets"
        case failed = "Failed"
    }

    private let inspector: WebInspector
    private let theme = InspectorTheme.current

    private var visible: [NetworkEntry] = []
    private var filter: Filter = .all
    private var query = ""

    private let table = UITableView(frame: .zero, style: .plain)
    private lazy var searchField = InspectorUI.searchField(placeholder: "Filter", theme: theme)
    private lazy var filterButton = InspectorUI.iconButton("line.3.horizontal.decrease", theme: theme, size: 32)
    private lazy var exportButton = InspectorUI.iconButton("square.and.arrow.up", theme: theme, size: 32)
    private lazy var clearButton = InspectorUI.iconButton("trash", theme: theme, size: 32)
    private lazy var emptyState = InspectorUI.emptyState(symbol: "antenna.radiowaves.left.and.right", text: "No requests yet", theme: theme)
    private lazy var coalescer = Coalescer { [weak self] in self?.reloadNow() }

    init(inspector: WebInspector) {
        self.inspector = inspector
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: InspectorPanel

    func panelWillShow() {
        inspector.onNetworkChange = { [weak self] in self?.coalescer.fire() }
        reloadNow()
    }

    func panelDidHide() {
        inspector.onNetworkChange = nil
        searchField.resignFirstResponder()
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background

        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.query = self.searchField.text ?? ""
            self.reloadNow()
        }, for: .editingChanged)

        filterButton.showsMenuAsPrimaryAction = true
        rebuildMenu()

        exportButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let stamp = Int(Date().timeIntervalSince1970)
            InspectorExport.share(data: InspectorExport.har(self.inspector.network), filename: "network-\(stamp).har", from: self, source: self.exportButton)
        }, for: .touchUpInside)

        clearButton.addAction(UIAction { [weak self] _ in
            self?.inspector.clearNetwork()
            self?.reloadNow()
        }, for: .touchUpInside)

        let bar = UIStackView(arrangedSubviews: [searchField, filterButton, exportButton, clearButton])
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
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 52
        table.keyboardDismissMode = .interactive
        table.register(NetworkCell.self, forCellReuseIdentifier: NetworkCell.reuseID)

        view.addSubview(bar)
        view.addSubview(line)
        view.addSubview(table)
        view.addSubview(emptyState)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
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

    // MARK: Filtering

    private func rebuildMenu() {
        let filterActions = Filter.allCases.map { f in
            UIAction(title: f.rawValue, state: f == filter ? .on : .off) { [weak self] _ in
                self?.filter = f
                self?.rebuildMenu()
                self?.reloadNow()
            }
        }
        let preserve = UIAction(title: "Preserve log", image: UIImage(systemName: "pin"), state: inspector.preserveLog ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.inspector.preserveLog.toggle()
            self.rebuildMenu()
        }
        filterButton.menu = UIMenu(children: [
            UIMenu(title: "", options: .displayInline, children: filterActions),
            preserve
        ])
        InspectorUI.setActive(filterButton, filter != .all, theme: theme)
    }

    private func matches(_ e: NetworkEntry) -> Bool {
        switch filter {
        case .all: break
        case .api: if e.kind != .fetch && e.kind != .xhr { return false }
        case .assets: if e.kind != .resource && e.kind != .document { return false }
        case .failed: if e.state != .failed && !e.isHTTPError { return false }
        }
        if !query.isEmpty, !e.url.localizedCaseInsensitiveContains(query) { return false }
        return true
    }

    private func reloadNow() {
        guard isViewLoaded else { return }
        visible = inspector.network.reversed().filter { matches($0) }   // newest first
        table.reloadData()
        emptyState.isHidden = !visible.isEmpty
    }
}

// MARK: - Table

extension NetworkPanelViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        visible.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: NetworkCell.reuseID, for: indexPath) as! NetworkCell
        cell.configure(visible[indexPath.row], theme: theme)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let detail = NetworkDetailViewController(entry: visible[indexPath.row])
        navigationController?.pushViewController(detail, animated: true)
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let entry = visible[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                PlaygroundPin.menu(for: entry),
                UIAction(title: "Copy URL", image: UIImage(systemName: "link")) { _ in UIPasteboard.general.string = entry.url },
                UIAction(title: "Copy as cURL", image: UIImage(systemName: "terminal")) { _ in UIPasteboard.general.string = entry.curlCommand }
            ])
        }
    }
}

// MARK: - Cell

private final class NetworkCell: UITableViewCell {
    static let reuseID = "NetworkCell"

    private let nameLabel = UILabel()
    private let detailLabel = UILabel()
    private let statusLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        let selected = UIView()
        selected.backgroundColor = UIColor.white.withAlphaComponent(0.06)
        selectedBackgroundView = selected

        nameLabel.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.lineBreakMode = .byTruncatingTail
        statusLabel.font = .monospacedSystemFont(ofSize: 12, weight: .bold)
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        for v in [nameLabel, detailLabel, statusLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            statusLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            statusLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),

            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            nameLabel.trailingAnchor.constraint(equalTo: statusLabel.leadingAnchor, constant: -8),
            nameLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 9),

            detailLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            detailLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 3),
            detailLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -9)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @MainActor
    func configure(_ e: NetworkEntry, theme: InspectorTheme) {
        nameLabel.text = e.displayName
        nameLabel.textColor = (e.state == .failed || e.isHTTPError) ? theme.error : theme.text
        detailLabel.textColor = theme.secondaryText

        let isRequest = e.kind == .fetch || e.kind == .xhr
        var parts: [String] = [isRequest ? e.method : (e.initiator ?? e.kind.rawValue)]
        if !e.host.isEmpty { parts.append(e.host) }
        if let d = e.duration { parts.append(InspectorFormat.duration(d)) }
        if let s = e.size, s > 0 { parts.append(InspectorFormat.bytes(s)) }
        detailLabel.text = parts.joined(separator: " · ")

        switch e.state {
        case .pending:
            statusLabel.text = "…"
            statusLabel.textColor = theme.secondaryText
        case .failed:
            statusLabel.text = "ERR"
            statusLabel.textColor = theme.error
        case .finished:
            guard let s = e.status else {
                statusLabel.text = "—"
                statusLabel.textColor = theme.secondaryText
                return
            }
            statusLabel.text = "\(s)"
            switch s {
            case 200..<300: statusLabel.textColor = theme.success
            case 300..<400: statusLabel.textColor = theme.info
            case 400..<500: statusLabel.textColor = theme.warning
            default: statusLabel.textColor = theme.error
            }
        }
    }
}

// MARK: - Detail

@MainActor
final class NetworkDetailViewController: InspectorDetailViewController {

    private let entry: NetworkEntry
    private let segment = UISegmentedControl(items: ["Headers", "Request", "Response"])
    private let textView = UITextView()

    init(entry: NetworkEntry) {
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
        title = entry.displayName
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()

        segment.selectedSegmentIndex = 0
        segment.translatesAutoresizingMaskIntoConstraints = false
        segment.addAction(UIAction { [weak self] _ in self?.render() }, for: .valueChanged)

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.backgroundColor = theme.background
        textView.isEditable = false
        textView.alwaysBounceVertical = true
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 10, bottom: 24, right: 10)

        view.addSubview(segment)
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            segment.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            segment.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            segment.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            textView.topAnchor.constraint(equalTo: segment.bottomAnchor, constant: 8),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let e = entry
        let menu = UIMenu(children: [
            PlaygroundPin.menu(for: e) { [weak self] role, ok in self?.showPinned(role, ok) },
            UIAction(title: "Copy URL", image: UIImage(systemName: "link")) { _ in UIPasteboard.general.string = e.url },
            UIAction(title: "Copy as cURL", image: UIImage(systemName: "terminal")) { _ in UIPasteboard.general.string = e.curlCommand },
            UIAction(title: "Copy Response", image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = e.responseBody ?? "" },
            UIAction(title: "Refresh", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.render() }
        ])
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: nil, image: UIImage(systemName: "ellipsis.circle"), primaryAction: nil, menu: menu)
        render()
    }

    private func showPinned(_ role: StepRole, _ ok: Bool) {
        navigationItem.prompt = ok ? "Pinned as \(role.title) step" : "Couldn't pin this request"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.navigationItem.prompt = nil }
    }

    private func render() {
        let out = NSMutableAttributedString()
        let mono = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let bold = UIFont.monospacedSystemFont(ofSize: 12, weight: .bold)

        func add(_ s: String, font: UIFont? = nil, color: UIColor? = nil) {
            out.append(NSAttributedString(string: s, attributes: [.font: font ?? mono, .foregroundColor: color ?? theme.text]))
        }
        func section(_ title: String) {
            if out.length > 0 { add("\n") }
            add(title.uppercased() + "\n", font: .systemFont(ofSize: 11, weight: .bold), color: theme.accent)
        }
        func pair(_ k: String, _ v: String) {
            add(k + ": ", font: bold, color: theme.syntaxAttr)
            add(v + "\n")
        }

        switch segment.selectedSegmentIndex {
        case 0:
            section("General")
            pair("URL", entry.url)
            pair("Method", entry.method)
            if let s = entry.status { pair("Status", "\(s) \(entry.statusText ?? "")") }
            if let e = entry.error { pair("Error", e) }
            if let m = entry.mimeType, !m.isEmpty { pair("Type", m) }
            if let s = entry.size { pair("Size", InspectorFormat.bytes(s)) }
            if let d = entry.duration { pair("Time", InspectorFormat.duration(d)) }
            if let i = entry.initiator { pair("Initiator", i) }
            section("Request Headers")
            if entry.requestHeaders.isEmpty { add("(none captured)\n", color: theme.secondaryText) }
            for (k, v) in entry.requestHeaders.sorted(by: { $0.key < $1.key }) { pair(k, v) }
            section("Response Headers")
            if entry.responseHeaders.isEmpty { add("(none captured)\n", color: theme.secondaryText) }
            for (k, v) in entry.responseHeaders.sorted(by: { $0.key < $1.key }) { pair(k, v) }
        case 1:
            if let body = entry.requestBody, !body.isEmpty {
                add(pretty(body))
            } else {
                add("No request body", color: theme.secondaryText)
            }
        default:
            if let body = entry.responseBody, !body.isEmpty {
                add(pretty(body))
            } else if entry.state == .pending {
                add("Request still in flight. Use Refresh.", color: theme.secondaryText)
            } else {
                add("Body not captured (binary, over 1 MB, streamed, or opaque cross-origin).", color: theme.secondaryText)
            }
        }
        textView.attributedText = out
        textView.setContentOffset(.zero, animated: false)
    }

    private func pretty(_ s: String) -> String {
        guard let first = s.first, first == "{" || first == "[",
              let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]),
              let str = String(data: out, encoding: .utf8) else { return s }
        return str
    }
}
