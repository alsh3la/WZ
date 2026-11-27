//
//  UserScriptsPage.swift
//  Grim
//
//  User Scripts list (Settings → Library). Toggle, tap to edit, press and
//  hold for more (Update, Share, Copy, Reset Storage, Delete), "+" to write,
//  import, or check every script for updates.
//

import SwiftUI

struct UserScriptsPage: View {
    @Environment(\.dismiss) private var dismiss
    private let manager = UserScriptManager.shared
    @State private var route: Route?
    @State private var deleteTarget: UserScript?
    @State private var checking = false
    @State private var updatingID: UUID?
    @State private var report: String?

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
        .alert("Updates", isPresented: Binding(get: { report != nil }, set: { if !$0 { report = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(report ?? "")
        }
    }

    private var addMenu: some View {
        Menu {
            Button { route = .new } label: { Label("Write New Script", systemImage: "square.and.pencil") }
            Button { route = .importURL } label: { Label("Import from URL", systemImage: "arrow.down.circle") }
            Divider()
            Button { checkAll() } label: {
                Label("Check for Updates", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(checking || manager.scripts.isEmpty)
        } label: {
            if checking {
                ProgressView().tint(.white)
            } else {
                Image(systemName: "plus").foregroundColor(BS.link)
            }
        }
    }

    @ViewBuilder private var list: some View {
        if manager.scripts.isEmpty {
            BSEmpty(symbol: "curlybraces", text: "No scripts yet. Tap + to write one or import from a URL.")
        } else {
            BSSection(title: "Scripts", footer: "Tap to edit. Press and hold for Update, Share and Reset Storage. Pages reload when you change a script. Script menu commands appear in the browser's … menu.") {
                ForEach(Array(manager.scripts.enumerated()), id: \.element.id) { index, script in
                    if index > 0 { BSDivider() }
                    row(script)
                }
            }
        }
    }

    private func row(_ script: UserScript) -> some View {
        let meta = GreasyForkScriptMetadata.parse(from: script.code, fallbackName: script.name)
        return HStack(spacing: 8) {
            Button { route = .edit(script.id) } label: {
                HStack(spacing: 12) {
                    BSIconTile(symbol: UserScriptGM.needsSandbox(meta, code: script.code) ? "curlybraces.square.fill" : "curlybraces",
                               color: BS.purple, side: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(script.name)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            if let v = meta.version {
                                Text("v\(v)")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundColor(BS.tertiary)
                                    .lineLimit(1)
                            }
                        }
                        Text(subtitle(script, meta: meta))
                            .font(.system(size: 12))
                            .foregroundColor(BS.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if updatingID == script.id { ProgressView().tint(.white) }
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
            if UserScriptUpdater.checkURL(for: script) != nil {
                Button { updateOne(script) } label: {
                    Label("Check for Update", systemImage: "arrow.triangle.2.circlepath")
                }
                Button { updateOne(script, force: true) } label: {
                    Label("Reinstall Latest", systemImage: "arrow.down.circle")
                }
            }
            ShareLink(item: script.code, preview: SharePreview("\(script.name).user.js")) {
                Label("Share Script", systemImage: "square.and.arrow.up")
            }
            Button { UIPasteboard.general.string = script.code } label: {
                Label("Copy Code", systemImage: "doc.on.doc")
            }
            let stored = UserScriptValueStore.shared.count(script.id)
            if stored > 0 {
                Button { UserScriptValueStore.shared.clear(script.id) } label: {
                    Label("Reset Storage (\(stored))", systemImage: "externaldrive.badge.xmark")
                }
            }
            Divider()
            Button(role: .destructive) { deleteTarget = script } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func subtitle(_ script: UserScript, meta: GreasyForkScriptMetadata) -> String {
        let timing = script.injectionTime == .atDocumentStart ? "Start" : "End"
        return "\(timing) · \(meta.domainsSummary)"
    }

    // MARK: Updates

    private func updateOne(_ script: UserScript, force: Bool = false) {
        guard updatingID == nil else { return }
        updatingID = script.id
        Task {
            let outcome = await UserScriptUpdater.update(script, force: force)
            updatingID = nil
            switch outcome {
            case .updated(let v):   report = "\(script.name) updated to v\(v)."
            case .upToDate:         report = "\(script.name) is up to date."
            case .noUpdateURL:      report = "\(script.name) has no update link."
            case .failed(let e):    report = "Couldn't update \(script.name): \(e)"
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    private func checkAll() {
        guard !checking else { return }
        checking = true
        let targets = manager.scripts.filter { UserScriptUpdater.checkURL(for: $0) != nil }
        Task {
            var updated: [String] = []
            var failed: [String] = []
            for s in targets {
                switch await UserScriptUpdater.update(s) {
                case .updated(let v): updated.append("\(s.name) → v\(v)")
                case .failed:         failed.append(s.name)
                default:              break
                }
            }
            checking = false
            var lines: [String] = []
            if targets.isEmpty { lines.append("None of your scripts has an update link.") }
            else if updated.isEmpty && failed.isEmpty { lines.append("All \(targets.count) scripts are up to date.") }
            if !updated.isEmpty { lines.append("Updated:\n" + updated.joined(separator: "\n")) }
            if !failed.isEmpty { lines.append("Couldn't check: " + failed.joined(separator: ", ")) }
            report = lines.joined(separator: "\n\n")
            UINotificationFeedbackGenerator().notificationOccurred(updated.isEmpty ? .warning : .success)
        }
    }
}

#Preview {
    NavigationStack { UserScriptsPage() }
        .preferredColorScheme(.dark)
}
