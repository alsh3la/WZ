import UIKit

@MainActor
final class ConsolePanelViewController: UIViewController, InspectorPanel {

    private let inspector: WebInspector
    private let theme = InspectorTheme.current

    private var visible: [ConsoleEntry] = []
    private var activeChips = Set<String>()   // "error", "warn", "info" (info = log/info/debug)
    private var query = ""
    private var autoScroll = true
    private var expanded = Set<UUID>()

    private let table = UITableView(frame: .zero, style: .plain)
    private let inputField = UITextField()
    private lazy var filterField = InspectorUI.searchField(placeholder: "Filter", theme: theme)
    private lazy var exportButton = InspectorUI.iconButton("square.and.arrow.up", theme: theme, size: 32)
    private lazy var scrollButton = InspectorUI.iconButton("arrow.down.to.line", theme: theme, size: 32)
    private lazy var clearButton = InspectorUI.iconButton("trash", theme: theme, size: 32)
    private lazy var emptyState = InspectorUI.emptyState(symbol: "terminal", text: "No console output yet", theme: theme)
    private lazy var coalescer = Coalescer { [weak self] in self?.reloadNow() }

    init(inspector: WebInspector) {
        self.inspector = inspector
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: InspectorPanel

    func panelWillShow() {
        inspector.onConsoleChange = { [weak self] in self?.coalescer.fire() }
        reloadNow()
    }

    func panelDidHide() {
        inspector.onConsoleChange = nil
        inputField.resignFirstResponder()
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background

        let errorChip = makeChip("ERROR", color: theme.error, key: "error")
        let warnChip = makeChip("WARN", color: theme.warning, key: "warn")
        let infoChip = makeChip("INFO", color: theme.info, key: "info")

        filterField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        filterField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        filterField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.query = self.filterField.text ?? ""
            self.reloadNow()
        }, for: .editingChanged)

        exportButton.addAction(UIAction { [weak self] _ in self?.export() }, for: .touchUpInside)
        scrollButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.autoScroll.toggle()
            self.updateScrollButton()
            if self.autoScroll { self.scrollToBottom() }
        }, for: .touchUpInside)
        clearButton.addAction(UIAction { [weak self] _ in
            self?.expanded.removeAll()
            self?.inspector.clearConsole()
            self?.reloadNow()
        }, for: .touchUpInside)
        updateScrollButton()

        let bar = UIStackView(arrangedSubviews: [filterField, errorChip, warnChip, infoChip, exportButton, scrollButton, clearButton])
        bar.axis = .horizontal
        bar.spacing = 6
        bar.alignment = .center
        bar.translatesAutoresizingMaskIntoConstraints = false

        let topLine = InspectorUI.separator(theme: theme)

        table.translatesAutoresizingMaskIntoConstraints = false
        table.backgroundColor = .clear
        table.separatorColor = theme.separator.withAlphaComponent(0.5)
        table.separatorInset = .zero
        table.dataSource = self
        table.delegate = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 30
        table.keyboardDismissMode = .interactive
        table.register(ConsoleCell.self, forCellReuseIdentifier: ConsoleCell.reuseID)

        let inputBar = UIView()
        inputBar.translatesAutoresizingMaskIntoConstraints = false
        inputBar.backgroundColor = theme.surface
        let inputLine = InspectorUI.separator(theme: theme)

        let prompt = UILabel()
        prompt.text = ">"
        prompt.font = .monospacedSystemFont(ofSize: 15, weight: .bold)
        prompt.textColor = theme.accent
        prompt.setContentHuggingPriority(.required, for: .horizontal)

        inputField.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        inputField.textColor = theme.text
        inputField.tintColor = theme.accent
        inputField.attributedPlaceholder = NSAttributedString(string: "Run JavaScript…", attributes: [
            .foregroundColor: theme.secondaryText, .font: UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        ])
        inputField.autocapitalizationType = .none
        inputField.autocorrectionType = .no
        inputField.spellCheckingType = .no
        inputField.smartQuotesType = .no
        inputField.smartDashesType = .no
        inputField.smartInsertDeleteType = .no
        inputField.keyboardType = .asciiCapable
        inputField.returnKeyType = .go
        inputField.delegate = self

        let runButton = InspectorUI.iconButton("play.fill", theme: theme, size: 34)
        runButton.addAction(UIAction { [weak self] _ in self?.runInput() }, for: .touchUpInside)

        let inputStack = UIStackView(arrangedSubviews: [prompt, inputField, runButton])
        inputStack.axis = .horizontal
        inputStack.spacing = 10
        inputStack.alignment = .center
        inputStack.translatesAutoresizingMaskIntoConstraints = false
        inputBar.addSubview(inputStack)
        inputBar.addSubview(inputLine)

        view.addSubview(bar)
        view.addSubview(topLine)
        view.addSubview(table)
        view.addSubview(emptyState)
        view.addSubview(inputBar)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            topLine.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 10),
            topLine.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            table.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: inputBar.topAnchor),

            emptyState.centerXAnchor.constraint(equalTo: table.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: table.centerYAnchor),
            emptyState.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),

            inputBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            inputBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            inputBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),

            inputLine.topAnchor.constraint(equalTo: inputBar.topAnchor),
            inputLine.leadingAnchor.constraint(equalTo: inputBar.leadingAnchor),
            inputLine.trailingAnchor.constraint(equalTo: inputBar.trailingAnchor),

            inputStack.topAnchor.constraint(equalTo: inputBar.topAnchor, constant: 8),
            inputStack.bottomAnchor.constraint(equalTo: inputBar.bottomAnchor, constant: -8),
            inputStack.leadingAnchor.constraint(equalTo: inputBar.leadingAnchor, constant: 14),
            inputStack.trailingAnchor.constraint(equalTo: inputBar.trailingAnchor, constant: -12)
        ])
    }

    // MARK: Filtering / reload

    private func matches(_ e: ConsoleEntry) -> Bool {
        if !activeChips.isEmpty, e.level != .input, e.level != .result {
            let key: String
            switch e.level {
            case .error: key = "error"
            case .warn: key = "warn"
            default: key = "info"
            }
            if !activeChips.contains(key) { return false }
        }
        if !query.isEmpty, !e.text.localizedCaseInsensitiveContains(query) { return false }
        return true
    }

    private func reloadNow() {
        guard isViewLoaded else { return }
        visible = inspector.console.filter { matches($0) }
        table.reloadData()
        emptyState.isHidden = !visible.isEmpty
        if autoScroll, !visible.isEmpty { scrollToBottom() }
    }

    private func scrollToBottom() {
        guard !visible.isEmpty else { return }
        table.layoutIfNeeded()
        table.scrollToRow(at: IndexPath(row: visible.count - 1, section: 0), at: .bottom, animated: false)
    }

    private func updateScrollButton() {
        InspectorUI.setActive(scrollButton, autoScroll, theme: theme)
    }

    // MARK: Actions

    private func runInput() {
        guard let code = inputField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else { return }
        inputField.text = ""
        autoScroll = true
        updateScrollButton()
        Task { await inspector.evaluate(code) }
    }

    private func export() {
        let text = InspectorExport.consoleText(inspector.console)
        let stamp = Int(Date().timeIntervalSince1970)
        InspectorExport.share(data: Data(text.utf8), filename: "console-\(stamp).txt", from: self, source: exportButton)
    }

    private func makeChip(_ title: String, color: UIColor, key: String) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.baseForegroundColor = color
        config.baseBackgroundColor = color.withAlphaComponent(0.16)
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 11, weight: .bold)
            return a
        }
        let button = UIButton(configuration: config)
        button.changesSelectionAsPrimaryAction = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.configurationUpdateHandler = { b in
            var c = b.configuration
            c?.baseBackgroundColor = color.withAlphaComponent(b.isSelected ? 0.42 : 0.16)
            b.configuration = c
        }
        button.addAction(UIAction { [weak self, weak button] _ in
            guard let self, let button else { return }
            if button.isSelected { self.activeChips.insert(key) } else { self.activeChips.remove(key) }
            self.reloadNow()
        }, for: .primaryActionTriggered)
        return button
    }
}

