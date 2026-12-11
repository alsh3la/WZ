//
//  OutlineNode.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  ResponsePickerViewController.swift
//  Addon Playground — Stage 3 (reconstructed picker)
//
//  Tap-to-pick on a recorded response:
//    JSON     expandable tree → `.json(route, isContainer)`
//    DOM      expandable element tree → `.dom(element, scope)`
//    Scripts  JSON found inside <script> blocks → `.scriptJSON(scope, pattern, route, isContainer)`
//    Regex    pattern + group → `.regex(pattern, group)`
//
//  Assumes `JSONPathBuilder.Route` has `.key(String)` and `.index(Int)`.
//

import UIKit
import SwiftSoup

// MARK: - Outline model

private final class OutlineNode {
    let title: String
    let subtitle: String?
    let pick: ResponsePickerViewController.Pick
    private let makeChildren: (() -> [OutlineNode])?
    private var cached: [OutlineNode]?
    var expanded = false

    init(title: String, subtitle: String?, pick: ResponsePickerViewController.Pick,
         children: (() -> [OutlineNode])?) {
        self.title = title; self.subtitle = subtitle; self.pick = pick; self.makeChildren = children
    }

    var hasChildren: Bool { makeChildren != nil }

    var children: [OutlineNode] {
        if let cached { return cached }
        let built = makeChildren?() ?? []
        cached = built
        return built
    }
}

private enum OutlineBuilder {
    typealias Wrap = ([JSONPathBuilder.Route], Bool) -> ResponsePickerViewController.Pick
    private static let maxArray = 200
    private static let skippedTags: Set<String> = ["script", "style", "noscript", "link", "meta", "head"]

    static func json(key: String, value: Any, route: [JSONPathBuilder.Route], wrap: @escaping Wrap) -> OutlineNode {
        let dict = value as? [String: Any]
        let array = value as? [Any]
        let isContainer = dict != nil || array != nil

        let subtitle: String
        if let dict { subtitle = "{\(dict.count)}" }
        else if let array { subtitle = "[\(array.count)]" }
        else { subtitle = JSONValue.string(value).map { String($0.prefix(80)) } ?? "null" }

        var children: (() -> [OutlineNode])?
        if let dict, !dict.isEmpty {
            children = {
                dict.keys.sorted().compactMap { k in
                    dict[k].map { json(key: k, value: $0, route: route + [.key(k)], wrap: wrap) }
                }
            }
        } else if let array, !array.isEmpty {
            children = {
                array.prefix(maxArray).enumerated().map { i, v in
                    json(key: "[\(i)]", value: v, route: route + [.index(i)], wrap: wrap)
                }
            }
        }
        return OutlineNode(title: key, subtitle: subtitle, pick: wrap(route, isContainer), children: children)
    }

    static func dom(_ el: Element, scope: Element?) -> OutlineNode {
        var title = el.tagName()
        let id = el.id()
        if !id.isEmpty { title += "#\(id)" }
        for c in ((try? el.attr("class")) ?? "").split(whereSeparator: { $0.isWhitespace }).prefix(3) { title += ".\(c)" }

        var parts: [String] = []
        let own = el.ownText().trimmingCharacters(in: .whitespacesAndNewlines)
        if !own.isEmpty { parts.append(String(own.prefix(70))) }
        for a in ["href", "src", "data-src", "content"] {
            if let v = try? el.attr(a), !v.isEmpty { parts.append("@\(a)=\(v.prefix(60))"); break }
        }

        let kids = el.children().array().filter { !skippedTags.contains($0.tagName().lowercased()) }
        return OutlineNode(title: title, subtitle: parts.isEmpty ? nil : parts.joined(separator: "  "),
                           pick: .dom(el, scope: scope),
                           children: kids.isEmpty ? nil : { kids.map { dom($0, scope: scope) } })
    }
}

// MARK: - Picker

