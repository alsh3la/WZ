//
//  ClipboardDetailSheetViewController.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  ClipDetailSheet.swift
//  Grim
//
//  Tap a note → this sheet: the full text in a selectable box that grows with the
//  text (scrolls past ~half the screen). Long-press to select; Copy copies it all.
//

import UIKit

final class ClipboardDetailSheetViewController: RSCodSheetViewController, UIGestureRecognizerDelegate {

    private let entry: ClipEntry
    private let onCopy: () -> Void
    private let onEdit: () -> Void

    private let textView = UITextView()
    private var textHeight: NSLayoutConstraint!

    init(entry: ClipEntry, onCopy: @escaping () -> Void, onEdit: @escaping () -> Void) {
        self.entry = entry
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

        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = CODDS.bgInput
        textView.textColor = CODDS.textPrimary
        textView.font = .systemFont(ofSize: 15)
        textView.tintColor = CODDS.accent
        textView.layer.cornerRadius = 10
        textView.layer.borderWidth = 1
        textView.layer.borderColor = CODDS.border.cgColor
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        textView.text = entry.text.isEmpty ? entry.title : entry.text
        textView.translatesAutoresizingMaskIntoConstraints = false
        textHeight = textView.heightAnchor.constraint(equalToConstant: 80)
        textHeight.isActive = true
        contentStack.addArrangedSubview(hPadded(textView))
        contentStack.addArrangedSubview(padding(16))

        let edit = makeCancelButton(target: self, action: #selector(editTapped))
        edit.setTitle("Edit", for: .normal)
        let copy = makePrimaryButton(title: "Copy All", target: self, action: #selector(copyTapped))
        let row = UIStackView(arrangedSubviews: [edit, copy])
        row.axis = .horizontal
        row.spacing = 10
        row.distribution = .fillEqually
        contentStack.addArrangedSubview(hPadded(row))
        contentStack.addArrangedSubview(padding(8))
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