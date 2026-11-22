//
//  ThunderUI.swift
//  Thunder UI foundation: token map, shared components, the app-wide view model and the run
//  session.
//
//  Token map (reused, nothing new except where noted):
//   colours      LibraryTheme.accent / accentSoft / tile / fab / bar / card / stroke / danger / secondary
//   gradients    LibraryTheme.eyebrow, LibraryBackground (via .libraryBackground())
//   radii        LibraryTheme.corner (22), Orbit.radius (24), Orbit.rowRadius (20), tiles 16
//   surfaces     .libraryCard(), .orbitGlass(corner:tint:), OrbitRowSurface, LibraryRowBackground
//   typography   LibraryHeader (eyebrow + heavy title), LibrarySectionLabel, rounded text styles
//   motion       Orbit.spring, OrbitPressStyle(scale:), .sensoryFeedback, Reduce Motion respected
//   new (one place) ThunderTokens.warning (amber for conflicts) and .success (green for done)
//

import SwiftUI
import Observation

// MARK: - Tokens

enum ThunderTokens {
    static let warning = Color(hex: 0xF2C94C)
    static let success = Color(hex: 0x3DDBB5)
    static let tileCorner: CGFloat = 16
    static var spring: Animation { Orbit.spring }

    /// iOS 26 Liquid Glass only when the app hasn't opted out (UIDesignRequiresCompatibility).
    static let usesLiquidGlass: Bool = {
        guard #available(iOS 26, *) else { return false }
        return (Bundle.main.object(forInfoDictionaryKey: "UIDesignRequiresCompatibility") as? Bool) != true
    }()
}

// MARK: - Shared components

struct ThunderSurface: ViewModifier {
    var corner: CGFloat = Orbit.radius
    var tint: Color? = nil

    func body(content: Content) -> some View {
        if #available(iOS 26, *), ThunderTokens.usesLiquidGlass {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
        } else {
            content.orbitGlass(corner: corner, tint: tint)
        }
    }
}

extension View {
    func thunderSurface(corner: CGFloat = Orbit.radius, tint: Color? = nil) -> some View {
        modifier(ThunderSurface(corner: corner, tint: tint))
    }

    /// Library sheet chrome: background, inline empty title, Done button, dark scheme, accent tint.
    func thunderScreen(_ title: String = "", done: (() -> Void)? = nil) -> some View {
        self
            .libraryBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                if let done {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done", action: done).fontWeight(.semibold).foregroundColor(LibraryTheme.accent)
                    }
                }
            }
    }
}

struct ThunderIconTile: View {
    let symbol: String
    var tint: Color = LibraryTheme.accentSoft
    var side: CGFloat = 44

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.42, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, tint)
            .frame(width: side, height: side)
            .background(RoundedRectangle(cornerRadius: side * 0.3, style: .continuous).fill(tint.opacity(0.16)))
            .overlay(RoundedRectangle(cornerRadius: side * 0.3, style: .continuous).strokeBorder(tint.opacity(0.3), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

struct ThunderBadge: View {
    let text: String
    var color: Color = LibraryTheme.accent

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundColor(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.16)))
            .overlay(Capsule().strokeBorder(color.opacity(0.4), lineWidth: 1))
    }
}

struct ThunderPrimaryButton: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = LibraryTheme.accent
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).font(.body.weight(.bold)) }
                Text(title).font(.body.weight(.bold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Capsule().fill(destructive ? LibraryTheme.danger : tint))
        }
        .buttonStyle(OrbitPressStyle(scale: 0.96))
    }
}

struct ThunderSecondaryButton: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = .white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.subheadline.weight(.bold)) }
                Text(title).font(.subheadline.weight(.semibold))
            }
            .foregroundColor(tint)
            .padding(.horizontal, 16).frame(minHeight: 40)
            .background(Capsule().fill(Color.white.opacity(0.07)))
            .overlay(Capsule().strokeBorder(Orbit.hairline, lineWidth: 1))
        }
        .buttonStyle(OrbitPressStyle(scale: 0.94))
    }
}

/// Section of rows on a glass card.
struct ThunderCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .libraryCard()
    }
}

