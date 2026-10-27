//
//  GeminiLyricsEditorTarget.swift
//  Grim
//
//  Created by rs on 26/10/2026.
//


//
//  GeminiLyricsEditor.swift
//  Gemini engine — opens a .lrc file in the Pro Editor (LRCEditorViewController) from the chat.
//
//  Done closes it; Save writes the edited text back to the same file.
//

import SwiftUI
import UIKit

struct GeminiLyricsEditorTarget: Identifiable {
    let url: URL
    var id: URL { url }
}

struct GeminiLyricsEditor: UIViewControllerRepresentable {
    let url: URL
    let onDone: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let editor = LRCEditorViewController(fileURL: url)
        context.coordinator.editor = editor
        editor.navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "Done", style: .plain, target: context.coordinator, action: #selector(Coordinator.done))
        editor.navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Save", style: .done, target: context.coordinator, action: #selector(Coordinator.save))
        return UINavigationController(rootViewController: editor)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject {
        weak var editor: LRCEditorViewController?
        let onDone: () -> Void
        init(onDone: @escaping () -> Void) { self.onDone = onDone }
        @objc func done() { onDone() }
        @objc func save() { editor?.saveToSource() }
    }
}