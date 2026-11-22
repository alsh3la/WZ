//
//  ThunderRuleListView.swift
//  All rules: order (drag), enable, preview / run, export, delete (confirmed).
//

import SwiftUI
import UniformTypeIdentifiers

struct ThunderRuleListView: View {
    let context: ThunderContext
    @Binding var path: [ThunderRoute]

    @State private var model = ThunderModel.shared
    @State private var confirmDelete: ThunderRule?
    @State private var confirmRun: (ThunderRule, ThunderPlan)?
    @State private var planning: UUID?
    @State private var exportURL: URL?
    @State private var showImporter = false

    var body: some View {
        List {
            LibraryHeader(eyebrow: "Thunder", title: "Rules")
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 6, trailing: 18))

            if model.rules.isEmpty {
                Text("No rules yet.")
                    .font(.footnote).foregroundColor(LibraryTheme.secondary)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }

            ForEach(model.rules) { r in
                row(r)
                    .listRowBackground(OrbitRowSurface())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 4, trailing: 18))
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { confirmDelete = r } label: { Label("Delete", systemImage: "trash") }
                            .tint(LibraryTheme.danger)
                    }
                    .swipeActions(edge: .leading) {
                        Button { Task { await model.setEnabled(r.id, !r.enabled) } } label: {
                            Label(r.enabled ? "Turn Off" : "Turn On", systemImage: r.enabled ? "pause" : "play")
                        }.tint(LibraryTheme.accent)
                    }
                    .contextMenu { menu(r) }
            }
            .onMove { from, to in Task { await model.move(from: from, to: to) } }

            Text("Rules are checked top to bottom; the first rule that matches a file handles it. Drag to reorder.")
                .font(.footnote).foregroundColor(LibraryTheme.secondary)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .thunderScreen()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        path.append(.editor(ThunderRule(name: "New Rule", scopes: [ThunderScopes.reference(for: context.folder)]), isNew: true))
                    } label: { Label("New Rule", systemImage: "plus") }
                    Button { showImporter = true } label: { Label("Import .thunder File", systemImage: "square.and.arrow.down") }
                    if !model.rules.isEmpty {
                        Button { export(model.rules) } label: { Label("Export All Rules", systemImage: "square.and.arrow.up") }
                    }
                } label: { OrbitCircleIcon(symbol: "plus") }
                .accessibilityLabel("Add or import rules")
            }
        }
        .confirmationDialog("Delete “\(confirmDelete?.name ?? "")”?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible, presenting: confirmDelete) { r in
            Button("Delete Rule", role: .destructive) { Task { await model.delete([r.id]) } }
        } message: { _ in Text("Files aren't touched. Past runs stay in History and can still be undone.") }
        .confirmationDialog(confirmRunTitle, isPresented: Binding(get: { confirmRun != nil }, set: { if !$0 { confirmRun = nil } }),
                            titleVisibility: .visible) {
            Button("Run", role: (confirmRun?.1.destructiveCount ?? 0) > 0 ? .destructive : nil) {
                guard let pending = confirmRun else { return }
                Task { await model.start(pending.1, title: pending.0.name) }
            }
            Button("Preview First") {
                guard let pending = confirmRun else { return }
                path.append(.preview(ThunderPreviewRequest(rules: [pending.0], title: pending.0.name)))
            }
        } message: { Text("You can undo it from History.") }
        .sheet(isPresented: Binding(get: { exportURL != nil }, set: { if !$0 { exportURL = nil } })) {
            if let exportURL { ThunderShareSheet(items: [exportURL]).presentationDetents([.medium]) }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.thunderRules, .json]) { result in
            if case .success(let url) = result { Task { await model.importRules(url) } }
        }
    }

    private var confirmRunTitle: String {
        guard let plan = confirmRun?.1 else { return "" }
        let n = plan.fileCount
        let trash = plan.destructiveCount
        return trash > 0 ? "Change \(ThunderFormat.files(n))? \(trash) will move to Trash."
                         : "Change \(ThunderFormat.files(n))?"
    }

    private func row(_ r: ThunderRule) -> some View {
        HStack(spacing: 0) {
            Button { path.append(.editor(r, isNew: false)) } label: { ThunderRuleRow(rule: r).padding(.horizontal, -16) }
                .buttonStyle(.plain)
            Button { run(r) } label: {
                Group {
                    if planning == r.id { ProgressView().tint(LibraryTheme.accent) }
                    else { Image(systemName: needsPreview(r) ? "eye" : "bolt.fill").font(.body.weight(.bold)) }
                }
                .foregroundColor(LibraryTheme.accentSoft)
                .frame(width: 44, height: 44)
            }
            .buttonStyle(OrbitPressStyle(scale: 0.9))
            .accessibilityLabel(needsPreview(r) ? "Preview \(r.name)" : "Run \(r.name)")
            .disabled(!r.enabled || planning != nil)
        }
    }

    @ViewBuilder
    private func menu(_ r: ThunderRule) -> some View {
        Button { path.append(.preview(ThunderPreviewRequest(rules: [r], title: r.name))) } label: {
            Label("Preview", systemImage: "eye")
        }
        Button { path.append(.editor(r, isNew: false)) } label: { Label("Edit", systemImage: "pencil") }
        Button {
            var copy = r
            copy.id = UUID(); copy.name += " Copy"; copy.hasRunOnce = false; copy.lastRun = nil
            Task { await model.save(copy) }
        } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
        Button { export([r]) } label: { Label("Export", systemImage: "square.and.arrow.up") }
        Divider()
        Button(role: .destructive) { confirmDelete = r } label: { Label("Delete", systemImage: "trash") }
    }

    /// Dry run is the default: always for a rule's first run, and always in Safe Mode.
    private func needsPreview(_ r: ThunderRule) -> Bool { model.settings.safeMode || !r.hasRunOnce }

    private func run(_ r: ThunderRule) {
        if needsPreview(r) {
            path.append(.preview(ThunderPreviewRequest(rules: [r], title: r.name)))
            return
        }
        planning = r.id
        Task {
            defer { planning = nil }
            do {
                let plan = try await model.engine.plan([r], context: context)
                if plan.isEmpty { model.notice = "“\(r.name)”: nothing to do."; return }
                if plan.conflictCount > 0 { path.append(.preview(ThunderPreviewRequest(rules: [r], title: r.name))); return }
                confirmRun = (r, plan)
            } catch { model.show(error) }
        }
    }

    private func export(_ rules: [ThunderRule]) {
        Task {
            do {
                exportURL = try await model.engine.store.export(rules.map(\.id),
                                                               name: rules.count == 1 ? rules[0].name : "Thunder Rules")
            } catch { model.show(error) }
        }
    }
}

/// UIActivityViewController for .thunder exports (ShareLink can't present from a menu action).
struct ThunderShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