struct ThunderDivider: View {
    var inset: CGFloat = 16
    var body: some View { Divider().overlay(Color.white.opacity(0.08)).padding(.leading, inset) }
}

enum ThunderFormat {
    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    static func files(_ n: Int) -> String { "\(n) file\(n == 1 ? "" : "s")" }
    static func items(_ n: Int) -> String { "\(n) item\(n == 1 ? "" : "s")" }
    static func relative(_ d: Date) -> String { d.formatted(.relative(presentation: .named)) }

    static func folderTitle(_ url: URL) -> String {
        let docs = ThunderPaths.documents.standardizedFileURL.path
        return url.standardizedFileURL.path == docs ? "Library" : url.lastPathComponent
    }

    static func stateColor(_ s: ThunderRunInfo.State) -> Color {
        switch s {
        case .completed, .redone:        return ThunderTokens.success
        case .partial, .crashed:         return ThunderTokens.warning
        case .failed:                    return LibraryTheme.danger
        case .running:                   return LibraryTheme.accent
        case .cancelled, .undone:        return LibraryTheme.secondary
        }
    }
}

// MARK: - Launch

/// What the Library hands Thunder when it opens it.
struct ThunderLaunch: Identifiable {
    let id = UUID()
    var context: ThunderContext
    /// "Organize with Thunder" from a selection: open straight on the rule picker.
    var organizeSelection: Bool = false

    init(folder: URL, selection: [URL] = [], organizeSelection: Bool = false) {
        context = ThunderContext(folder: folder, selection: selection)
        self.organizeSelection = organizeSelection
    }
}

// MARK: - App-wide model

@MainActor
@Observable
final class ThunderModel {
    static let shared = ThunderModel()

    var rules: [ThunderRule] = []
    var settings = ThunderSettings()
    var runs: [ThunderRunInfo] = []
    var interrupted: [ThunderJournal.Interrupted] = []
    /// The run currently shown full screen (one at a time).
    var activeRun: ThunderRunSession?
    var errorText: String?
    /// Shown inside Thunder.
    var notice: String?
    /// Shown at the app root (a .thunder file opened from Files / share sheet).
    var rootNotice: String?
    private(set) var loaded = false

    @ObservationIgnored let engine: ThunderEngine

    init(engine: ThunderEngine = .shared) { self.engine = engine }

    func load() async {
        rules = await engine.store.rules()
        settings = await engine.store.settings()
        runs = await engine.runs()
        loaded = true
    }

    func refreshRuns() async { runs = await engine.runs() }

    /// Once per launch (GrimApp). Finds runs a crash or kill interrupted.
    func recoverAtLaunch() async {
        interrupted = await engine.recoverInterrupted()
        await refreshRuns()
    }

    func save(_ rule: ThunderRule) async {
        do {
            try await engine.store.upsert(rule)
            rules = await engine.store.rules()
            ThunderAutomation.scheduleBackgroundTask(rules)
        } catch { show(error) }
    }

    func delete(_ ids: [UUID]) async {
        do { try await engine.store.delete(ids); rules = await engine.store.rules() } catch { show(error) }
    }

    func move(from: IndexSet, to: Int) async {
        var next = rules
        next.move(fromOffsets: from, toOffset: to)
        rules = next
        do { try await engine.store.reorder(next.map(\.id)) } catch { show(error) }
    }

    func setEnabled(_ id: UUID, _ on: Bool) async {
        guard var r = rules.first(where: { $0.id == id }) else { return }
        r.enabled = on
        await save(r)
    }

    func saveSettings(_ s: ThunderSettings) async {
        settings = s
        do { try await engine.store.setSettings(s) } catch { show(error) }
        await ThunderAutomation.shared.refresh()
    }

    /// Starts a run for a previewed plan and shows it.
    func start(_ plan: ThunderPlan, title: String? = nil) async {
        let handle = await engine.execute(plan, title: title)
        activeRun = ThunderRunSession(handle: handle, title: title ?? plan.title, total: plan.ops.count) { [weak self] in
            await self?.didFinishRun()
        }
    }

    func start(_ handle: ThunderRunHandle, title: String, total: Int) {
        activeRun = ThunderRunSession(handle: handle, title: title, total: total) { [weak self] in
            await self?.didFinishRun()
        }
    }

