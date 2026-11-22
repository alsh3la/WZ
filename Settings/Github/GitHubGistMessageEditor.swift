//
//  GitHubGistMessageEditor.swift
//  Grim
//
//  GitHub tool: UITextView-backed message editor for the Gist editor, with a keyboard toolbar
//  Bold button that wraps / unwraps the selection in **…** (SwiftUI's TextEditor can't expose
//  the selection). AppUpdateChecker renders the **bold** in the update sheet.
//

import SwiftUI
import UIKit

// MARK: - Message editor with Bold button

/// UITextView-backed editor: SwiftUI's TextEditor can't expose the selection, so this adds a
/// keyboard toolbar "Bold" button that wraps the selection in **…** (tap again to unwrap).
/// The update sheet in AppUpdateChecker renders **bold** from the stored message / notes.
struct GitHubGistMessageEditor: UIViewRepresentable {
    @Binding var text: String

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.font = .preferredFont(forTextStyle: .body)
        tv.backgroundColor = .clear
        tv.textColor = .white
        tv.tintColor = UIColor(red: 0.216, green: 0.478, blue: 0.918, alpha: 1)
        tv.keyboardAppearance = .dark
        tv.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        tv.textContainer.lineFragmentPadding = 0
        tv.autocapitalizationType = .sentences
        tv.alwaysBounceVertical = true

        let bar = UIToolbar()
        bar.sizeToFit()
        let bold = UIBarButtonItem(image: UIImage(systemName: "bold"), style: .plain,
                                   target: context.coordinator, action: #selector(Coordinator.boldTapped))
        let done = UIBarButtonItem(barButtonSystemItem: .done,
                                   target: context.coordinator, action: #selector(Coordinator.doneTapped))
        bar.items = [bold, UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil), done]
        tv.inputAccessoryView = bar

        context.coordinator.textView = tv
        tv.text = text
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.parent = self
        if tv.text != text { tv.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: GitHubGistMessageEditor
        weak var textView: UITextView?
        init(_ parent: GitHubGistMessageEditor) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) { parent.text = textView.text }

        @objc func doneTapped() { textView?.resignFirstResponder() }

        @objc func boldTapped() {
            guard let tv = textView else { return }
            let ns = tv.text as NSString
            let sel = tv.selectedRange
            let marker = "**"
            var newText: String
            var newSel: NSRange

            func slice(_ loc: Int, _ len: Int) -> String? {
                guard loc >= 0, loc + len <= ns.length else { return nil }
                return ns.substring(with: NSRange(location: loc, length: len))
            }

            if sel.length == 0 {
                // No selection: insert an empty pair and park the cursor inside it.
                newText = ns.replacingCharacters(in: sel, with: marker + marker)
                newSel = NSRange(location: sel.location + 2, length: 0)
            } else if slice(sel.location - 2, 2) == marker, slice(sel.location + sel.length, 2) == marker {
                // Selection already sits inside **…** → unwrap.
                let full = NSRange(location: sel.location - 2, length: sel.length + 4)
                newText = ns.replacingCharacters(in: full, with: ns.substring(with: sel))
                newSel = NSRange(location: sel.location - 2, length: sel.length)
            } else {
                let selected = ns.substring(with: sel)
                newText = ns.replacingCharacters(in: sel, with: marker + selected + marker)
                newSel = NSRange(location: sel.location + 2, length: sel.length)
            }

            tv.text = newText
            tv.selectedRange = newSel
            parent.text = newText
        }
    }
}
