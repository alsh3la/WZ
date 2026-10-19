//
//  RSChatFileBridge.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  RSChatSupport.swift
//  Grim
//
//  Storage + small helpers RSMsgKind.swift (RS Chat) depends on.
//  If RSChatFileBridge / RSTXTComposerView already exist elsewhere in the
//  project, delete this file instead of merging.
//

import SwiftUI

// MARK: - File bridge

/// Where RS Chat keeps transferred files, and how they reach the Library.
/// Transfers live in Application Support (per-message folders so names can't
/// collide); "Save to Library" copies into Documents (the Library root).
enum RSChatFileBridge {

    static var supportRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("RSChat", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var rsChatFolder: URL {
        let dir = supportRoot.appendingPathComponent("Files", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Default "Save to Library" destination: Library/RS Chat.
    static var userSaveFolder: URL {
        let dir = LibraryStore.documents.appendingPathComponent("RS Chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func messageFolder(id: String) -> URL {
        let dir = rsChatFolder.appendingPathComponent(safeName(id), isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func removeMessageFolder(id: String) {
        try? FileManager.default.removeItem(at: rsChatFolder.appendingPathComponent(safeName(id), isDirectory: true))
    }

    /// Strips anything that could escape the folder (names come off the wire).
    static func safeName(_ raw: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:?*\"<>|").union(.controlCharacters)
        var s = raw.components(separatedBy: illegal).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if s == "." || s == ".." { s = "" }
        if s.count > 120 { s = String(s.suffix(120)) }
        return s.isEmpty ? "file" : s
    }

    /// Copies into `folder`, never overwriting ("name 2.ext", …).
    @discardableResult
    static func copyFile(at src: URL, as name: String, into folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = LibraryStore.uniqueURL(folder.appendingPathComponent(safeName(name)))
        try FileManager.default.copyItem(at: src, to: dest)
        return dest
    }
}

// MARK: - TXT composer

/// "Generate TXT" sheet: write text, name it, send it as a .txt file.
/// `onSend(text, fileName, data)`.
struct RSTXTComposerView: View {
    let onSend: (String, String, Data) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @State private var name = "note"
    @State private var text = ""

    private var fileName: String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = n.isEmpty ? "note" : n
        return base.lowercased().hasSuffix(".txt") ? base : base + ".txt"
    }
    private var canSend: Bool { !text.isEmpty }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 6) {
                Text("File name").menuSectionHeaderStyle()
                MenuGroupedSection {
                    TextField("", text: $name, prompt: Text("note").foregroundColor(tokens.colors.textSecondary))
                        .font(tokens.typography.title)
                        .foregroundColor(tokens.colors.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.vertical, tokens.spacing.rowVerticalPadding)
                        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
                }
                Text("Content").menuSectionHeaderStyle().padding(.top, 10)
                MenuGroupedSection {
                    TextEditor(text: $text)
                        .font(.system(size: 14, design: .monospaced))
                        .foregroundColor(tokens.colors.textPrimary)
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .frame(maxHeight: .infinity)
                }
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 8).padding(.bottom, 16)
            .menuScreenBackground(image: nil)
            .navigationTitle("Generate TXT")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Send") {
                        onSend(text, fileName, Data(text.utf8))
                        dismiss()
                    }
                    .disabled(!canSend)
                }
            }
        }
        .tint(accentManager.current.accent)
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }
}