// MARK: - Table

extension ConsolePanelViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        visible.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ConsoleCell.reuseID, for: indexPath) as! ConsoleCell
        let entry = visible[indexPath.row]
        cell.configure(entry, expanded: expanded.contains(entry.id), theme: theme)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        let id = visible[indexPath.row].id
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        tableView.reloadRows(at: [indexPath], with: .none)
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let entry = visible[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var actions: [UIAction] = [
                UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = entry.text
                }
            ]
            if entry.level == .input {
                actions.append(UIAction(title: "Reuse", image: UIImage(systemName: "arrow.uturn.left")) { _ in
                    self?.inputField.text = entry.text
                    self?.inputField.becomeFirstResponder()
                })
            }
            return UIMenu(children: actions)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isDragging || scrollView.isDecelerating else { return }
        let atBottom = scrollView.contentOffset.y + scrollView.bounds.height >= scrollView.contentSize.height - 24
        if atBottom != autoScroll {
            autoScroll = atBottom
            updateScrollButton()
        }
    }
}

extension ConsolePanelViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        runInput()
        return false   // keep the keyboard up for the next command
    }
}

// MARK: - Cell

private final class ConsoleCell: UITableViewCell {
    static let reuseID = "ConsoleCell"

    private let icon = UIImageView()
    private let label = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear

        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.contentMode = .scaleAspectFit
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        label.lineBreakMode = .byCharWrapping

        contentView.addSubview(icon)
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            icon.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -7)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ e: ConsoleEntry, expanded: Bool, theme: InspectorTheme) {
        label.text = e.text
        label.numberOfLines = expanded ? 0 : 6

        var symbol: String?
        var tint = theme.secondaryText
        var textColor = theme.text
        var background = UIColor.clear

        switch e.level {
        case .log, .debug:
            break
        case .info:
            symbol = "info.circle.fill"; tint = theme.info
        case .warn:
            symbol = "exclamationmark.triangle.fill"; tint = theme.warning
            textColor = theme.warning; background = theme.warning.withAlphaComponent(0.08)
        case .error:
            symbol = "xmark.octagon.fill"; tint = theme.error
            textColor = theme.error; background = theme.error.withAlphaComponent(0.10)
        case .input:
            symbol = "chevron.right"; tint = theme.accent
            textColor = theme.secondaryText
        case .result:
            symbol = "arrow.turn.down.left"; tint = theme.secondaryText
        }

        icon.image = symbol.flatMap { UIImage(systemName: $0) }
        icon.tintColor = tint
        label.textColor = textColor
        contentView.backgroundColor = background
    }
}
