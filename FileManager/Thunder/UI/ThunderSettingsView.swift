//
//  ThunderSettingsView.swift
//  Safe mode, confirmations, Low Power throttle, error handling, history retention, automations,
//  import / export.
//

import SwiftUI
import UniformTypeIdentifiers

struct ThunderSettingsView: View {
    @State private var model = ThunderModel.shared
    @State private var automation = ThunderAutomation.shared
    @State private var s = ThunderSettings()
    @State private var loaded = false
    @State private var showImporter = false
    @State private var exportURL: URL?

    var body: some View {
        List {
            LibraryHeader(eyebrow: "Thunder", title: "Settings")
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 8, trailing: 18))

            Section {
                Toggle("Safe Mode", isOn: $s.safeMode)
                Toggle("Confirm destructive actions", isOn: $s.confirmDestructive)
                Stepper(value: $s.confirmThreshold, in: 1...1_000, step: s.confirmThreshold >= 100 ? 50 : 5) {
                    LabeledContent("Ask when changing", value: "\(s.confirmThreshold)+ files")
                }
            } header: { header("Safety") } footer: {
                Text("Safe Mode always shows a preview before a run. A rule's first run is always a preview. Automations never run rules that move files to Trash while confirmations are on.")
            }
            .listRowBackground(LibraryTheme.card)

            Section {
                Toggle("Slow down in Low Power Mode", isOn: $s.throttleOnLowPower)
                Toggle("Stop at the first error", isOn: $s.stopOnError)
            } header: { header("Running") } footer: {
                Text("Without “Stop at the first error”, Thunder skips a failed file and carries on.")
            }
            .listRowBackground(LibraryTheme.card)

            Section {
                Toggle("Automations", isOn: $s.automationEnabled)
                if !automation.attention.isEmpty {
                    ForEach(Array(automation.attention.enumerated()), id: \.offset) { _, t in
                        Text(t).font(.footnote).foregroundColor(.white.opacity(0.85))
                    }
                    Button("Clear Messages") { automation.clearAttention() }
                }
            } header: { header("Automations") } footer: {
                Text("On Import, folder watching (while the app is open) and schedules (when iOS allows background time).")
            }
            .listRowBackground(LibraryTheme.card)

            Section {
                Stepper(value: $s.retentionRuns, in: 5...500, step: 5) {
                    LabeledContent("Keep", value: "\(s.retentionRuns) runs")
                }
                Stepper(value: $s.retentionDays, in: 1...365) {
                    LabeledContent("For", value: "\(s.retentionDays) day\(s.retentionDays == 1 ? "" : "s")")
                }
            } header: { header("History") } footer: {
                Text("Older runs can't be undone. Trashed files stay in the Library Trash for 30 days either way.")
            }
            .listRowBackground(LibraryTheme.card)

            Section {
                Button { showImporter = true } label: { Label("Import Rules (.thunder)", systemImage: "square.and.arrow.down") }
                Button { export() } label: { Label("Export All Rules", systemImage: "square.and.arrow.up") }
                    .disabled(model.rules.isEmpty)
            } header: { header("Rules") }
            .listRowBackground(LibraryTheme.card)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .thunderScreen()
        .task {
            if !model.loaded { await model.load() }
            s = model.settings
            loaded = true
        }
        .onChange(of: s) { _, new in
            guard loaded, new != model.settings else { return }
            Task { await model.saveSettings(new) }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.thunderRules, .json]) { result in
            if case .success(let url) = result { Task { await model.importRules(url) } }
        }
        .sheet(isPresented: Binding(get: { exportURL != nil }, set: { if !$0 { exportURL = nil } })) {
            if let exportURL { ThunderShareSheet(items: [exportURL]).presentationDetents([.medium]) }
        }
    }

    private func header(_ s: String) -> some View {
        Text(s.uppercased()).font(.footnote.weight(.semibold)).tracking(1.2).foregroundColor(LibraryTheme.secondary)
    }

    private func export() {
        Task {
            do { exportURL = try await model.engine.store.export(model.rules.map(\.id), name: "Thunder Rules") }
            catch { model.show(error) }
        }
    }
}
