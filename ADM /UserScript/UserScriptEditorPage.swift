//
//  UserScriptEditorPage.swift
//  Grim
//
//  Create / edit one script: name, run-at timing, monospaced code editor.
//

import SwiftUI
import UIKit

struct UserScriptEditorPage: View {
    let scriptID: UUID?

    @Environment(\.dismiss) private var dismiss
    private let manager = UserScriptManager.shared
    @State private var name = ""
    @State private var code = ""
    @State private var runAtStart = false
    @State private var attempted = false
    @State private var confirmDelete = false
    @State private var loaded = false

    private var lineCount: Int {
        code.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    var body: some View {
        BSScreen(
            eyebrow: "USER SCRIPTS · EDITOR",
            title: scriptID == nil ? "New Script" : "Edit Script",
            onBack: { dismiss() },
            trailing: {
                Button("Save") { save() }
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(BS.link)
            },
            content: {
                nameSection
                timingSection
                headerSection
                codeSection
                if scriptID != nil { deleteSection }
            }
        )
        .onAppear(perform: loadIfNeeded)
        .confirmationDialog("Delete this script?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Script", role: .destructive) {
                if let id = scriptID { manager.delete(id: id) }
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Sections

    private var nameSection: some View {
        BSSection(title: "Name", footer: attempted && trimmedName.isEmpty ? "Enter a name." : nil) {
            TextField("", text: $name, prompt: Text("Script name").foregroundColor(BS.tertiary))
                .font(.system(size: 17))
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
        }
    }

    private var timingSection: some View {
        BSSection(title: "Run At", footer: "Document Start runs before the page builds; Document End runs after it loads.") {
            Picker("", selection: $runAtStart) {
                Text("Document Start").tag(true)
                Text("Document End").tag(false)
            }
            .pickerStyle(.segmented)
            .padding(12)
        }
    }

    /// What the `==UserScript==` header says, with one tap to take its name and run-at.
    @ViewBuilder private var headerSection: some View {
        if GreasyForkDetector.looksLikeUserScript(code) {
            let meta = GreasyForkScriptMetadata.parse(from: code, fallbackName: trimmedName)
            let headerStart = meta.runAt?.lowercased() == "document-start"
            let differs = (meta.name != trimmedName && !meta.name.isEmpty) || (meta.runAt != nil && headerStart != runAtStart)
            BSSection(title: "Header",
                      footer: UserScriptGM.needsSandbox(meta, code: code)
                        ? "Uses the GM API: runs in its own sandbox with storage, menu commands and cross-site requests."
                        : "@grant none: runs in the page itself.") {
                UserScriptPreviewCard(metadata: meta)
                if differs {
                    BSDivider()
                    BSActionRow(title: "Use Header Name & Run At") {
                        if !meta.name.isEmpty { name = meta.name }
                        if meta.runAt != nil { runAtStart = headerStart }
                    }
                }
            }
        }
    }

    private var codeSection: some View {
        BSSection(
            title: "Code",
            footer: attempted && code.isEmpty ? "Enter some code." : "\(lineCount) line\(lineCount == 1 ? "" : "s")"
        ) {
            CodeTextView(text: $code)
                .frame(height: 360)
        }
    }

    private var deleteSection: some View {
        BSSection(title: "Manage") {
            BSActionRow(title: "Delete Script", color: BS.red) { confirmDelete = true }
        }
    }

    // MARK: Actions

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let id = scriptID, let script = manager.script(id: id) else { return }
        name = script.name
        code = script.code
        runAtStart = script.injectionTime == .atDocumentStart
    }

    private func save() {
        // No name typed: take @name from the header.
        if trimmedName.isEmpty, GreasyForkDetector.looksLikeUserScript(code) {
            let headerName = GreasyForkScriptMetadata.parse(from: code, fallbackName: "").name
            if !headerName.isEmpty { name = headerName }
        }
        guard !trimmedName.isEmpty, !code.isEmpty else {
            attempted = true
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }
        if let id = scriptID, var script = manager.script(id: id) {
            script.name = trimmedName
            script.code = code
            script.injectionTime = runAtStart ? .atDocumentStart : .atDocumentEnd
            manager.update(script)
        } else {
            manager.add(name: trimmedName, code: code, atStart: runAtStart)
        }
        dismiss()
    }
}

/// UITextView wrapper: SwiftUI's TextEditor can't turn off smart quotes/dashes,
/// which silently corrupt JavaScript.
struct CodeTextView: UIViewRepresentable {
    @Binding var text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textColor = .white
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.keyboardDismissMode = .interactive
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, UITextViewDelegate {
        private var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func textViewDidChange(_ textView: UITextView) { text.wrappedValue = textView.text }
    }
}

#Preview {
    NavigationStack { UserScriptEditorPage(scriptID: nil) }
        .preferredColorScheme(.dark)
}
