//
//  ThunderHistoryView.swift
//  Runs, newest first: undo (confirmed, with the count), redo after an undo, finish or roll back
//  interrupted runs, delete history entries.
//

import SwiftUI

struct ThunderHistoryView: View {
    @State private var model = ThunderModel.shared
    @State private var confirmUndo: ThunderRunInfo?
    @State private var busy: UUID?

    private var totals: (runs: Int, changes: Int, bytes: Int64) {
        let done = model.runs.filter { $0.state != .undone }
        return (done.count, done.reduce(0) { $0 + $1.succeeded }, done.reduce(0) { $0 + $1.bytes })
    }

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 12) {
                LibraryHeader(eyebrow: "Thunder", title: "History")
                HStack(spacing: 10) {
                    stat("\(totals.runs)", "runs")
                    stat("\(totals.changes)", "changes")
                    stat(ThunderFormat.bytes(totals.bytes), "organized")
                }
            }
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 8, trailing: 18))

            if !model.interrupted.isEmpty {
                Section {
                    ForEach(model.interrupted) { run in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(run.info.title).font(.body.weight(.semibold)).foregroundColor(.white)
                            Text("\(run.finished) done, \(run.inFlight.count + run.notStarted.count) not finished")
                                .font(.footnote).foregroundColor(LibraryTheme.secondary)
                            HStack(spacing: 8) {
                                ThunderSecondaryButton(title: "Finish", symbol: "play.fill", tint: LibraryTheme.accentSoft) {
                                    Task { await model.resume(run) }
                                }
                                ThunderSecondaryButton(title: "Roll Back", symbol: "arrow.uturn.backward") {
                                    Task { await model.rollback(run) }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                        .listRowBackground(LibraryTheme.card)
                    }
                } header: { header("Interrupted") }
            }

            Section {
                if model.runs.isEmpty {
                    Text("Runs appear here. Every change can be undone.")
                        .font(.footnote).foregroundColor(LibraryTheme.secondary)
                        .listRowBackground(LibraryTheme.card)
                }
                ForEach(model.runs) { run in
                    HStack(spacing: 0) {
                        ThunderRunRow(run: run).padding(.horizontal, -16)
                        if busy == run.id { ProgressView().tint(LibraryTheme.accent) }
                        else if run.state.canUndo && run.succeeded > 0 {
                            Button { confirmUndo = run } label: {
                                Image(systemName: "arrow.uturn.backward").font(.body.weight(.bold))
                                    .foregroundColor(LibraryTheme.accentSoft).frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Undo \(run.title)")
                        } else if run.state == .undone {
                            Button { Task { await model.redo(run) } } label: {
                                Image(systemName: "arrow.uturn.forward").font(.body.weight(.bold))
                                    .foregroundColor(LibraryTheme.accentSoft).frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Redo \(run.title)")
                        }
                    }
                    .listRowBackground(LibraryTheme.card)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task {
                                await model.engine.journal.delete(run.id)
                                await model.refreshRuns()
                            }
                        } label: { Label("Forget", systemImage: "xmark.bin") }
                    }
                }
            } header: { header("Runs") } footer: {
                Text("Forgetting a run removes its history only; you can no longer undo it. Trashed files stay in the Library Trash for 30 days.")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .thunderScreen()
        .refreshable { await model.refreshRuns() }
        .task { await model.refreshRuns() }
        .confirmationDialog("Undo \(ThunderFormat.items(confirmUndo?.succeeded ?? 0)) from “\(confirmUndo?.title ?? "")”?",
                            isPresented: Binding(get: { confirmUndo != nil }, set: { if !$0 { confirmUndo = nil } }),
                            titleVisibility: .visible, presenting: confirmUndo) { run in
            Button("Undo Run", role: .destructive) {
                busy = run.id
                Task {
                    await model.undo(run.id)
                    busy = nil
                }
            }
        } message: { _ in Text("Files go back where they were. Replaced and trashed items are restored.") }
    }

    private func header(_ s: String) -> some View {
        Text(s.uppercased()).font(.footnote.weight(.semibold)).tracking(1.2).foregroundColor(LibraryTheme.secondary)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline.monospacedDigit()).foregroundColor(.white).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption).foregroundColor(LibraryTheme.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .thunderSurface(corner: 16)
        .accessibilityElement(children: .combine)
    }
}