    private func didFinishRun() async {
        rules = await engine.store.rules()
        await refreshRuns()
    }

    func undo(_ id: UUID) async {
        do {
            let r = try await engine.undo(id)
            notice = r.failed == 0 ? "Undid \(ThunderFormat.items(r.undone))."
                                   : "Undid \(r.undone), \(r.failed) couldn't be undone. \(r.messages.first ?? "")"
            await refreshRuns()
        } catch { show(error) }
    }

    func redo(_ run: ThunderRunInfo) async {
        do {
            let handle = try await engine.redo(run.id)
            start(handle, title: "Redo: \(run.title)", total: run.total)
        } catch { show(error) }
    }

    func resume(_ run: ThunderJournal.Interrupted) async {
        do {
            let handle = try await engine.resume(run)
            interrupted.removeAll { $0.id == run.id }
            start(handle, title: "Finish: \(run.info.title)", total: run.inFlight.count + run.notStarted.count)
        } catch { show(error) }
    }

    func rollback(_ run: ThunderJournal.Interrupted) async {
        do {
            let r = try await engine.rollback(run)
            interrupted.removeAll { $0.id == run.id }
            notice = "Rolled back \(ThunderFormat.items(r.undone))."
            await refreshRuns()
        } catch { show(error) }
    }

    func dismissInterrupted(_ run: ThunderJournal.Interrupted) { interrupted.removeAll { $0.id == run.id } }

    /// .thunder file opened in place (`fromRoot`) or picked inside Thunder.
    func importRules(_ url: URL, fromRoot: Bool = false) async {
        var text: String
        do {
            let added = try await engine.store.importRules(from: url)
            rules = await engine.store.rules()
            text = added.isEmpty ? "No rules in that file."
                                 : "Imported \(added.count) rule\(added.count == 1 ? "" : "s"). They're off until you preview them in Library ▸ Thunder."
        } catch {
            let te = error as? ThunderError
            text = [te?.errorDescription ?? error.localizedDescription, te?.recoverySuggestion].compactMap { $0 }.joined(separator: "\n\n")
        }
        if fromRoot { rootNotice = text } else { notice = text }
    }

    func show(_ error: Error) {
        let te = error as? ThunderError
        errorText = [te?.errorDescription ?? error.localizedDescription, te?.recoverySuggestion]
            .compactMap { $0 }.joined(separator: "\n\n")
    }
}

// MARK: - Run session

@MainActor
@Observable
final class ThunderRunSession: Identifiable {
    let id: UUID
    let title: String
    var progress: ThunderProgress?
    var log: [ThunderLogLine] = []
    var result: ThunderRunResult?
    var paused = false
    let total: Int

    @ObservationIgnored private let handle: ThunderRunHandle
    @ObservationIgnored private var listener: Task<Void, Never>?

    init(handle: ThunderRunHandle, title: String, total: Int, onFinish: @escaping @MainActor () async -> Void) {
        self.handle = handle
        self.id = handle.runID
        self.title = title
        self.total = total
        listener = Task { [weak self] in
            for await p in handle.progress {
                guard let self else { return }
                self.progress = p
                self.log.append(contentsOf: p.log)
                if self.log.count > 300 { self.log.removeFirst(self.log.count - 300) }
            }
            let r = await handle.result.value
            self?.result = r
            await onFinish()
        }
    }

    var isFinished: Bool { result != nil }
    var fraction: Double { result != nil ? 1 : (progress?.fraction ?? 0) }

    func togglePause() {
        if paused { handle.control.resume() } else { handle.control.pause() }
        paused.toggle()
    }

    func cancel() { handle.control.cancel() }
}

// MARK: - Root alerts (.thunder import, errors)

struct ThunderRootAlerts: ViewModifier {
    @State private var model = ThunderModel.shared

    func body(content: Content) -> some View {
        content
            .alert("Thunder", isPresented: Binding(get: { model.rootNotice != nil }, set: { if !$0 { model.rootNotice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(model.rootNotice ?? "") }
    }
}

extension View {
    /// Shows Thunder notices (e.g. after opening a .thunder file) anywhere in the app.
    func thunderRootAlerts() -> some View { modifier(ThunderRootAlerts()) }
}
