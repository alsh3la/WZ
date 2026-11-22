//
//  ThunderPreviewView.swift
//  Dry run: before → after, grouped by destination, with per-op toggles, conflict badges and
//  size totals. Nothing touches disk until Run is confirmed (with the file count).
//

import SwiftUI

struct ThunderPreviewView: View {
    let request: ThunderPreviewRequest
    let context: ThunderContext

    @State private var model = ThunderModel.shared
    @State private var plan: ThunderPlan?
    @State private var progress = ThunderPlanProgressModel()
    @State private var failure: String?
    @State private var confirm = false
    @State private var showAll: Set<String> = []

    private static let rowsPerGroup = 30

    var body: some View {
        Group {
            if let plan { content(plan) }
            else if let failure { failed(failure) }
            else { loading }
        }
        .thunderScreen("Preview")
        .safeAreaInset(edge: .bottom) { if let plan, !plan.isEmpty { runBar(plan) } }
        .task { await build() }
        .confirmationDialog(confirmTitle, isPresented: $confirm, titleVisibility: .visible) {
            Button((plan?.destructiveCount ?? 0) > 0 ? "Run and Move to Trash" : "Run",
                   role: (plan?.destructiveCount ?? 0) > 0 ? .destructive : nil) { run() }
        } message: { Text("Every change is recorded. Undo it from History.") }
    }

    // MARK: Build

    private func build() async {
        if let pre = request.plan { plan = pre; return }
        do {
            let box = progress
            let p = try await model.engine.plan(request.rules, context: context, only: request.only) { prog in
                Task { @MainActor in
                    box.scanned = prog.scanned
                    box.stage = prog.stage
                }
            }
            plan = p
        } catch {
            let te = ThunderError.wrap(error, path: context.folder)
            failure = [te.errorDescription, te.recoverySuggestion].compactMap { $0 }.joined(separator: "\n")
        }
    }