@MainActor
final class ResponsePickerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    enum Pick {
        case json(route: [JSONPathBuilder.Route], isContainer: Bool)
        case scriptJSON(scope: String?, pattern: String?, route: [JSONPathBuilder.Route], isContainer: Bool)
        case regex(pattern: String, group: Int?)
        case dom(Element, scope: Element?)
    }

    private enum Mode {
        case json, dom, scripts, regex
        var title: String {
            switch self {
            case .json: return "JSON"
            case .dom: return "DOM"
            case .scripts: return "Scripts"
            case .regex: return "Regex"
            }
        }
    }

    private let theme = InspectorTheme.current
    private let purposeText: String
    private let source: RecipeEditorModel.PickerSource
    private let itemRoot: ExtractionNode?
    private let onPick: (Pick) -> Void

    private let modes: [Mode]
    private var mode: Mode
    private var useRendered = false
    private var roots: [OutlineNode] = []
    private var visible: [(node: OutlineNode, depth: Int)] = []

    private let table = UITableView(frame: .zero, style: .plain)
    private let regexPanel = UIStackView()
    private let patternField = UITextField()
    private let groupField = UITextField()
    private let regexResult = UILabel()
    private var segmented: UISegmentedControl?

    init(title: String, purpose: String, source: RecipeEditorModel.PickerSource,
         itemRoot: ExtractionNode?, onPick: @escaping (Pick) -> Void) {
        self.purposeText = purpose
        self.source = source
        self.itemRoot = itemRoot
        self.onPick = onPick

        var available: [Mode]
        if let itemRoot {
            switch itemRoot {
            case .json:     available = [.json]
            case .element:  available = [.dom]
            case .response: available = source.isJSON ? [.json, .regex] : [.dom, .scripts, .regex]
            }
        } else {
            available = source.isJSON ? [.json, .regex] : [.dom, .scripts, .regex]
        }
        self.modes = available
        self.mode = available[0]
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background

        let hint = UILabel()
        hint.text = purposeText
        hint.numberOfLines = 0
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.textColor = theme.secondaryText

        var headerViews: [UIView] = [hint]
        if modes.count > 1 {
            let seg = UISegmentedControl(items: modes.map(\.title))
            seg.selectedSegmentIndex = 0
            seg.addAction(UIAction { [weak self] _ in self?.modeChanged() }, for: .valueChanged)
            segmented = seg
            headerViews.append(seg)
        }
        let header = UIStackView(arrangedSubviews: headerViews)
        header.axis = .vertical
        header.spacing = 8
        header.isLayoutMarginsRelativeArrangement = true
        header.layoutMargins = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = theme.background
        table.separatorColor = theme.separator.withAlphaComponent(0.5)
        table.translatesAutoresizingMaskIntoConstraints = false

        setUpRegexPanel()
        regexPanel.translatesAutoresizingMaskIntoConstraints = false

        let container = UIView()
        container.addSubview(table)
        container.addSubview(regexPanel)
        container.setContentHuggingPriority(UILayoutPriority(1), for: .vertical)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: container.topAnchor),
            table.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            regexPanel.topAnchor.constraint(equalTo: container.topAnchor),
            regexPanel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            regexPanel.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])

        let root = UIStackView(arrangedSubviews: [header, container])
        root.axis = .vertical
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        if itemRoot == nil, source.rendered != nil, !source.isJSON {
            updateRenderedButton()
        }
        rebuild()
    }

    private func updateRenderedButton() {
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: useRendered ? "Source" : "Rendered", image: nil,
                                                            primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.useRendered.toggle()
            self.updateRenderedButton()
            self.rebuild()
        }, menu: nil)
    }

    private func modeChanged() {
        guard let seg = segmented, modes.indices.contains(seg.selectedSegmentIndex) else { return }
        mode = modes[seg.selectedSegmentIndex]
        rebuild()
    }

    // MARK: Building the outline

    private func html() -> Document? {
        let text = useRendered ? (source.rendered ?? source.body) : source.body
        return try? SwiftSoup.parse(text, source.url.absoluteString)
    }

    private func rebuild() {
        regexPanel.isHidden = mode != .regex
        table.isHidden = mode == .regex
        roots = []

        switch mode {
        case .json:
            let value: Any?
            if let itemRoot, case .json(let any, _) = itemRoot { value = any } else { value = JSONParse.parse(source.body) }
            if let value {
                let node = OutlineBuilder.json(key: "root", value: value, route: []) { .json(route: $0, isContainer: $1) }
                node.expanded = true
                roots = [node]
            }

        case .dom:
            if let itemRoot, case .element(let el, _) = itemRoot {
                let node = OutlineBuilder.dom(el, scope: el)
                node.expanded = true
                roots = [node]
            } else if let doc = html() {
                let top: Element = doc.body() ?? doc
                let node = OutlineBuilder.dom(top, scope: nil)
                node.expanded = true
                roots = [node]
            }

        case .scripts:
            if let doc = html() { roots = scriptNodes(in: doc) }

        case .regex:
            updateRegexResult()
        }

        flatten()
        let empty = UILabel()
        empty.text = "Nothing to pick in this view."
        empty.textAlignment = .center
        empty.textColor = theme.secondaryText
        table.backgroundView = (roots.isEmpty && mode != .regex) ? empty : nil
    }

    private func scriptNodes(in doc: Document) -> [OutlineNode] {
        guard let scripts = try? doc.select("script").array() else { return [] }
        var out: [OutlineNode] = []
        for script in scripts {
            var text = (try? script.data()) ?? ""
            if text.isEmpty { text = (try? script.html()) ?? "" }
            guard let (root, pattern) = Self.jsonRoot(inScript: text) else { continue }

            let scope: String
            let id = script.id()
            if !id.isEmpty { scope = "script#\(id)" }
            else if let type = try? script.attr("type"), !type.isEmpty, type.contains("json") { scope = "script[type=\"\(type)\"]" }
            else { scope = "script" }

            let label = scope + (pattern == nil ? "" : "  (embedded JSON)")
            let wrap: OutlineBuilder.Wrap = { route, isContainer in
                .scriptJSON(scope: scope, pattern: pattern, route: route, isContainer: isContainer)
            }
            let node = OutlineBuilder.json(key: label, value: root, route: [], wrap: wrap)
            out.append(node)
        }
        return out
    }

    /// The script is JSON itself (pattern nil), or has JSON after some prefix (pattern isolates it).
    private static func jsonRoot(inScript text: String) -> (Any, String?)? {
        if let obj = JSONParse.parse(text) { return (obj, nil) }
        guard let start = text.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return nil }
        let prefix = String(text[..<start]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty else { return nil }
        let tail = String(prefix.suffix(40))
        let body = text[start] == "{" ? "(\\{.*\\})" : "(\\[.*\\])"
        let pattern = NSRegularExpression.escapedPattern(for: tail) + "\\s*" + body
        guard let isolated = try? Rx.matches(pattern, in: text, group: 1, options: [.dotMatchesLineSeparators]).first,
              let obj = JSONParse.parse(isolated) else { return nil }
        return (obj, pattern)
    }

    private func flatten() {
        visible = []
        func walk(_ node: OutlineNode, _ depth: Int) {
            visible.append((node, depth))
            if node.expanded { for child in node.children { walk(child, depth + 1) } }
        }
        for node in roots { walk(node, 0) }
        table.reloadData()
    }

    // MARK: Table

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { visible.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let (node, depth) = visible[indexPath.row]
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = theme.background

        var c = UIListContentConfiguration.subtitleCell()
        c.text = node.title
        c.secondaryText = node.subtitle
        c.textProperties.color = theme.text
        c.textProperties.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        c.secondaryTextProperties.color = theme.secondaryText
        c.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        c.secondaryTextProperties.numberOfLines = 2
        c.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 12 + CGFloat(depth) * 14, bottom: 6, trailing: 12)
        if node.hasChildren {
            c.image = UIImage(systemName: node.expanded ? "chevron.down" : "chevron.right")
            c.imageProperties.tintColor = theme.secondaryText
            c.imageProperties.maximumSize = CGSize(width: 12, height: 12)
        }
        cell.contentConfiguration = c

        if node.hasChildren {
            var config = UIButton.Configuration.plain()
            config.title = "Pick"
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.finish(node.pick) })
            button.tintColor = theme.accent
            button.sizeToFit()
            cell.accessoryView = button
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let node = visible[indexPath.row].node
        if node.hasChildren {
            node.expanded.toggle()
            flatten()
        } else {
            finish(node.pick)
        }
    }

    private func finish(_ pick: Pick) { onPick(pick) }

    // MARK: Regex

    private func setUpRegexPanel() {
        regexPanel.axis = .vertical
        regexPanel.spacing = 10
        regexPanel.isLayoutMarginsRelativeArrangement = true
        regexPanel.layoutMargins = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)

        for (field, placeholder) in [(patternField, "Pattern, e.g. \"id\":\\s*\"(\\w+)\""), (groupField, "Capture group (empty = default)")] {
            field.placeholder = placeholder
            field.borderStyle = .roundedRect
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            field.addAction(UIAction { [weak self] _ in self?.updateRegexResult() }, for: .editingChanged)
        }
        groupField.keyboardType = .numberPad

        regexResult.numberOfLines = 0
        regexResult.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        regexResult.textColor = theme.secondaryText

        var config = UIButton.Configuration.filled()
        config.title = "Use this pattern"
        let use = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            guard let self, let pattern = self.patternField.text, !pattern.isEmpty else { return }
            self.finish(.regex(pattern: pattern, group: Int(self.groupField.text ?? "")))
        })

        [patternField, groupField, regexResult, use].forEach { regexPanel.addArrangedSubview($0) }
    }

    private func updateRegexResult() {
        guard let pattern = patternField.text, !pattern.isEmpty else { regexResult.text = "Type a pattern to test it on the response."; return }
        do {
            let matches = try Rx.matches(pattern, in: source.body, group: Int(groupField.text ?? ""))
            regexResult.text = "\(matches.count) match(es)" + (matches.first.map { "\nfirst: \($0.prefix(120))" } ?? "")
        } catch {
            regexResult.text = (error as? LocalizedError)?.errorDescription ?? "Invalid pattern"
        }
    }
}