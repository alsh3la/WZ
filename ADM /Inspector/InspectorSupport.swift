import UIKit

// MARK: - Panel contract

@MainActor
protocol InspectorPanel: UIViewController {
    func panelWillShow()
    func panelDidHide()
}

// MARK: - Console model

struct ConsoleEntry: Identifiable {
    enum Level: String { case log, info, warn, error, debug, input, result }
    let id = UUID()
    let level: Level
    let text: String
    let date: Date
    var sourceURL: String? = nil
}

// MARK: - Network model

final class NetworkEntry: Identifiable {
    enum Kind: String { case fetch, xhr, resource, document }
    enum State { case pending, finished, failed }

    let id: String
    let kind: Kind
    var method: String
    var url: String
    var started: Date
    var initiator: String?
    var requestHeaders: [String: String] = [:]
    var requestBody: String?
    var status: Int?
    var statusText: String?
    var responseHeaders: [String: String] = [:]
    var responseBody: String?
    var mimeType: String?
    var size: Int?
    var duration: TimeInterval?
    var error: String?
    var state: State = .pending

    init(id: String, kind: Kind, method: String, url: String, started: Date) {
        self.id = id
        self.kind = kind
        self.method = method
        self.url = url
        self.started = started
    }

    var parsedURL: URL? { URL(string: url) }
    var host: String { parsedURL?.host ?? "" }
    var isHTTPError: Bool { (status ?? 0) >= 400 }

    var displayName: String {
        guard let u = parsedURL else { return url }
        let last = u.lastPathComponent
        if !last.isEmpty && last != "/" { return last }
        return u.host ?? url
    }

    var curlCommand: String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var parts = ["curl", q(url)]
        if method != "GET" { parts += ["-X", method] }
        for (k, v) in requestHeaders.sorted(by: { $0.key < $1.key }) { parts += ["-H", q("\(k): \(v)")] }
        if let b = requestBody, !b.isEmpty, !b.hasPrefix("[") { parts += ["--data-raw", q(b)] }
        return parts.joined(separator: " ")
    }
}

// MARK: - DOM model

struct DOMNodeDTO: Decodable {
    let id: Int
    let type: Int
    let tag: String?
    let attrs: [[String]]?
    let n: Int
    let text: String?
}

final class DOMNode {
    var dto: DOMNodeDTO
    let depth: Int
    weak var parent: DOMNode?
    var children: [DOMNode] = []
    var isLoaded = false
    var isExpanded = false

    init(dto: DOMNodeDTO, depth: Int, parent: DOMNode?) {
        self.dto = dto
        self.depth = depth
        self.parent = parent
    }

    var id: Int { dto.id }
    var isElement: Bool { dto.type == 1 }
    var isExpandable: Bool { dto.n > 0 }
}

struct DOMInfo: Decodable {
    let ok: Bool
    let error: String?
    let tag: String?
    let selector: String?
    let html: String?
    let attrs: [[String]]?
    let rect: [Double]?
    let computed: [[String]]?
}

struct InspectorOK: Decodable {
    let ok: Bool
    let error: String?
}

struct StorageListResult: Decodable {
    let ok: Bool
    let error: String?
    let items: [[String]]
}

struct StorageValueResult: Decodable {
    let ok: Bool
    let value: String?
    let error: String?
}

enum StorageKind: String {
    case local, session
}

// MARK: - Theme
//
// Map these to your DS tokens, e.g.
//   InspectorTheme.current.background = DS.Color.background
// before presenting the inspector.

struct InspectorTheme {
    var background: UIColor
    var surface: UIColor
    var raised: UIColor
    var separator: UIColor
    var text: UIColor
    var secondaryText: UIColor
    var accent: UIColor
    var error: UIColor
    var warning: UIColor
    var info: UIColor
    var success: UIColor
    var syntaxTag: UIColor
    var syntaxAttr: UIColor
    var syntaxValue: UIColor
    var syntaxComment: UIColor
    var punctuation: UIColor

