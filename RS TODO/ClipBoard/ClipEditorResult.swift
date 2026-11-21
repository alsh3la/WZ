//
//  ClipEditorResult.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  ClipboardEditorSheet.swift
//  Grim
//
//  "New Note" / "Edit Note" bottom sheet for the Cloud Clipboard.
//  • Stays open while saving ("Saving…") and shows the server's error in place, so nothing
//    you typed is lost if the network drops.
//  • Dim-tap / drag-down / Cancel ask before discarding unsaved text.
//

import UIKit

struct ClipEditorResult {
    var title:    String
    var text:     String
    var folderId: String      // "" = MAIN
    var pinned:   Bool
}

final class ClipboardEditorSheetViewController: RSCodSheetViewController,
    UITextFieldDelegate, UITextViewDelegate {

    private let editingEntry: ClipEntry?
    private let folders: [ClipFolder]
    private let save: @MainActor (ClipEditorResult) async -> String?     // error text, or nil on success

    private var selectedFolderId: String

    private var titleField: UITextField!
    private let textView = UITextView()
    private let placeholder = UILabel()
    private let pinSwitch = UISwitch()
    private let errorLabel = UILabel()
    private let chipScroll = UIScrollView()
    private let chipStack = UIStackView()
    private var saveButton: UIButton!

    private var textHeight: NSLayoutConstraint!
    private var isSaving = false
    private var allowClose = false

    init(editing: ClipEntry?,
         folders: [ClipFolder],
         defaultFolderId: String,
         save: @escaping @MainActor (ClipEditorResult) async -> String?) {
        self.editingEntry = editing
        self.folders = folders
        self.selectedFolderId = folders.contains(where: { $0.id == defaultFolderId }) ? defaultFolderId : ""
        self.save = save
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        build()
    }

    // MARK: Build

    private func build() {
        contentStack.addArrangedSubview(makeHeader(title: editingEntry == nil ? "New Note" : "Edit Note"))
        contentStack.addArrangedSubview(padding(12))

        // Title
        titleField = makeInput(placeholder: "Title (optional)", text: editingEntry?.title ?? "")
        titleField.autocapitalizationType = .sentences
        titleField.returnKeyType = .next
        titleField.delegate = self
        let titleBlock = UIStackView(arrangedSubviews: [makeFieldLabel("Title"), titleField])
        titleBlock.axis = .vertical
        titleBlock.spacing = 6
        contentStack.addArrangedSubview(hPadded(titleBlock))
        contentStack.addArrangedSubview(padding(10))

        // Note text
        textView.backgroundColor = ClipTheme.input
        textView.textColor = ClipTheme.textPrimary
        textView.font = .systemFont(ofSize: 15)
        textView.tintColor = ClipTheme.accent
        textView.keyboardAppearance = .dark
        textView.indicatorStyle = .white
        textView.layer.cornerRadius = 10
        textView.layer.borderWidth = 1
        textView.layer.borderColor = ClipTheme.border.cgColor
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        textView.autocapitalizationType = .none
        textView.text = editingEntry?.text ?? ""
        textView.delegate = self
        textView.translatesAutoresizingMaskIntoConstraints = false
        textHeight = textView.heightAnchor.constraint(equalToConstant: 120)
        textHeight.isActive = true

        placeholder.text = "Note text…"
        placeholder.font = .systemFont(ofSize: 15)
        placeholder.textColor = ClipTheme.textMuted
        placeholder.isHidden = !textView.text.isEmpty
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        textView.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.topAnchor.constraint(equalTo: textView.topAnchor, constant: 12),
            placeholder.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 15),
        ])

        let textBlock = UIStackView(arrangedSubviews: [makeFieldLabel("Note"), textView])
        textBlock.axis = .vertical
        textBlock.spacing = 6
        contentStack.addArrangedSubview(hPadded(textBlock))

        // Folder chips (only if there are folders)
        if !folders.isEmpty {
            contentStack.addArrangedSubview(padding(10))
            let label = makeFieldLabel("Folder")
            contentStack.addArrangedSubview(hPadded(label))
            contentStack.addArrangedSubview(padding(6))
            buildChips()
        }

        // Pin
        contentStack.addArrangedSubview(padding(10))
        let pinLabel = UILabel()
        pinLabel.text = "Pin to top"
        pinLabel.font = .systemFont(ofSize: 15, weight: .medium)
        pinLabel.textColor = ClipTheme.textPrimary
        pinSwitch.isOn = editingEntry?.pinned ?? false
        pinSwitch.onTintColor = ClipTheme.success
        let pinRow = UIStackView(arrangedSubviews: [pinLabel, UIView(), pinSwitch])
        pinRow.axis = .horizontal
        pinRow.alignment = .center
        contentStack.addArrangedSubview(hPadded(pinRow))

        // Error
        errorLabel.font = .systemFont(ofSize: 13)
        errorLabel.textColor = ClipTheme.danger
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        contentStack.addArrangedSubview(padding(8))
        contentStack.addArrangedSubview(hPadded(errorLabel))
        contentStack.addArrangedSubview(padding(12))

        // Buttons
        saveButton = makePrimaryButton(title: editingEntry == nil ? "Save" : "Update",
                                       target: self, action: #selector(saveTapped))
        let cancelButton = makeCancelButton(target: self, action: #selector(cancelTapped))
        let row = UIStackView(arrangedSubviews: [cancelButton, saveButton])
        row.axis = .horizontal
        row.spacing = 10
        row.distribution = .fillEqually
        contentStack.addArrangedSubview(hPadded(row))
        contentStack.addArrangedSubview(padding(8))

        // Dark, flat, no pink: theme the shared sheet, then the controls it built.
        ClipTheme.styleSheet(self)
        ClipTheme.styleInput(titleField)
        ClipTheme.stylePrimary(saveButton, title: editingEntry == nil ? "Save" : "Update")
        ClipTheme.styleSecondary(cancelButton)
    }

    private func buildChips() {
        chipScroll.showsHorizontalScrollIndicator = false
        chipScroll.translatesAutoresizingMaskIntoConstraints = false
        chipScroll.heightAnchor.constraint(equalToConstant: 34).isActive = true
        chipStack.axis = .horizontal
        chipStack.spacing = 8
        chipStack.translatesAutoresizingMaskIntoConstraints = false
        chipScroll.addSubview(chipStack)
        NSLayoutConstraint.activate([
            chipStack.topAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.topAnchor),
            chipStack.bottomAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.bottomAnchor),
            chipStack.leadingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.leadingAnchor, constant: 20),
            chipStack.trailingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.trailingAnchor, constant: -20),
            chipStack.heightAnchor.constraint(equalTo: chipScroll.frameLayoutGuide.heightAnchor),
        ])
        contentStack.addArrangedSubview(chipScroll)
        refreshChips()
    }

    private func refreshChips() {
        chipStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        chipStack.addArrangedSubview(makeChip("Main", id: ""))
        for f in folders { chipStack.addArrangedSubview(makeChip(f.name.isEmpty ? "Folder" : f.name, id: f.id)) }
    }

    private func makeChip(_ title: String, id: String) -> UIButton {
        let selected = selectedFolderId == id
        var cfg = UIButton.Configuration.plain()
        cfg.title = title
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
        cfg.baseForegroundColor = selected ? ClipTheme.onAccent : ClipTheme.textSecond
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 13, weight: .medium)
            return a
        }
        let b = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.selectedFolderId = id
            self?.refreshChips()
        })
        b.layer.cornerRadius = 10
        b.layer.borderWidth = 1
        b.backgroundColor = selected ? ClipTheme.accent : ClipTheme.input
        b.layer.borderColor = (selected ? ClipTheme.accent : ClipTheme.border).cgColor
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 32).isActive = true
        return b
    }

    // MARK: Actions

    private var currentResult: ClipEditorResult {
        ClipEditorResult(title: titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                         text: textView.text.trimmingCharacters(in: .whitespacesAndNewlines),
                         folderId: selectedFolderId,
                         pinned: pinSwitch.isOn)
    }

    private var isDirty: Bool {
        let r = currentResult
        if let e = editingEntry {
            return r.title != e.title.trimmingCharacters(in: .whitespacesAndNewlines)
                || r.text != e.text.trimmingCharacters(in: .whitespacesAndNewlines)
                || r.folderId != e.folderId
                || r.pinned != e.pinned
        }
        return !r.title.isEmpty || !r.text.isEmpty
    }

    private func setError(_ text: String?) {
        errorLabel.text = text
        errorLabel.isHidden = (text == nil)
    }

    @objc private func cancelTapped() { animateOut() }

    @objc private func saveTapped() {
        guard !isSaving else { return }
        let result = currentResult
        guard !result.title.isEmpty || !result.text.isEmpty else {
            setError("Add a title or some text.")
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            return
        }

        setError(nil)
        isSaving = true
        view.endEditing(true)
        ClipTheme.setTitle("Saving…", on: saveButton)
        saveButton.isEnabled = false

        Task { @MainActor [self] in
            let error = await save(result)
            isSaving = false
            if let error {
                setError(error)
                ClipTheme.setTitle(editingEntry == nil ? "Save" : "Update", on: saveButton)
                saveButton.isEnabled = true
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                allowClose = true
                animateOut()
            }
        }
    }

    // Every dismissal path (Cancel, dim tap, drag-down) goes through animateOut.
    override func animateOut(completion: (() -> Void)? = nil) {
        if !allowClose && !isSaving && isDirty {
            view.endEditing(true)
            animateIn()               // snap the card back if it was dragged down
            confirmDiscard()
            return
        }
        super.animateOut(completion: completion)
    }

    private func confirmDiscard() {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: "Discard changes?", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Keep Editing", style: .cancel))
        alert.addAction(UIAlertAction(title: "Discard", style: .destructive) { [weak self] _ in
            self?.allowClose = true
            self?.animateOut()
        })
        ClipTheme.styleAlert(alert)
        present(alert, animated: true)
    }

    // MARK: Delegates

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textView.becomeFirstResponder()
        return false
    }

    // The note box grows with long text (120 → ~28% of the screen), then scrolls.
    private func updateTextHeight() {
        let width = textView.bounds.width
        guard width > 0 else { return }
        let fit = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let target = min(max(fit, 120), max(120, view.bounds.height * 0.28))
        guard abs(textHeight.constant - target) > 1 else { return }
        textHeight.constant = target
        UIView.animate(withDuration: 0.15) { self.view.layoutIfNeeded() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateTextHeight()
    }

    func textViewDidChange(_ textView: UITextView) {
        updateTextHeight()
        placeholder.isHidden = !textView.text.isEmpty
        if errorLabel.isHidden == false { setError(nil) }
    }
}