    private var loading: some View {
        VStack(spacing: 14) {
            ProgressView().tint(LibraryTheme.accent).controlSize(.large)
            Text("\(progress.stage)… \(progress.scanned > 0 ? ThunderFormat.files(progress.scanned) : "")")
                .font(.subheadline).foregroundColor(LibraryTheme.secondary)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func failed(_ text: String) -> some View {
        OrbitEmptyState(symbol: "exclamationmark.triangle", title: "Couldn't plan", detail: text, tint: LibraryTheme.danger)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Content

    private struct Group_: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let ops: [ThunderPlannedOp]
        var bytes: Int64 { ops.filter(\.enabled).reduce(0) { $0 + $1.size } }
    }

    private func groups(_ plan: ThunderPlan) -> [Group_] {
        var order: [String] = []
        var map: [String: (String, String, [ThunderPlannedOp])] = [:]
        for op in plan.ops where !op.isTempHop {
            let (key, title, symbol) = Self.bucket(op)
            if map[key] == nil { order.append(key); map[key] = (title, symbol, []) }
            map[key]?.2.append(op)
        }
        return order.compactMap { k in map[k].map { Group_(id: k, title: $0.0, symbol: $0.1, ops: $0.2) } }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private static func bucket(_ op: ThunderPlannedOp) -> (String, String, String) {
        switch op.kind {
        case .trash:        return ("trash", "Trash", "trash")
        case .tag:          return ("tags", "Tags", "tag")
        case .setDates:     return ("dates", "Dates", "calendar")
        case .createFolder: return ("folders", "New Folders", "folder.badge.plus")
        case .move, .copy, .extract:
            guard let d = op.destination else { return ("other", "Other", "doc") }
            let dir = op.kind == .extract ? d : d.deletingLastPathComponent()
            let docs = ThunderPaths.documents.standardizedFileURL.path
            var p = dir.standardizedFileURL.path
            if p.hasPrefix(docs) { p = "Library" + p.dropFirst(docs.count) }
            else { p = (LibraryMounts.shared.components(for: dir)?.joined(separator: "/")) ?? dir.lastPathComponent }
            return ("dir:" + ThunderNaming.key(dir), p, op.kind == .copy ? "doc.on.doc" : "folder")
        }
    }

    private func content(_ plan: ThunderPlan) -> some View {
        List {
            summaryCard(plan)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 8, trailing: 18))

            if !plan.warnings.isEmpty {
                ForEach(plan.warnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle").font(.footnote).foregroundColor(ThunderTokens.warning)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }

            if plan.isEmpty {
                OrbitEmptyState(symbol: "checkmark", title: "Nothing to do",
                                detail: plan.alreadyDone > 0 ? "\(ThunderFormat.files(plan.alreadyDone)) were already organized by this rule."
                                                             : "No file in the folder matches.",
                                tint: ThunderTokens.success)
                    .frame(maxWidth: .infinity).padding(.top, 30)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }

            ForEach(groups(plan)) { g in
                Section {
                    let visible = showAll.contains(g.id) ? g.ops : Array(g.ops.prefix(Self.rowsPerGroup))
                    ForEach(visible) { op in
                        opRow(op)
                            .listRowBackground(LibraryTheme.card)
                    }
                    if g.ops.count > Self.rowsPerGroup && !showAll.contains(g.id) {
                        Button("Show \(g.ops.count - Self.rowsPerGroup) more") { showAll.insert(g.id) }
                            .font(.footnote.weight(.semibold)).listRowBackground(LibraryTheme.card)
                    }
                } header: {
                    HStack(spacing: 6) {
                        Image(systemName: g.symbol)
                        Text(g.title).lineLimit(1).truncationMode(.head)
                        Spacer()
                        Text("\(g.ops.filter(\.enabled).count) · \(ThunderFormat.bytes(g.bytes))")
                    }
                    .font(.footnote.weight(.semibold)).foregroundColor(LibraryTheme.secondary).textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    private func summaryCard(_ plan: ThunderPlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LibraryHeader(eyebrow: (request.rules.first?.hasRunOnce ?? true) ? "Thunder · Preview" : "Thunder · Dry run",
                          title: request.title)
            HStack(spacing: 10) {
                stat("\(plan.fileCount)", "files", "doc.on.doc")
                stat(ThunderFormat.bytes(plan.totalBytes), "", "internaldrive")
                stat("\(plan.conflictCount)", "conflicts", "exclamationmark.triangle", tint: plan.conflictCount > 0 ? ThunderTokens.warning : nil)
            }
            Text("Scanned \(ThunderFormat.files(plan.scannedFiles)), \(plan.matchedFiles) matched\(plan.alreadyDone > 0 ? ", \(plan.alreadyDone) already done" : "").")
                .font(.footnote).foregroundColor(LibraryTheme.secondary)
        }
    }

    private func stat(_ value: String, _ label: String, _ symbol: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol).font(.footnote.weight(.bold)).foregroundColor(tint ?? LibraryTheme.accentSoft)
            Text(value).font(.headline.monospacedDigit()).foregroundColor(.white).lineLimit(1).minimumScaleFactor(0.7)
            if !label.isEmpty { Text(label).font(.caption).foregroundColor(LibraryTheme.secondary) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .thunderSurface(corner: 16, tint: tint)
        .accessibilityElement(children: .combine)
    }

    private func opRow(_ op: ThunderPlannedOp) -> some View {
        HStack(alignment: .top, spacing: 12) {
            LibraryTile(entry: LibraryEntry(url: op.source, isDirectory: op.kind == .createFolder, size: op.size, modified: nil),
                        side: 38, iconSize: 16, corner: 10)
                .opacity(op.enabled ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 3) {
                Text(op.source.lastPathComponent).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) {
                    Image(systemName: "arrow.forward").font(.caption2.weight(.bold))
                    Text(after(op)).lineLimit(1).truncationMode(.middle)
                }
                .font(.caption).foregroundColor(LibraryTheme.secondary)
                if let badge = badge(op) { ThunderBadge(text: badge.0, color: badge.1) }
                if op.conflict == .needsDecision { decision(op) }
            }
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(get: { op.enabled }, set: { setEnabled(op, $0) }))
                .labelsHidden()
                .tint(LibraryTheme.accent)
                .disabled(op.conflict == .needsDecision)
                .accessibilityLabel("Include \(op.source.lastPathComponent)")
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private func after(_ op: ThunderPlannedOp) -> String {
        switch op.kind {
        case .move:         return op.isRename ? (op.destination?.lastPathComponent ?? "") : (op.destination?.lastPathComponent ?? "")
        case .copy:         return "copy as \(op.destination?.lastPathComponent ?? "")"
        case .trash:        return "Trash (restorable)"
        case .tag:          return (op.tagsAdd.map { "+\($0)" } + op.tagsRemove.map { "−\($0)" }).joined(separator: " ")
        case .extract:      return "extract to \(op.destination?.lastPathComponent ?? "")\(op.trashArchive ? ", archive to Trash" : "")"
        case .createFolder: return "new folder"
        case .setDates:
            let f: (Date?) -> String = { $0?.formatted(date: .abbreviated, time: .shortened) ?? "unchanged" }
            return "created \(f(op.newCreated)), modified \(f(op.newModified))"
        }
    }

    private func badge(_ op: ThunderPlannedOp) -> (String, Color)? {
        switch op.conflict {
        case .none:            return op.isRename ? ("RENAME", LibraryTheme.accentSoft) : nil
        case .exists:          return ("EXISTS · SKIPPED", LibraryTheme.secondary)
        case .duplicateTarget: return op.enabled ? ("SAME NAME · NUMBERED", ThunderTokens.warning) : ("SAME NAME · SKIPPED", LibraryTheme.secondary)
        case .renamed:         return ("KEEPS BOTH", ThunderTokens.warning)
        case .replacing:       return ("REPLACES EXISTING", LibraryTheme.danger)
        case .needsDecision:   return ("NEEDS A DECISION", ThunderTokens.warning)
        }
    }

    private func decision(_ op: ThunderPlannedOp) -> some View {
        HStack(spacing: 8) {
            ThunderSecondaryButton(title: "Keep Both", tint: LibraryTheme.accentSoft) { resolve(op, replace: false) }
            ThunderSecondaryButton(title: "Replace", tint: LibraryTheme.danger) { resolve(op, replace: true) }
        }
        .padding(.top, 2)
    }

    // MARK: Editing the plan

    private func setEnabled(_ op: ThunderPlannedOp, _ on: Bool) {
        guard var p = plan else { return }
        for i in p.ops.indices where p.ops[i].id == op.id || (p.ops[i].isTempHop && p.ops[i].chainKey == op.chainKey) {
            p.ops[i].enabled = on
        }
        plan = p
    }

    private func resolve(_ op: ThunderPlannedOp, replace: Bool) {
        guard var p = plan, let i = p.ops.firstIndex(where: { $0.id == op.id }), let dst = op.destination else { return }
        if replace {
            p.ops[i].replaceExisting = true
            p.ops[i].conflict = .replacing
        } else {
            let taken = Set(p.ops.compactMap { $0.destination.map(ThunderNaming.key) })
            let fm = FileManager.default
            let unique = ThunderNaming.keepBoth(dst) { !fm.fileExists(atPath: $0.path) && !taken.contains(ThunderNaming.key($0)) }
            p.ops[i].destination = unique
            if p.ops[i].stamp == dst { p.ops[i].stamp = unique }
            p.ops[i].conflict = .renamed
        }
        p.ops[i].enabled = true
        plan = p
    }

    // MARK: Run

    private var confirmTitle: String {
        guard let plan else { return "" }
        let n = plan.fileCount
        let trash = plan.destructiveCount
        if trash > 0 { return "Change \(ThunderFormat.files(n))? \(trash) will move to Trash." }
        return "Change \(ThunderFormat.files(n))?"
    }

    private func needsConfirm(_ plan: ThunderPlan) -> Bool {
        let s = model.settings
        return (s.confirmDestructive && plan.destructiveCount > 0) || plan.fileCount >= s.confirmThreshold
            || !(request.rules.first?.hasRunOnce ?? true)
    }

    private func runBar(_ plan: ThunderPlan) -> some View {
        VStack(spacing: 8) {
            ThunderPrimaryButton(title: "Run · \(ThunderFormat.files(plan.fileCount))", symbol: "bolt.fill",
                                 destructive: plan.destructiveCount > 0) {
                if needsConfirm(plan) { confirm = true } else { run() }
            }
            .disabled(plan.enabledOps.isEmpty)
        }
        .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 6)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .center).ignoresSafeArea())
    }

    private func run() {
        guard let plan else { return }
        Task { await model.start(plan, title: request.title) }
    }
}

@MainActor
@Observable
final class ThunderPlanProgressModel {
    var scanned = 0
    var stage = "Scanning"
}
