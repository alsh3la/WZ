//
//  ThunderHomeView.swift
//  Thunder dashboard: context, quick actions, interrupted runs, rules, last runs, storage hint,
//  template gallery. Presented by the Library as a large sheet.
//

import SwiftUI

enum ThunderRoute: Hashable {
    case rules
    case editor(ThunderRule, isNew: Bool)
    case preview(ThunderPreviewRequest)
    case history
    case duplicates
    case settings
    case pickRule
}

struct ThunderPreviewRequest: Hashable {
    var rules: [ThunderRule]
    var only: [URL]? = nil
    var title: String
    /// Prebuilt plan (duplicates clean-up). nil = plan from `rules`.
    var plan: ThunderPlan? = nil
}

struct ThunderHomeView: View {
    let launch: ThunderLaunch

    @Environment(\.dismiss) private var dismiss
    @State private var model = ThunderModel.shared
    @State private var automation = ThunderAutomation.shared
    @State private var path: [ThunderRoute] = []
    @State private var footprint: Int64?
    @State private var freeBytes: Int64 = 0

    private var context: ThunderContext { launch.context }
    private var hasSelection: Bool { !context.selection.isEmpty }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    OrbitHero(eyebrow: hasSelection ? "Thunder · Selection" : "Library · Thunder",
                              weatherSymbol: nil, weatherText: nil,
                              title: "Thunder",
                              summary: summary,
                              metrics: [],
                              tint: LibraryTheme.accent)