    static let `default` = InspectorTheme(
        background: UIColor(hex: 0x1B1B1F),
        surface: UIColor(hex: 0x232328),
        raised: UIColor(hex: 0x2D2D34),
        separator: UIColor(hex: 0x3A3A44),
        text: UIColor(hex: 0xEDEDF2),
        secondaryText: UIColor(hex: 0x8E8E99),
        accent: UIColor(hex: 0x818CF8),
        error: UIColor(hex: 0xF87171),
        warning: UIColor(hex: 0xFBBF24),
        info: UIColor(hex: 0x60A5FA),
        success: UIColor(hex: 0x34D399),
        syntaxTag: UIColor(hex: 0xC792EA),
        syntaxAttr: UIColor(hex: 0xFFCB6B),
        syntaxValue: UIColor(hex: 0xC3E88D),
        syntaxComment: UIColor(hex: 0x697098),
        punctuation: UIColor(hex: 0x8E8E99)
    )

    @MainActor static var current = InspectorTheme.default
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

// MARK: - Formatting

@MainActor
enum InspectorFormat {
    static func bytes(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }

    static func duration(_ t: TimeInterval) -> String {
        t < 1 ? "\(Int((t * 1000).rounded())) ms" : String(format: "%.2f s", t)
    }

    static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}

// MARK: - Export

@MainActor
enum InspectorExport {
    static func consoleText(_ entries: [ConsoleEntry]) -> String {
        entries.map { "[\(InspectorFormat.time.string(from: $0.date))] \($0.level.rawValue.uppercased()) \($0.text)" }
            .joined(separator: "\n")
    }

    static func har(_ entries: [NetworkEntry]) -> Data {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        func pairs(_ d: [String: String]) -> [[String: String]] {
            d.sorted { $0.key < $1.key }.map { ["name": $0.key, "value": $0.value] }
        }

        let list: [[String: Any]] = entries.map { e -> [String: Any] in
            let contentType = e.requestHeaders.first(where: { $0.key.lowercased() == "content-type" })?.value ?? ""
            var request: [String: Any] = [
                "method": e.method,
                "url": e.url,
                "httpVersion": "HTTP/1.1",
                "headers": pairs(e.requestHeaders),
                "queryString": [[String: String]](),
                "cookies": [[String: String]](),
                "headersSize": -1,
                "bodySize": -1
            ]
            if let body = e.requestBody {
                request["postData"] = ["mimeType": contentType, "text": body]
            }
            let content: [String: Any] = [
                "size": e.size ?? 0,
                "mimeType": e.mimeType ?? "",
                "text": e.responseBody ?? ""
            ]
            let response: [String: Any] = [
                "status": e.status ?? 0,
                "statusText": e.statusText ?? "",
                "httpVersion": "HTTP/1.1",
                "headers": pairs(e.responseHeaders),
                "cookies": [[String: String]](),
                "content": content,
                "redirectURL": "",
                "headersSize": -1,
                "bodySize": e.size ?? -1
            ]
            let ms = (e.duration ?? 0) * 1000
            let timings: [String: Double] = ["send": 0, "wait": ms, "receive": 0]
            return [
                "startedDateTime": iso.string(from: e.started),
                "time": ms,
                "request": request,
                "response": response,
                "cache": [String: String](),
                "timings": timings
            ]
        }

        let log: [String: Any] = [
            "version": "1.2",
            "creator": ["name": "WebInspector", "version": "1.0"],
            "entries": list
        ]
        let root: [String: Any] = ["log": log]
        return (try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .withoutEscapingSlashes])) ?? Data()
    }

    static func share(data: Data, filename: String, from vc: UIViewController, source: UIView) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do { try data.write(to: url) } catch { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = source
        sheet.popoverPresentationController?.sourceRect = source.bounds
        vc.present(sheet, animated: true)
    }
}

// MARK: - Coalescer (batches bursty updates into one UI reload)

@MainActor
final class Coalescer {
    private var task: Task<Void, Never>?
    private let delay: Duration
    private let action: @MainActor () -> Void

