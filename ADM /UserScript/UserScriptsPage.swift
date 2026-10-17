//
//  UserScriptsPage.swift
//  Grim
//
//  User Scripts list (Settings → Library). Toggle, tap to edit, press and
//  hold to delete, "+" to write or import.
//

import SwiftUI

struct UserScriptsPage: View {
    @Environment(\.dismiss) private var dismiss
    private let manager = UserScriptManager.shared
    @State private var route: Route?
    @State private var deleteTarget: UserScript?

    private enum Route: Hashable {
        case new
        case edit(UUID)
        case importURL
    }

    var body: some View {
        BSScreen(
            eyebrow: "BROWSER · USER SCRIPTS",
            title: "User Scripts",
            onBack: { dismiss() },
            trailing: { addMenu },
            content: { list }
        )
        .navigationDestination(item: $route) { target in
            switch target {
            case .new:            UserScriptEditorPage(scriptID: nil)
            case .edit(let id):   UserScriptEditorPage(scriptID: id)
            case .importURL:      UserScriptImportPage()
            }
        }
        .confirmationDialog(
            "Delete \"\(deleteTarget?.name ?? "script")\"?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Script", role: .destructive) {
                if let target = deleteTarget { manager.delete(id: target.id) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var addMenu: some View {
        Menu {
            Button { route = .new } label: { Label("Write New Script", systemImage: "square.and.pencil") }
            Button { route = .importURL } label: { Label("Import from URL", systemImage: "arrow.down.circle") }
        } label: {
            Image(systemName: "plus").foregroundColor(BS.link)
        }
    }

    @ViewBuilder private var list: some View {
        if manager.scripts.isEmpty {
            BSEmpty(symbol: "curlybraces", text: "No scripts yet. Tap + to write one or import from a URL.")
        } else {
            BSSection(title: "Scripts", footer: "Tap to edit. Press and hold to delete. Pages reload when you change a script.") {
                ForEach(Array(manager.scripts.enumerated()), id: \.element.id) { index, script in
                    if index > 0 { BSDivider() }
                    row(script)
                }
            }
        }
    }

    private func row(_ script: UserScript) -> some View {
        HStack(spacing: 8) {
            Button { route = .edit(script.id) } label: {
                HStack(spacing: 12) {
                    BSIconTile(symbol: "curlybraces", color: BS.purple, side: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(script.name)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(subtitle(script))
                            .font(.system(size: 12))
                            .foregroundColor(BS.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 14)
                .padding(.vertical, 10)
            }
            .buttonStyle(BSRowButtonStyle())

            Toggle("", isOn: Binding(
                get: { script.enabled },
                set: { manager.setEnabled(id: script.id, $0) }
            ))
            .labelsHidden()
            .tint(BS.toggleTint)
            .padding(.trailing, 14)
        }
        .contextMenu {
            Button(role: .destructive) { deleteTarget = script } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func subtitle(_ script: UserScript) -> String {
        let timing = script.injectionTime == .atDocumentStart ? "Runs at start" : "Runs at end"
        let lines = max(1, script.code.split(separator: "\n", omittingEmptySubsequences: false).count)
        return "\(timing) · \(lines) line\(lines == 1 ? "" : "s")"
    }
}

#Preview {
    NavigationStack { UserScriptsPage() }
        .preferredColorScheme(.dark)
}