                    if !model.interrupted.isEmpty { interruptedCard }
                    if !automation.attention.isEmpty { attentionCard }
                    quickActions
                    rulesSection
                    runsSection
                    storageHint
                    templatesSection
                }
                .padding(.horizontal, 18)
                .padding(.top, 4)
                .padding(.bottom, 40)
            }
            .thunderScreen(done: { dismiss() })
            .sensoryFeedback(.selection, trigger: path.count)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { path.append(.settings) } label: { OrbitCircleIcon(symbol: "gearshape") }
                        .accessibilityLabel("Thunder Settings")
                }
            }
            .navigationDestination(for: ThunderRoute.self) { route in destination(route) }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
        .task {
            if !model.loaded { await model.load() } else { await model.refreshRuns() }
            if launch.organizeSelection && path.isEmpty { path.append(.pickRule) }
            let dir = context.folder
            async let size = Task.detached(priority: .utility) { LibraryStore.footprint(of: dir) }.value
            async let free = Task.detached(priority: .utility) { LibraryStore.freeSpace() }.value
            footprint = await size
            freeBytes = await free
        }
        .fullScreenCover(item: $model.activeRun, onDismiss: { path.removeAll() }) { session in
            ThunderRunView(session: session)
        }
        .alert("Couldn't Complete", isPresented: Binding(get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.errorText ?? "") }
        .alert("Thunder", isPresented: Binding(get: { model.notice != nil && model.errorText == nil },
                                               set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.notice ?? "") }
    }

    @ViewBuilder
    private func destination(_ route: ThunderRoute) -> some View {
        switch route {
        case .rules:                    ThunderRuleListView(context: context, path: $path)
        case .editor(let r, let isNew): ThunderRuleEditorView(rule: r, isNew: isNew, context: context, path: $path)
        case .preview(let req):         ThunderPreviewView(request: req, context: context)
        case .history:                  ThunderHistoryView()
        case .duplicates:               ThunderDuplicatesView(context: context, path: $path)
        case .settings:                 ThunderSettingsView()
        case .pickRule:                 ThunderRulePickerView(context: context, path: $path)
        }
    }

    private var summary: String {
        let folder = ThunderFormat.folderTitle(context.folder)
        if hasSelection { return "\(ThunderFormat.items(context.selection.count)) selected in \(folder)" }
        let on = model.rules.filter(\.enabled).count
        return "\(folder) · \(on) active rule\(on == 1 ? "" : "s")"
    }

    // MARK: Cards

    private var interruptedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            LibrarySectionLabel("Interrupted")
            ForEach(model.interrupted) { run in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        ThunderIconTile(symbol: "exclamationmark.arrow.triangle.2.circlepath", tint: ThunderTokens.warning)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(run.info.title).font(.headline).foregroundColor(.white).lineLimit(1)
                            Text("\(run.finished) done, \(run.inFlight.count + run.notStarted.count) left. The app closed during this run.")
                                .font(.footnote).foregroundColor(LibraryTheme.secondary)
                        }
                    }
                    HStack(spacing: 10) {
                        ThunderSecondaryButton(title: "Finish", symbol: "play.fill", tint: LibraryTheme.accentSoft) {
                            Task { await model.resume(run) }
                        }
                        ThunderSecondaryButton(title: "Roll Back", symbol: "arrow.uturn.backward") {
                            Task { await model.rollback(run) }
                        }
                        Spacer(minLength: 0)
                        Button { model.dismissInterrupted(run) } label: {
                            Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundColor(LibraryTheme.secondary)
                                .frame(width: 32, height: 32)
                        }
                        .accessibilityLabel("Keep as is")
                    }
                }
                .padding(14)
                .thunderSurface(corner: Orbit.rowRadius, tint: ThunderTokens.warning)
            }
        }
    }

    private var attentionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                LibrarySectionLabel("Automations need you")
                Button("Clear") { automation.clearAttention() }
                    .font(.footnote.weight(.semibold)).foregroundColor(LibraryTheme.accent)
            }
            ThunderCard {
                ForEach(Array(automation.attention.prefix(3).enumerated()), id: \.offset) { i, text in
                    if i > 0 { ThunderDivider() }
                    Label(text, systemImage: "bell.badge")
                        .font(.footnote).foregroundColor(.white.opacity(0.9))
                        .padding(14)
                }
            }
        }
    }

    private var quickActions: some View {
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        return LazyVGrid(columns: columns, spacing: 12) {
            if hasSelection {
                quick("Organize Selection", "bolt.fill", ThunderTokens.warning) { path.append(.pickRule) }
            } else {
                quick("Run Active Rules", "bolt.fill", ThunderTokens.warning) {
                    let active = model.rules.filter(\.enabled)
                    path.append(.preview(ThunderPreviewRequest(rules: active, title: "Active Rules")))
                }
                .disabled(!model.rules.contains(where: \.enabled))
            }
            quick("New Rule", "plus", LibraryTheme.accentSoft) {
                let rule = ThunderRule(name: "New Rule", scopes: [ThunderScopes.reference(for: context.folder)],
                                       actions: [.move(to: "{kind}")])
                path.append(.editor(rule, isNew: true))
            }
            quick("Duplicates", "square.on.square", Color(hex: 0xA78BFA)) { path.append(.duplicates) }
            quick("History", "clock.arrow.circlepath", ThunderTokens.success) { path.append(.history) }
        }
    }

    private func quick(_ title: String, _ symbol: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                ThunderIconTile(symbol: symbol, tint: tint, side: 38)
                Text(title).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .thunderSurface(corner: Orbit.rowRadius, tint: tint)
        }
        .buttonStyle(OrbitPressStyle(scale: 0.96))
    }

    private var rulesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                LibrarySectionLabel("Rules")
                if !model.rules.isEmpty {
                    Button("See All") { path.append(.rules) }
                        .font(.footnote.weight(.semibold)).foregroundColor(LibraryTheme.accent)
                }
            }
            if model.rules.isEmpty {
                Text("No rules yet. Start from a template below or tap New Rule.")
                    .font(.footnote).foregroundColor(LibraryTheme.secondary).padding(.horizontal, 4)
            } else {
                ThunderCard {
                    ForEach(Array(model.rules.prefix(4).enumerated()), id: \.element.id) { i, r in
                        if i > 0 { ThunderDivider(inset: 70) }
                        Button { path.append(.editor(r, isNew: false)) } label: { ThunderRuleRow(rule: r) }
                            .buttonStyle(OrbitPressStyle(scale: 0.98))
                    }
                }
            }
        }
    }

    private var runsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.runs.isEmpty {
                HStack {
                    LibrarySectionLabel("Last Runs")
                    Button("History") { path.append(.history) }
                        .font(.footnote.weight(.semibold)).foregroundColor(LibraryTheme.accent)
                }
                ThunderCard {
                    ForEach(Array(model.runs.prefix(3).enumerated()), id: \.element.id) { i, run in
                        if i > 0 { ThunderDivider(inset: 70) }
                        ThunderRunRow(run: run)
                    }
                }
            }
        }
    }

    private var storageHint: some View {
        HStack(spacing: 12) {
            ThunderIconTile(symbol: "internaldrive", tint: LibraryTheme.accentSoft, side: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(footprint.map { "\(ThunderFormat.bytes($0)) in \(ThunderFormat.folderTitle(context.folder))" } ?? "Measuring…")
                    .font(.subheadline.weight(.semibold)).foregroundColor(.white)
                Text("\(ThunderFormat.bytes(freeBytes)) free on this device")
                    .font(.footnote).foregroundColor(LibraryTheme.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .thunderSurface(corner: Orbit.rowRadius)
        .accessibilityElement(children: .combine)
    }

    private var templatesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            LibrarySectionLabel("Templates")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(ThunderRulePacks.all) { t in
                        Button {
                            var r = t.make()
                            r.scopes = [ThunderScopes.reference(for: context.folder)]
                            path.append(.editor(r, isNew: true))
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ThunderIconTile(symbol: t.symbol, tint: LibraryTheme.accentSoft, side: 36)
                                Text(t.title).font(.subheadline.weight(.semibold)).foregroundColor(.white).lineLimit(2)
                                Text(t.detail).font(.caption).foregroundColor(LibraryTheme.secondary).lineLimit(3)
                                Spacer(minLength: 0)
                            }
                            .padding(14)
                            .frame(width: 180, height: 156, alignment: .topLeading)
                            .thunderSurface(corner: Orbit.rowRadius)
                        }
                        .buttonStyle(OrbitPressStyle(scale: 0.96))
                        .accessibilityHint("Creates a rule from this template")
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollClipDisabled()
        }
    }
}

