//
//  ClipboardDetailSheetViewController.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//
//  Tap a note → this sheet: the full text in a selectable box that grows with the
//  text (scrolls past ~half the screen). Long-press to select; Copy copies it all.
//  • Code / JSON / tokens / one-time codes are shown in a monospaced font.
//  • Links and phone numbers inside normal text are tappable.
//  • A note that IS a link / email / phone number gets a one-tap action; JSON gets Format.
//

import UIKit

final class ClipboardDetailSheetViewController: RSCodSheetViewController, UIGestureRecognizerDelegate {

    private let entry: ClipEntry
    private let insight: ClipInsight
    private let onCopy: () -> Void
    private let onEdit: () -> Void

    private let textView = UITextView()
    private var textHeight: NSLayoutConstraint!
    private var showingFormatted = false
    private var formatButton: UIButton?

    init(entry: ClipEntry, onCopy: @escaping () -> Void, onEdit: @escaping () -> Void) {
        self.entry = entry
        self.insight = ClipContentAnalyzer.insight(for: entry)
        self.onCopy = onCopy
        self.onEdit = onEdit
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        build()
        // Let the text box scroll without the card's drag-to-dismiss grabbing the touch.
        for g in card.gestureRecognizers ?? [] where g is UIPanGestureRecognizer { g.delegate = self }
    }

    private func build() {
        let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        contentStack.addArrangedSubview(makeHeader(title: "Note",
                                                   subtitle: title.isEmpty ? nil : String(title.prefix(60))))
        contentStack.addArrangedSubview(padding(12))

        if let meta = makeMetaRow() {
            contentStack.addArrangedSubview(hPadded(meta))
            contentStack.addArrangedSubview(padding(10))
        }

        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = ClipTheme.input
        textView.textColor = ClipTheme.textPrimary
        textView.font = insight.isMonospaced
            ? .monospacedSystemFont(ofSize: 13.5, weight: .regular)
            : .systemFont(ofSize: 15)
        textView.tintColor = ClipTheme.accent
        textView.dataDetectorTypes = insight.isMonospaced ? [] : [.link, .phoneNumber]
        textView.linkTextAttributes = [.foregroundColor: ClipTheme.link]
        textView.indicatorStyle = .white
        textView.layer.cornerRadius = 10
        textView.layer.borderWidth = 1
        textView.layer.borderColor = ClipTheme.border.cgColor
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        textView.text = entry.copyText
        textView.translatesAutoresizingMaskIntoConstraints = false
        textHeight = textView.heightAnchor.constraint(equalToConstant: 80)
        textHeight.isActive = true
        contentStack.addArrangedSubview(hPadded(textView))
        contentStack.addArrangedSubview(padding(16))

        let edit = makeCancelButton(target: self, action: #selector(editTapped))
        let copy = makePrimaryButton(title: "Copy All", target: self, action: #selector(copyTapped))
        let row = UIStackView(arrangedSubviews: [edit, copy])
        row.axis = .horizontal
        row.spacing = 10
        row.distribution = .fillEqually
        contentStack.addArrangedSubview(hPadded(row))
        contentStack.addArrangedSubview(padding(8))

        // Dark, flat, no pink: theme the shared sheet, then the buttons it built.
        ClipTheme.styleSheet(self)
        ClipTheme.styleSecondary(edit, title: "Edit")
        ClipTheme.stylePrimary(copy, title: "Copy All")
    }

    // MARK: Meta row (kind badge + one contextual action)

    private func makeMetaRow() -> UIView? {
        guard insight.kind != .text else { return nil }
        let row = UIStackView(arrangedSubviews: [makeBadge(), UIView()])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8

        if insight.kind == .json, prettyJSON() != nil {
            let b = makeInlineButton(title: "Format", symbol: "text.alignleft") { [weak self] in self?.toggleFormat() }
            formatButton = b
            row.addArrangedSubview(b)
        } else if let url = insight.url, let title = insight.actionTitle {
            row.addArrangedSubview(makeInlineButton(title: title, symbol: insight.actionSymbol) {
                UIApplication.shared.open(url)
            })
        }
        return row
    }

    private func makeBadge() -> UIView {
        let icon = UIImageView(image: UIImage(systemName: insight.badgeSymbol ?? "doc.text",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
        icon.tintColor = ClipTheme.textPrimary
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let label = UILabel()
        label.text = insight.detail ?? insight.badgeTitle
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = ClipTheme.textPrimary

        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false

        let pill = UIView()
        pill.backgroundColor = ClipTheme.accentFill
        pill.layer.cornerRadius = 12
        pill.layer.borderWidth = 1
        pill.layer.borderColor = ClipTheme.border.cgColor
        pill.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: pill.topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -5),
            stack.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
        ])
        return pill
    }

    private func makeInlineButton(title: String, symbol: String?, action: @escaping () -> Void) -> UIButton {
        var cfg = UIButton.Configuration.plain()
        cfg.title = title
        if let symbol { cfg.image = UIImage(systemName: symbol) }
        cfg.imagePadding = 5
        cfg.baseForegroundColor = ClipTheme.accent
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        cfg.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 13, weight: .semibold)
            return a
        }
        return UIButton(configuration: cfg, primaryAction: UIAction { _ in action() })
    }

    // MARK: JSON formatting (display only — Copy All still copies the original text)

    private func prettyJSON() -> String? {
        guard let data = entry.copyText.data(using: .utf8),
              let obj  = try? JSONSerialization.jsonObject(with: data),
              let out  = try? JSONSerialization.data(withJSONObject: obj,
                                                     options: [.prettyPrinted, .withoutEscapingSlashes]),
              let text = String(data: out, encoding: .utf8) else { return nil }
        return text
    }

    private func toggleFormat() {
        showingFormatted.toggle()
        textView.text = showingFormatted ? (prettyJSON() ?? entry.copyText) : entry.copyText
        textView.setContentOffset(.zero, animated: false)
        formatButton?.configuration?.title = showingFormatted ? "Compact" : "Format"
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    // Grow with the text up to ~half the screen, then scroll.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = textView.bounds.width
        guard width > 0 else { return }
        let fit = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let target = min(max(fit, 80), view.bounds.height * 0.5)
        if abs(textHeight.constant - target) > 1 {
            textHeight.constant = target
            view.layoutIfNeeded()
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer is UIPanGestureRecognizer else { return true }
        let scrollable = textView.contentSize.height > textView.bounds.height + 1
        return !(scrollable && textView.bounds.contains(gestureRecognizer.location(in: textView)))
    }

    @objc private func copyTapped() {
        let copy = onCopy
        animateOut { copy() }
    }

    @objc private func editTapped() {
        let edit = onEdit
        animateOut { edit() }
    }
}
