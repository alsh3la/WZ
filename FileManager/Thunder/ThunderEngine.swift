//
//  ThunderEngine.swift
//  Facade the UI, automations and App Intents use: resolve scopes → scan → enrich → plan →
//  execute, plus live match counts, duplicates, undo / redo and crash recovery.
//
//  Concurrency: the engine is a Sendable value holder. Scanning runs in a detached utility task
//  (ThunderFileIndex), metadata in the index actor, disk writes in ThunderFileOps, history in
//  ThunderJournal. Nothing here touches the MainActor.
//

import Foundation

nonisolated final class ThunderEngine: Sendable {
    static let shared = ThunderEngine()

    let index: ThunderFileIndex
    let ops: ThunderFileOps
    let journal: ThunderJournal
    let store: ThunderStore
    let executor: ThunderExecutor
    private let watcher: Task<Void, Never>

    init(index: ThunderFileIndex = ThunderFileIndex(), ops: ThunderFileOps = ThunderFileOps(),
         journal: ThunderJournal = ThunderJournal(), store: ThunderStore = .shared) {
        self.index = index
        self.ops = ops
        self.journal = journal
        self.store = store
        self.executor = ThunderExecutor(ops: ops, journal: journal)
        let bus = ThunderEventBus.shared.stream()
        watcher = Task.detached(priority: .utility) { [index] in
            for await event in bus {
                for folder in event.folders { await index.invalidate(under: folder) }
                if case .created(let urls) = event { await index.invalidate(urls) }
                if case .deleted(let urls) = event { await index.invalidate(urls) }
            }
        }
    }

    deinit { watcher.cancel() }

    // MARK: Scopes

    func resolve(_ rules: [ThunderRule], context: ThunderContext) -> (rules: [ThunderResolvedRule], warnings: [String]) {
        let g = ThunderScopeGuard.current()
        var out: [ThunderResolvedRule] = []
        var warnings: [String] = []
        for r in rules where r.enabled {
            var roots: [URL] = []
            for s in r.scopes {
                if let u = ThunderScopes.resolve(s, context: context, within: g) { roots.append(u) }
                else { warnings.append("“\(r.name)”: \(s.title) isn't available.") }
            }
            if !roots.isEmpty { out.append(ThunderResolvedRule(rule: r, roots: roots)) }
        }
        return (out, warnings)
    }

    /// Union of roots; a root inside a recursive root is dropped (no file is scanned twice).
    static func scanRoots(_ rules: [ThunderResolvedRule]) -> [ThunderScanRoot] {
        var byPath: [String: ThunderScanRoot] = [:]
        for rr in rules {
            for r in rr.roots {
                let k = ThunderNaming.key(r)
                let recursive = (byPath[k]?.recursive ?? false) || rr.rule.recursive
                byPath[k] = ThunderScanRoot(url: r, recursive: recursive)
            }
        }
        let sorted = byPath.values.sorted { $0.url.path.count < $1.url.path.count }
        var kept: [ThunderScanRoot] = []
        for root in sorted {
            let k = ThunderNaming.key(root.url)
            let covered = kept.contains { $0.recursive && k.hasPrefix(ThunderNaming.key($0.url) + "/") }
            if !covered { kept.append(root) }
        }
        return kept
    }

    // MARK: Planning

    nonisolated struct PlanProgress: Sendable {
        var scanned: Int
        var stage: String
    }

    /// Dry run. `only` limits planning to these items (selection, on-import).
    func plan(_ rules: [ThunderRule], context: ThunderContext, only: [URL]? = nil,
              progress: (@Sendable (PlanProgress) -> Void)? = nil) async throws -> ThunderPlan {
        let (resolved, warnings) = resolve(rules, context: context)
        guard !resolved.isEmpty else {
            var p = ThunderPlan(title: rules.first?.name ?? "Thunder", ruleIDs: rules.map(\.id), ops: [])
            p.warnings = warnings.isEmpty ? ["No enabled rule has an available folder."] : warnings
            return p
        }
        let roots = Self.scanRoots(resolved)
        let needs = resolved.reduce(into: ThunderMetadataNeeds()) { $0.formUnion($1.rule.needs) }
        var env = ThunderPlanEnvironment(libraryRoot: ThunderPaths.documents, scopeGuard: .current())

        if resolved.contains(where: { $0.rule.condition.usesDuplicates }) {
            progress?(PlanProgress(scanned: 0, stage: "Finding duplicates"))
            var all: [ThunderFileFacts] = []
            for try await chunk in index.scan(roots) { all += chunk }
            let groups = try ThunderDuplicateFinder.find(all, strategy: .oldest)
            env.duplicates = ThunderDuplicateFinder.duplicateKeys(groups)
        }

        let besideExts = Set(resolved.flatMap { rr in
            rr.rule.actions.flatMap { a -> [String] in
                if case .moveBesideMatch(let exts) = a { return exts.map { $0.lowercased() } }
                return []
            }
        })
        if !besideExts.isEmpty {
            progress?(PlanProgress(scanned: 0, stage: "Finding matches"))
            for try await chunk in index.scan(roots) {
                for f in chunk where besideExts.contains(f.ext.lowercased()) {
                    env.siblings[f.baseName.lowercased()] = f.url.deletingLastPathComponent()
                }
            }
        }

        var planner = ThunderPlanner(rules: resolved, env: env)
        var scanned = 0
        for try await chunk in index.scan(roots, only: only) {
            try Task.checkCancellation()
            let facts = await index.enrich(chunk, needs: needs)
            planner.add(facts)
            scanned += chunk.count
            progress?(PlanProgress(scanned: scanned, stage: "Scanning"))
        }
        var plan = planner.finish()
        plan.warnings = warnings + plan.warnings
        return plan
    }

    /// Live "N files match" for the editor (condition only, no planning). Cancellable.
    func matchCount(_ rule: ThunderRule, context: ThunderContext) async throws -> (matched: Int, scanned: Int) {
        let (resolved, _) = resolve([rule], context: context)
        guard let rr = resolved.first else { return (0, 0) }
        let roots = Self.scanRoots([rr])
        var dupes = Set<String>()
        if rule.condition.usesDuplicates {
            var all: [ThunderFileFacts] = []
            for try await chunk in index.scan(roots) { all += chunk }
            dupes = ThunderDuplicateFinder.duplicateKeys(try ThunderDuplicateFinder.find(all, strategy: .oldest))
        }
        let matcher = ThunderMatcher(duplicates: dupes)
        var matched = 0, scanned = 0
        for try await chunk in index.scan(roots) {
            try Task.checkCancellation()
            let facts = await index.enrich(chunk, needs: rule.condition.needs)
            for f in facts where ThunderPlanner.root(of: rr, for: f.url) != nil {
                scanned += 1
                if matcher.matches(rule.condition, f) { matched += 1 }
            }
        }
        return (matched, scanned)
    }

    // MARK: Running

    /// Executes a (previewed) plan. When it finishes without a fatal error the rules are marked as
    /// run once (so automations may use them) and the Library is told to refresh.
    func execute(_ plan: ThunderPlan, title: String? = nil) async -> ThunderRunHandle {
        let settings = await store.settings()
        let options = ThunderRunOptions(title: title, stopOnError: settings.stopOnError,
                                        throttleOnLowPower: settings.throttleOnLowPower)
        let handle = executor.start(plan, options: options)
        let store = self.store
        let journal = self.journal
        Task.detached(priority: .utility) {
            let result = await handle.result.value
            if result.state != .failed { try? await store.markRan(plan.ruleIDs) }
            await journal.prune(maxRuns: settings.retentionRuns, maxDays: settings.retentionDays)
            await MainActor.run {
                NotificationCenter.default.post(name: Notification.Name("FileDownloaded"), object: nil)
            }
        }
        return handle
    }

    /// Plans and runs in one step (automations, Shortcuts). Returns nil when there was nothing to do.
    func runNow(_ rules: [ThunderRule], context: ThunderContext, only: [URL]? = nil) async throws -> ThunderRunResult? {
        let plan = try await self.plan(rules, context: context, only: only)
        guard !plan.isEmpty else { return nil }
        let handle = await execute(plan)
        return await handle.result.value
    }

    // MARK: Duplicates

    func findDuplicates(in roots: [URL], strategy: ThunderKeepStrategy,
                        progress: (@Sendable (ThunderDuplicateProgress) -> Void)? = nil) async throws -> [ThunderDuplicateGroup] {
        let g = ThunderScopeGuard.current()
        let scanRoots = roots.filter { g.contains($0) }.map { ThunderScanRoot(url: $0, recursive: true) }
        var all: [ThunderFileFacts] = []
        for try await chunk in index.scan(scanRoots) {
            all += chunk
            progress?(ThunderDuplicateProgress(stage: .scanning, done: all.count, total: 0))
        }
        let facts = all
        return try await Task.detached(priority: .utility) {
            try ThunderDuplicateFinder.find(facts, strategy: strategy, progress: progress)
        }.value
    }

    // MARK: History

    func runs() async -> [ThunderRunInfo] { await journal.runs() }

    func undo(_ runID: UUID) async throws -> ThunderUndoResult {
        let r = try await executor.undo(runID)
        await MainActor.run { NotificationCenter.default.post(name: Notification.Name("FileDownloaded"), object: nil) }
        return r
    }

    func redo(_ runID: UUID) async throws -> ThunderRunHandle {
        let settings = await store.settings()
        return try await executor.redo(runID, options: ThunderRunOptions(stopOnError: settings.stopOnError,
                                                                           throttleOnLowPower: settings.throttleOnLowPower))
    }

    /// Call once at launch. Marks runs a previous launch left running as interrupted.
    func recoverInterrupted() async -> [ThunderJournal.Interrupted] {
        let settings = await store.settings()
        await journal.prune(maxRuns: settings.retentionRuns, maxDays: settings.retentionDays)
        do { return try await journal.recoverInterrupted() }
        catch {
            ThunderLog.journal.error("Recovery failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func resume(_ run: ThunderJournal.Interrupted) async throws -> ThunderRunHandle {
        try await executor.resume(run)
    }

    func rollback(_ run: ThunderJournal.Interrupted) async throws -> ThunderUndoResult {
        try await executor.rollback(run)
    }
}