// MARK: - Rows shared by Home / Rules / History

struct ThunderRuleRow: View {
    let rule: ThunderRule

    var body: some View {
        HStack(spacing: 14) {
            ThunderIconTile(symbol: rule.symbol, tint: rule.enabled ? LibraryTheme.accentSoft : LibraryTheme.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(rule.name).font(.body.weight(.semibold)).foregroundColor(.white).lineLimit(1)
                Text(detail).font(.footnote).foregroundColor(LibraryTheme.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if !rule.enabled { ThunderBadge(text: "OFF", color: LibraryTheme.secondary) }
            else if !rule.hasRunOnce { ThunderBadge(text: "PREVIEW", color: ThunderTokens.warning) }
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundColor(LibraryTheme.chevron)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        let acts = rule.actions.map(\.title).joined(separator: ", ")
        let when = rule.trigger.title
        let last = rule.lastRun.map { " · ran \(ThunderFormat.relative($0))" } ?? ""
        return "\(when) · \(acts.isEmpty ? "No actions" : acts)\(last)"
    }
}

struct ThunderRunRow: View {
    let run: ThunderRunInfo

    var body: some View {
        HStack(spacing: 14) {
            ThunderIconTile(symbol: symbol, tint: ThunderFormat.stateColor(run.state))
            VStack(alignment: .leading, spacing: 3) {
                Text(run.title).font(.body.weight(.semibold)).foregroundColor(.white).lineLimit(1)
                Text("\(run.state.title) · \(ThunderFormat.items(run.succeeded))\(run.failed > 0 ? ", \(run.failed) failed" : "") · \(ThunderFormat.relative(run.started))")
                    .font(.footnote).foregroundColor(LibraryTheme.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch run.state {
        case .completed, .redone: return "checkmark"
        case .partial:            return "exclamationmark"
        case .failed:             return "xmark"
        case .cancelled:          return "stop.fill"
        case .crashed:            return "exclamationmark.arrow.triangle.2.circlepath"
        case .undone:             return "arrow.uturn.backward"
        case .running:            return "bolt.fill"
        }
    }
}

// MARK: - Rule picker (Organize Selection)

struct ThunderRulePickerView: View {
    let context: ThunderContext
    @Binding var path: [ThunderRoute]
    @State private var model = ThunderModel.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LibraryHeader(eyebrow: "Thunder · \(ThunderFormat.items(context.selection.count))", title: "Organize")
                if model.rules.isEmpty {
                    Text("Create a rule first, or pick a template on the Thunder home screen.")
                        .font(.footnote).foregroundColor(LibraryTheme.secondary)
                } else {
                    ThunderCard {
                        ForEach(Array(model.rules.enumerated()), id: \.element.id) { i, r in
                            if i > 0 { ThunderDivider(inset: 70) }
                            Button {
                                var copy = r
                                copy.enabled = true
                                copy.scopes = [.context]
                                path.append(.preview(ThunderPreviewRequest(rules: [copy], only: context.selection, title: r.name)))
                            } label: { ThunderRuleRow(rule: r) }
                            .buttonStyle(OrbitPressStyle(scale: 0.98))
                        }
                    }
                }
                Text("Only the selected items are considered. Nothing changes until you confirm the preview.")
                    .font(.footnote).foregroundColor(LibraryTheme.secondary).padding(.horizontal, 4)
            }
            .padding(.horizontal, 18).padding(.bottom, 40)
        }
        .thunderScreen()
    }
}
