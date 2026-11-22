//
//  ThunderAutomation.swift
//  Triggers: on-import (event bus), folder watch (vnode source + debounce, foreground only, plus a
//  rescan on launch / foreground), scheduled (BGTaskScheduler, best effort). Manual runs and
//  Shortcuts go through ThunderEngine directly.
//
//  Safety: an automation only runs a rule that has had a confirmed (previewed) run, never a rule
//  whose action trashes files while "Confirm destructive" is on, and never ops that need a
//  decision ("Ask"). Those are listed in `attention` for the UI instead.
//
//  Info.plist: BGTaskSchedulerPermittedIdentifiers must contain
//  "$(PRODUCT_BUNDLE_IDENTIFIER).thunder.maintenance", and UIBackgroundModes must contain
//  "processing".
//

import Foundation
import UIKit
import BackgroundTasks
import Observation

@MainActor
@Observable
final class ThunderAutomation {
    static let shared = ThunderAutomation()

    nonisolated static var taskIdentifier: String {
        (Bundle.main.bundleIdentifier ?? "com.rs.grim") + ".thunder.maintenance"
    }

    /// Automations that were held back and why (newest first, max 20).
    private(set) var attention: [String] = []
    private(set) var lastAutomaticRun: ThunderRunResult?
    private(set) var running = false

    @ObservationIgnored private let engine: ThunderEngine
    @ObservationIgnored private var started = false
    @ObservationIgnored private var busTask: Task<Void, Never>?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    @ObservationIgnored private var watchers: [String: LibraryFolderWatcher] = [:]
    @ObservationIgnored private var debounce: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingImports: [String: (dir: URL, urls: [URL])] = [:]

    init(engine: ThunderEngine = .shared) {
        self.engine = engine
    }

    // MARK: Lifecycle

    /// Call once after launch (after `registerBackgroundTasks()`).
    func start() {
        guard !started else { return }
        started = true
        let stream = ThunderEventBus.shared.stream()
        busTask = Task { [weak self] in
            for await event in stream {
                self?.handle(event)
            }
        }
        activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        Task { await refresh() }
    }

    func stop() {
        busTask?.cancel()
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
        for w in watchers.values { w.stop() }
        watchers.removeAll()
        started = false
    }

    /// Re-arms folder watchers, runs due scheduled rules and a catch-up pass for watched folders.
    func refresh() async {
        let settings = await engine.store.settings()
        let rules = await engine.store.rules()
        guard settings.automationEnabled else {
            for w in watchers.values { w.stop() }
            watchers.removeAll()
            return
        }
        ThunderScopes.revalidate()
        rearmWatchers(rules)
        await runDueScheduled()
        let watched = rules.filter { $0.enabled && $0.trigger == .folderWatch }
        if !watched.isEmpty { await runAutomatically(watched, context: .library(), only: nil, reason: "Folder watch") }
        Self.scheduleBackgroundTask(rules)
    }

    private func note(_ text: String) {
        attention.insert(text, at: 0)
        if attention.count > 20 { attention.removeLast(attention.count - 20) }
        ThunderLog.automation.notice("\(text, privacy: .public)")
    }

    func clearAttention() { attention.removeAll() }

    // MARK: Events

    private func handle(_ event: ThunderEvent) {
        // Only real imports (Import Files, Mac Drop, Wi-Fi, share sheet) trigger "On Import" rules;
        // new empty files / folders the user creates by hand don't.
        if case .imported(let urls, let dir) = event { queueImport(urls, into: dir) }
    }

