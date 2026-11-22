//
//  ThunderRunView.swift
//  Live run: progress ring, counts, live log, pause / cancel, then a result summary with Undo.
//

import SwiftUI

struct ThunderRunView: View {
    let session: ThunderRunSession

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = ThunderModel.shared
    @State private var confirmCancel = false
    @State private var confirmUndo = false
    @State private var undoing = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                LibraryHeader(eyebrow: session.isFinished ? "Thunder · Done" : "Thunder · Running", title: session.title)
                    .padding(.horizontal, 20)
                ring
                counters
                logList
                controls
            }
            .padding(.top, 12)
            .padding(.bottom, 12)
            .thunderScreen()
            .interactiveDismissDisabled(!session.isFinished)
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
        .sensoryFeedback(.success, trigger: session.result?.state == .completed)
        .sensoryFeedback(.warning, trigger: (session.result?.failed ?? 0) > 0)
        .confirmationDialog("Stop this run?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Stop Run", role: .destructive) { session.cancel() }
        } message: { Text("Files already changed stay changed and can be undone from History.") }
        .confirmationDialog("Undo \(ThunderFormat.items(session.result?.succeeded ?? 0))?",
                            isPresented: $confirmUndo, titleVisibility: .visible) {
            Button("Undo Run", role: .destructive) {
                guard let id = session.result?.runID else { return }
                undoing = true
                Task {
                    await model.undo(id)
                    undoing = false
                    dismiss()
                }
            }
        } message: { Text("Everything this run changed is put back where it was.") }
    }

    private var ring: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: 12)
            Circle()
                .trim(from: 0, to: session.fraction)
                .stroke(AngularGradient(colors: [LibraryTheme.accent, LibraryTheme.accentSoft, LibraryTheme.accent],
                                        center: .center),
                        style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: session.fraction)
            VStack(spacing: 4) {
                if let r = session.result {
                    Image(systemName: icon(r.state)).font(.system(size: 34, weight: .bold))
                        .foregroundColor(ThunderFormat.stateColor(r.state))
                    Text(r.state.title).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                } else {
                    Text("\(Int(session.fraction * 100))%")
                        .font(.system(.largeTitle, design: .rounded).weight(.heavy).monospacedDigit())
                        .foregroundColor(.white)
                        .contentTransition(.numericText())
                    Text(session.paused ? "Paused" : (session.progress?.current ?? "Starting…"))
                        .font(.caption).foregroundColor(LibraryTheme.secondary)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 150)
                }
            }
        }
        .frame(width: 190, height: 190)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(session.result.map { $0.state.title } ?? "Progress \(Int(session.fraction * 100)) percent")
    }

    private func icon(_ s: ThunderRunInfo.State) -> String {
        switch s {
        case .completed, .redone: return "checkmark"
        case .partial, .crashed:  return "exclamationmark"
        case .failed:             return "xmark"
        case .cancelled:          return "stop.fill"
        case .undone:             return "arrow.uturn.backward"
        case .running:            return "bolt.fill"
        }
    }

    private var counters: some View {
        let p = session.progress
        let r = session.result
        return HStack(spacing: 10) {
            counter("\(r?.succeeded ?? p?.succeeded ?? 0)", "done", ThunderTokens.success)
            counter("\(r?.failed ?? p?.failed ?? 0)", "failed", LibraryTheme.danger)
            counter("\(r?.skipped ?? p?.skipped ?? 0)", "skipped", LibraryTheme.secondary)
            counter(ThunderFormat.bytes(r?.bytes ?? p?.bytesDone ?? 0), "moved", LibraryTheme.accentSoft)
        }
        .padding(.horizontal, 18)
    }

    private func counter(_ value: String, _ label: String, _ tint: Color) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.headline.monospacedDigit()).foregroundColor(.white).lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            Text(label).font(.caption2).foregroundColor(tint)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 10)
        .thunderSurface(corner: 14)
        .accessibilityElement(children: .combine)
    }

    private var logList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if let err = session.result?.firstError {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundColor(ThunderTokens.warning)
                    }
                    ForEach(session.log) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: line.symbol).font(.caption.weight(.bold))
                                .foregroundColor(line.isError ? LibraryTheme.danger : LibraryTheme.accentSoft)
                                .frame(width: 16)
                            Text(line.text).font(.caption.monospaced())
                                .foregroundColor(line.isError ? LibraryTheme.danger : .white.opacity(0.85))
                                .lineLimit(2)
                        }
                        .id(line.id)
                    }
                }
                .padding(14)
            }
            .frame(maxHeight: .infinity)
            .thunderSurface(corner: Orbit.rowRadius)
            .padding(.horizontal, 18)
            .onChange(of: session.log.last?.id) { _, id in
                guard let id else { return }
                if reduceMotion { proxy.scrollTo(id, anchor: .bottom) }
                else { withAnimation(.smooth(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) } }
            }
        }
        .accessibilityLabel("Run log")
    }

    @ViewBuilder
    private var controls: some View {
        if let r = session.result {
            VStack(spacing: 10) {
                if r.succeeded > 0 {
                    ThunderSecondaryButton(title: undoing ? "Undoing…" : "Undo This Run", symbol: "arrow.uturn.backward",
                                           tint: LibraryTheme.accentSoft) { confirmUndo = true }
                        .disabled(undoing)
                }
                ThunderPrimaryButton(title: "Done", symbol: "checkmark") { model.activeRun = nil; dismiss() }
            }
            .padding(.horizontal, 18)
        } else {
            HStack(spacing: 12) {
                ThunderSecondaryButton(title: session.paused ? "Resume" : "Pause",
                                       symbol: session.paused ? "play.fill" : "pause.fill") { session.togglePause() }
                ThunderSecondaryButton(title: "Stop", symbol: "stop.fill", tint: LibraryTheme.danger) { confirmCancel = true }
            }
        }
    }
}