    init(delay: Duration = .milliseconds(80), action: @escaping @MainActor () -> Void) {
        self.delay = delay
        self.action = action
    }

    func fire() {
        guard task == nil else { return }
        task = Task { [delay] in
            try? await Task.sleep(for: delay)
            self.task = nil
            self.action()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

// MARK: - UI helpers

@MainActor
enum InspectorUI {
    static func iconButton(_ symbol: String, theme: InspectorTheme, size: CGFloat = 34) -> UIButton {
        var c = UIButton.Configuration.filled()
        c.image = UIImage(systemName: symbol)
        c.baseBackgroundColor = theme.raised
        c.baseForegroundColor = theme.secondaryText
        c.cornerStyle = .medium
        c.contentInsets = .zero
        c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let b = UIButton(configuration: c)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: size).isActive = true
        b.heightAnchor.constraint(equalToConstant: size).isActive = true
        return b
    }

    static func setActive(_ button: UIButton, _ active: Bool, theme: InspectorTheme) {
        var c = button.configuration
        c?.baseForegroundColor = active ? theme.accent : theme.secondaryText
        c?.baseBackgroundColor = active ? theme.accent.withAlphaComponent(0.18) : theme.raised
        button.configuration = c
    }

    static func searchField(placeholder: String, theme: InspectorTheme) -> UISearchTextField {
        let f = UISearchTextField()
        f.translatesAutoresizingMaskIntoConstraints = false
        f.backgroundColor = theme.raised
        f.textColor = theme.text
        f.tintColor = theme.accent
        f.font = .systemFont(ofSize: 14)
        f.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: theme.secondaryText])
        f.autocapitalizationType = .none
        f.autocorrectionType = .no
        f.spellCheckingType = .no
        f.clearButtonMode = .whileEditing
        f.returnKeyType = .done
        f.leftView?.tintColor = theme.secondaryText
        f.heightAnchor.constraint(equalToConstant: 34).isActive = true
        f.addAction(UIAction { [weak f] _ in f?.resignFirstResponder() }, for: .editingDidEndOnExit)
        return f
    }

    static func separator(theme: InspectorTheme) -> UIView {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = theme.separator
        v.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        return v
    }

    static func emptyState(symbol: String, text: String, theme: InspectorTheme) -> UIStackView {
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = theme.secondaryText.withAlphaComponent(0.6)
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 30, weight: .light)
        icon.contentMode = .scaleAspectFit
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 15)
        label.textColor = theme.secondaryText.withAlphaComponent(0.8)
        label.textAlignment = .center
        label.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.isUserInteractionEnabled = false
        return stack
    }

    static func alert(_ title: String, _ message: String?, from vc: UIViewController) {
        let ac = UIAlertController(title: title, message: message, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "OK", style: .default))
        vc.present(ac, animated: true)
    }
}

// MARK: - Detail screens base (pushed onto the inspector's navigation stack)

@MainActor
class InspectorDetailViewController: UIViewController {
    let theme = InspectorTheme.current

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background
        overrideUserInterfaceStyle = .dark
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }
}

/// Generic monospaced text editor (outerHTML, storage values, cookie values).
/// `onSave` returns an error message, or nil on success (the editor then pops itself).
@MainActor
final class TextEditorViewController: InspectorDetailViewController {
    private let textView = UITextView()
    private let initialText: String
    private let onSave: (String) async -> String?

    init(title: String, text: String, onSave: @escaping (String) async -> String?) {
        self.initialText = text
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.backgroundColor = theme.background
        textView.textColor = theme.text
        textView.tintColor = theme.accent
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.text = initialText
        textView.autocapitalizationType = .none
        textView.autocorrectionType = .no
        textView.spellCheckingType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.keyboardDismissMode = .interactive
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Apply", style: .done, target: self, action: #selector(save))
    }

    @objc private func save() {
        view.endEditing(true)
        let text = textView.text ?? ""
        Task {
            if let error = await onSave(text) {
                InspectorUI.alert("Couldn't apply", error, from: self)
            } else {
                navigationController?.popViewController(animated: true)
            }
        }
    }
}