    private func queueImport(_ urls: [URL], into dir: URL) {
        let key = ThunderNaming.key(dir)
        var entry = pendingImports[key] ?? (dir: dir, urls: [])
        entry.urls += urls
        pendingImports[key] = entry
        debounce[key]?.cancel()
        debounce[key] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_500))
            guard !Task.isCancelled else { return }
            await self?.flushImport(key)
        }
    }

    private func flushImport(_ key: String) async {
        guard let entry = pendingImports.removeValue(forKey: key) else { return }
        let rules = await engine.store.rules().filter { $0.enabled && $0.trigger == .onImport }
        guard !rules.isEmpty, await engine.store.settings().automationEnabled else { return }
        await runAutomatically(rules, context: ThunderContext(folder: entry.dir),
                               only: entry.urls.isEmpty ? nil : entry.urls, reason: "Import")
    }

    // MARK: Folder watch

    private func rearmWatchers(_ rules: [ThunderRule]) {
        let watched = rules.filter { $0.enabled && $0.trigger == .folderWatch && $0.hasRunOnce }
        let (resolved, _) = engine.resolve(watched, context: .library())
        var wanted: [String: URL] = [:]
        for rr in resolved { for r in rr.roots { wanted[ThunderNaming.key(r)] = r } }
        for (k, w) in watchers where wanted[k] == nil { w.stop(); watchers[k] = nil }
        for (k, url) in wanted where watchers[k] == nil {
            let w = LibraryFolderWatcher()
            w.onChange = { [weak self] in
                Task { @MainActor in self?.folderChanged(url) }
            }
            w.start(url)
            watchers[k] = w
        }
    }

    private func folderChanged(_ url: URL) {
        let key = "watch:" + ThunderNaming.key(url)
        debounce[key]?.cancel()
        debounce[key] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            let rules = await self.engine.store.rules().filter { $0.enabled && $0.trigger == .folderWatch }
            await self.runAutomatically(rules, context: ThunderContext(folder: url), only: nil, reason: "Folder watch")
        }
    }

    // MARK: Scheduled

    func runDueScheduled() async {
        let rules = await engine.store.rules()
        var due: [ThunderRule] = []
        for r in rules where r.enabled {
            guard case .scheduled(let hours) = r.trigger else { continue }
            let last = await engine.store.lastScheduledRun(r.id) ?? r.lastRun ?? .distantPast
            if Date().timeIntervalSince(last) >= Double(max(hours, 1)) * 3_600 { due.append(r) }
        }
        guard !due.isEmpty else { return }
        await runAutomatically(due, context: .library(), only: nil, reason: "Schedule")
    }

    // MARK: Guarded run

    private func runAutomatically(_ rules: [ThunderRule], context: ThunderContext, only: [URL]?, reason: String) async {
        let settings = await engine.store.settings()
        var allowed: [ThunderRule] = []
        for r in rules {
            if !r.hasRunOnce {
                note("\(reason): “\(r.name)” waits for its first run. Preview and run it once in Thunder.")
            } else if settings.confirmDestructive && r.hasDestructiveAction {
                note("\(reason): “\(r.name)” moves files to Trash, so it only runs when you start it.")
            } else {
                allowed.append(r)
            }
        }
        guard !allowed.isEmpty, !running else { return }
        running = true
        defer { running = false }
        do {
            var plan = try await engine.plan(allowed, context: context, only: only)
            let held = plan.ops.filter { $0.conflict == .needsDecision }.count
            if held > 0 { note("\(reason): \(held) item\(held == 1 ? "" : "s") need a decision. Open the rule's preview.") }
            plan.ops = plan.ops.filter { $0.conflict != .needsDecision }
            guard !plan.isEmpty else { return }
            if plan.fileCount >= settings.confirmThreshold {
                note("\(reason): \(plan.fileCount) files would change. Large automatic runs need your confirmation in Thunder.")
                return
            }
            let handle = await engine.execute(plan, title: "\(reason): \(plan.title)")
            let result = await handle.result.value
            lastAutomaticRun = result
            if result.failed > 0 { note("\(reason): \(result.failed) item\(result.failed == 1 ? "" : "s") failed in “\(plan.title)”. See History.") }
        } catch {
            let te = ThunderError.wrap(error, path: context.folder)
            note("\(reason): \(te.errorDescription ?? "couldn't run")")
        }
    }

    // MARK: Background tasks

    /// Must run before the app finishes launching (App.init or application(_:didFinishLaunchingWithOptions:)).
    nonisolated static func registerBackgroundTasks() {
        let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            handleBackground(task)
        }
        if !ok { ThunderLog.automation.error("BG task not registered. Add \(taskIdentifier, privacy: .public) to Info.plist.") }
    }

    private nonisolated final class TaskBox: @unchecked Sendable {
        let task: BGTask
        init(_ task: BGTask) { self.task = task }
    }

    private nonisolated static func handleBackground(_ task: BGTask) {
        let box = TaskBox(task)
        let work = Task { @MainActor in
            let rules = await ThunderEngine.shared.store.rules()
            await ThunderAutomation.shared.runDueScheduled()
            scheduleBackgroundTask(rules)
            box.task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = {
            // Each op is journaled with fsync, so cancelling leaves a consistent, undoable run.
            work.cancel()
            box.task.setTaskCompleted(success: false)
        }
    }

    nonisolated static func scheduleBackgroundTask(_ rules: [ThunderRule]) {
        let hours = rules.compactMap { r -> Int? in
            guard r.enabled, r.hasRunOnce, case .scheduled(let h) = r.trigger else { return nil }
            return max(h, 1)
        }.min()
        guard let hours else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
            return
        }
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = false
        request.earliestBeginDate = Date().addingTimeInterval(Double(hours) * 3_600)
        do { try BGTaskScheduler.shared.submit(request) }
        catch { ThunderLog.automation.notice("BG task not scheduled: \(error.localizedDescription, privacy: .public)") }
    }
}
