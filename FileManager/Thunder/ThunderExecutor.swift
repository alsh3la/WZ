//
//  ThunderExecutor.swift
//  Runs a plan with progress (AsyncStream, ~10 Hz), pause / resume / cancel, a journal checkpoint
//  per op, continue-or-stop on errors, and per-op results. Also: undo, redo, and crash recovery
//  (finish or roll back an interrupted run).
//

import Foundation
import os

// MARK: - Control & progress

nonisolated final class ThunderRunControl: Sendable {
    private nonisolated struct State: Sendable {
        var paused = false
        var cancelled = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    init() {}

    func pause()  { state.withLock { $0.paused = true } }
    func resume() { state.withLock { $0.paused = false } }
    func cancel() { state.withLock { $0.cancelled = true; $0.paused = false } }
    var isPaused: Bool { state.withLock { $0.paused } }
    var isCancelled: Bool { state.withLock { $0.cancelled } }

    func waitWhilePaused() async {
        while isPaused && !isCancelled && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(120))
        }
    }
}

nonisolated struct ThunderLogLine: Hashable, Sendable, Identifiable {
    var id = UUID()
    var time = Date()
    var symbol: String
    var text: String
    var isError: Bool = false
}

nonisolated struct ThunderProgress: Sendable {
    var runID: UUID
    var completed: Int
    var total: Int
    var succeeded: Int
    var failed: Int
    var skipped: Int
    var bytesDone: Int64
    var bytesTotal: Int64
    var current: String?
    /// Lines since the previous update.
    var log: [ThunderLogLine]
    var paused: Bool

    var fraction: Double { total == 0 ? 1 : min(1, Double(completed) / Double(total)) }
}

nonisolated struct ThunderOpResult: Hashable, Sendable {
    nonisolated enum Status: String, Hashable, Sendable { case done, failed, skipped }
    var opID: UUID
    var status: Status
    var message: String?
}

nonisolated struct ThunderRunResult: Hashable, Sendable {
    var runID: UUID
    var title: String
    var state: ThunderRunInfo.State
    var succeeded: Int
    var failed: Int
    var skipped: Int
    var bytes: Int64
    var duration: TimeInterval
    var results: [ThunderOpResult]
    var firstError: String?
}

nonisolated struct ThunderRunOptions: Sendable {
    var title: String? = nil
    var stopOnError = false
    var throttleOnLowPower = true
    var parent: UUID? = nil

    init(title: String? = nil, stopOnError: Bool = false, throttleOnLowPower: Bool = true, parent: UUID? = nil) {
        self.title = title
        self.stopOnError = stopOnError
        self.throttleOnLowPower = throttleOnLowPower
        self.parent = parent
    }
}

nonisolated struct ThunderUndoResult: Hashable, Sendable {
    var undone: Int
    var failed: Int
    var messages: [String]
}

nonisolated struct ThunderRunHandle: Sendable {
    let runID: UUID
    let control: ThunderRunControl
    let progress: AsyncStream<ThunderProgress>
    let result: Task<ThunderRunResult, Never>
}

// MARK: - Executor

nonisolated struct ThunderExecutor: Sendable {
    let ops: ThunderFileOps
    let journal: ThunderJournal

    init(ops: ThunderFileOps, journal: ThunderJournal) {
        self.ops = ops
        self.journal = journal
    }

    func start(_ plan: ThunderPlan, options: ThunderRunOptions = ThunderRunOptions()) -> ThunderRunHandle {
        let control = ThunderRunControl()
        let runID = UUID()
        let (stream, cont) = AsyncStream<ThunderProgress>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let me = self
        let task = Task.detached(priority: .utility) { () -> ThunderRunResult in
            let r = await me.run(plan, runID: runID, options: options, control: control, progress: cont)
            cont.finish()
            return r
        }
        return ThunderRunHandle(runID: runID, control: control, progress: stream, result: task)
    }

    // MARK: Run

    func run(_ plan: ThunderPlan, runID: UUID, options: ThunderRunOptions, control: ThunderRunControl,
             progress cont: AsyncStream<ThunderProgress>.Continuation?) async -> ThunderRunResult {
        let started = Date()
        let title = options.title ?? plan.title
        let all = plan.ops
        await ops.refreshScopes()

        let info = ThunderRunInfo(id: runID, title: title, ruleIDs: plan.ruleIDs, started: started, finished: nil,
                                  state: .running, total: all.filter { !$0.isTempHop }.count, parent: options.parent)
        do {
            try await journal.begin(info, plan: plan)
        } catch {
            let message = (error as? ThunderError)?.errorDescription ?? error.localizedDescription
            ThunderLog.engine.error("Run not started, journal unavailable: \(message, privacy: .public)")
            return ThunderRunResult(runID: runID, title: title, state: .failed, succeeded: 0, failed: 0, skipped: all.count,
                                    bytes: 0, duration: 0, results: [], firstError: message)
        }

        var blocked = Set<String>()
        var openHops: [String: (tmp: URL, original: URL)] = [:]
        var results: [ThunderOpResult] = []
        results.reserveCapacity(all.count)
        var succeeded = 0, failed = 0, skipped = 0
        var bytes: Int64 = 0
        var state: ThunderRunInfo.State = .completed
        var firstError: String?
        var pending: [ThunderLogLine] = []
        var lastEmit = ContinuousClock.now
        let bytesTotal = plan.totalBytes

        func emit(_ i: Int, current: String?, force: Bool = false) {
            guard let cont else { return }
            let now = ContinuousClock.now
            guard force || now - lastEmit >= .milliseconds(100) else { return }
            lastEmit = now
            cont.yield(ThunderProgress(runID: runID, completed: i, total: all.count, succeeded: succeeded, failed: failed,
                                       skipped: skipped, bytesDone: bytes, bytesTotal: bytesTotal, current: current,
                                       log: pending, paused: control.isPaused))
            pending.removeAll()
        }

        for (i, op) in all.enumerated() {
            if control.isPaused {
                emit(i, current: nil, force: true)
                await control.waitWhilePaused()
            }
            if control.isCancelled || Task.isCancelled { state = .cancelled; break }

            if !op.enabled || blocked.contains(op.chainKey) {
                blocked.insert(op.chainKey)
                if !op.isTempHop { skipped += 1 }
                try? await journal.skipped(runID, op, op.enabled ? "An earlier step for this file didn't complete." : "Turned off")
                results.append(ThunderOpResult(opID: op.id, status: .skipped, message: nil))
                emit(i + 1, current: op.source.lastPathComponent)
                continue
            }

            do {
                try await journal.intent(runID, op)
            } catch {
                state = .failed
                firstError = (error as? ThunderError)?.errorDescription ?? error.localizedDescription
                break
            }

            do {
                let outcome = try await perform(op)
                if op.isTempHop, let dst = op.destination {
                    openHops[op.chainKey] = (dst, op.source)
                } else if let hop = openHops[op.chainKey], ThunderNaming.key(hop.tmp) == ThunderNaming.key(op.source) {
                    openHops[op.chainKey] = nil
                }
                do { try await journal.done(runID, outcome) }
                catch {
                    state = .failed
                    firstError = (error as? ThunderError)?.errorDescription ?? error.localizedDescription
                    if !op.isTempHop { succeeded += 1 }
                    break
                }
                if !op.isTempHop {
                    succeeded += 1
                    if op.kind == .move || op.kind == .copy { bytes += op.size }
                    pending.append(ThunderLogLine(symbol: symbol(op), text: line(op)))
                }
                results.append(ThunderOpResult(opID: op.id, status: .done, message: nil))
            } catch {
                let te = ThunderError.wrap(error, path: op.source)
                if te == .cancelled {
                    try? await journal.failed(runID, op, te.errorDescription ?? "Cancelled")
                    state = .cancelled
                    break
                }
                failed += 1
                blocked.insert(op.chainKey)
                let text = te.errorDescription ?? "Failed"
                firstError = firstError ?? text
                try? await journal.failed(runID, op, text)
                results.append(ThunderOpResult(opID: op.id, status: .failed, message: text))
                pending.append(ThunderLogLine(symbol: "exclamationmark.triangle.fill",
                                              text: "\(op.source.lastPathComponent): \(text)", isError: true))
                ThunderLog.engine.error("Op failed: \(text, privacy: .public)")
                if let hop = openHops.removeValue(forKey: op.chainKey) {
                    _ = try? await ops.moveBack(hop.tmp, to: hop.original)
                }
                if options.stopOnError { state = .partial; break }
            }

            if options.throttleOnLowPower && ProcessInfo.processInfo.isLowPowerModeEnabled {
                try? await Task.sleep(for: .milliseconds(20))
            }
            emit(i + 1, current: op.source.lastPathComponent)
        }

        // Never leave a file under a hidden temp name.
        for (_, hop) in openHops {
            _ = try? await ops.moveBack(hop.tmp, to: hop.original)
        }

        if state == .completed && failed > 0 { state = .partial }
        if state == .cancelled { skipped += max(0, all.count - results.count) }
        try? await journal.end(runID, state: state, succeeded: succeeded, failed: failed, skipped: skipped, bytes: bytes)
        emit(all.count, current: nil, force: true)
        let result = ThunderRunResult(runID: runID, title: title, state: state, succeeded: succeeded, failed: failed,
                                      skipped: skipped, bytes: bytes, duration: Date().timeIntervalSince(started),
                                      results: results, firstError: firstError)
        ThunderEventBus.shared.post(.runFinished(runID: runID, changed: touchedFolders(all, results)))
        ThunderLog.engine.info("Run \(state.rawValue, privacy: .public): \(succeeded) ok, \(failed) failed, \(skipped) skipped")
        return result
    }

    private func touchedFolders(_ ops: [ThunderPlannedOp], _ results: [ThunderOpResult]) -> [URL] {
        let done = Set(results.filter { $0.status == .done }.map(\.opID))
        var out = Set<URL>()
        for o in ops where done.contains(o.id) {
            out.insert(o.source.deletingLastPathComponent())
            if let d = o.destination { out.insert(d.deletingLastPathComponent()) }
        }
        return Array(out)
    }

    private func symbol(_ op: ThunderPlannedOp) -> String {
        switch op.kind {
        case .move:         return op.isRename ? "pencil" : "arrow.right"
        case .copy:         return "doc.on.doc"
        case .trash:        return "trash"
        case .tag:          return "tag"
        case .extract:      return "archivebox"
        case .createFolder: return "folder.badge.plus"
        case .setDates:     return "calendar"
        }
    }

    private func line(_ op: ThunderPlannedOp) -> String {
        let name = op.source.lastPathComponent
        switch op.kind {
        case .move:
            guard let d = op.destination else { return name }
            return op.isRename ? "\(name) → \(d.lastPathComponent)" : "\(name) → \(d.deletingLastPathComponent().lastPathComponent)"
        case .copy:         return "\(name) copied to \(op.destination?.deletingLastPathComponent().lastPathComponent ?? "")"
        case .trash:        return "\(name) moved to Trash"
        case .tag:          return op.tagsAdd.isEmpty && op.tagsRemove.isEmpty ? name : "\(name) tagged"
        case .extract:      return "\(name) extracted"
        case .createFolder: return "Created \(op.source.lastPathComponent)"
        case .setDates:     return "\(name) dates set"
        }
    }

    // MARK: One op

    func perform(_ op: ThunderPlannedOp) async throws -> ThunderOpOutcome {
        try Task.checkCancellation()
        var out = ThunderOpOutcome(opID: op.id)
        switch op.kind {
        case .move:
            guard let dst = op.destination else { throw ThunderError.invalidName(op.source.lastPathComponent) }
            let r = try await ops.move(op.source, to: dst, replace: op.replaceExisting)
            out.finalURL = r.url
            out.displaced = r.displaced
        case .copy:
            guard let dst = op.destination else { throw ThunderError.invalidName(op.source.lastPathComponent) }
            let r = try await ops.copy(op.source, to: dst, replace: op.replaceExisting)
            out.finalURL = r.url
            out.displaced = r.displaced
        case .trash:
            out.trash = try await ops.trash(op.source)
        case .tag:
            let prev = await ops.tags(op.source)
            var next = prev.filter { t in !op.tagsRemove.contains { $0.caseInsensitiveCompare(t) == .orderedSame } }
            for t in op.tagsAdd where !next.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) {
                next.append(t)
            }
            if next != prev { try await ops.setTags(op.source, next) }
            out.previousTags = prev
            out.finalURL = op.source
        case .setDates:
            let prev = await ops.dates(op.source)
            try await ops.setDates(op.source, created: op.newCreated, modified: op.newModified)
            out.previousCreated = prev.created
            out.previousModified = prev.modified
            out.finalURL = op.source
        case .extract:
            guard let dst = op.destination else { throw ThunderError.invalidName(op.source.lastPathComponent) }
            out.finalURL = try await ops.extract(op.source, to: dst)
            if op.trashArchive {
                do { out.archiveTrash = try await ops.trash(op.source) }
                catch { ThunderLog.engine.error("Extracted, but the archive couldn't be trashed") }
            }
        case .createFolder:
            guard let dst = op.destination else { throw ThunderError.invalidName(op.source.lastPathComponent) }
            out.createdFolder = try await ops.createFolder(dst)
            out.finalURL = dst
        }
        if let s = op.stamp { await ops.stamp(s, op.ruleFingerprint) }
        if op.stampSource { await ops.stamp(op.source, op.ruleFingerprint) }
        return out
    }

    // MARK: Undo / redo

    func undo(_ runID: UUID) async throws -> ThunderUndoResult {
        let done = try await journal.completed(runID)
        guard !done.isEmpty else { return ThunderUndoResult(undone: 0, failed: 0, messages: []) }
        await ops.refreshScopes()
        try await journal.undoBegin(runID)
        var undone = 0, failed = 0
        var messages: [String] = []
        for (op, outcome) in done.reversed() {
            do {
                try await reverse(op, outcome)
                try await journal.undoDone(runID, op.id)
                undone += 1
            } catch {
                failed += 1
                let te = ThunderError.wrap(error, path: outcome.finalURL ?? op.source)
                let text = te.errorDescription ?? "Couldn't undo"
                if messages.count < 10 { messages.append(text) }
                try? await journal.undoFailed(runID, op.id, text)
            }
        }
        try await journal.undoEnd(runID, fullyUndone: failed == 0)
        let folders = done.flatMap { op, o in [op.source.deletingLastPathComponent(), o.finalURL?.deletingLastPathComponent()].compactMap { $0 } }
        ThunderEventBus.shared.post(.runFinished(runID: runID, changed: Array(Set(folders))))
        return ThunderUndoResult(undone: done.filter { !$0.0.isTempHop }.count - failed, failed: failed, messages: messages)
    }

    private func reverse(_ op: ThunderPlannedOp, _ o: ThunderOpOutcome) async throws {
        switch op.kind {
        case .move:
            guard let at = o.finalURL else { return }
            let back = try await ops.moveBack(at, to: op.source)
            if op.stamp != nil { await ops.unstamp(back, op.ruleFingerprint) }
            if let d = o.displaced { _ = try await ops.restore(d) }
        case .copy:
            if let at = o.finalURL, FileManager.default.fileExists(atPath: at.path) { _ = try await ops.trash(at) }
            if let d = o.displaced { _ = try await ops.restore(d) }
            if op.stampSource { await ops.unstamp(op.source, op.ruleFingerprint) }
        case .trash:
            guard let rec = o.trash else { return }
            _ = try await ops.restore(rec)
        case .tag:
            if let prev = o.previousTags { try await ops.setTags(op.source, prev) }
            if op.stamp != nil { await ops.unstamp(op.source, op.ruleFingerprint) }
        case .setDates:
            try await ops.setDates(op.source, created: o.previousCreated, modified: o.previousModified)
            if op.stamp != nil { await ops.unstamp(op.source, op.ruleFingerprint) }
        case .extract:
            if let rec = o.archiveTrash { _ = try await ops.restore(rec) }
            if let at = o.finalURL, FileManager.default.fileExists(atPath: at.path) { _ = try await ops.trash(at) }
        case .createFolder:
            if o.createdFolder, let at = o.finalURL { try await ops.removeFolderIfEmpty(at) }
        }
    }

    /// Replays what an undo reversed, as a new run linked to the original.
    func redo(_ runID: UUID, options: ThunderRunOptions = ThunderRunOptions()) async throws -> ThunderRunHandle {
        guard let info = await journal.run(runID) else { throw ThunderError.journal("Run not found") }
        let ops = try await journal.undoneOps(runID)
        guard !ops.isEmpty else { throw ThunderError.journal("Nothing to redo") }
        var plan = ThunderPlan(title: info.title, ruleIDs: info.ruleIDs, ops: [])
        plan.ops = ops.map { var o = $0; o.id = UUID(); return o }
        var opts = options
        opts.title = "Redo: \(info.title)"
        opts.parent = runID
        let handle = start(plan, options: opts)
        try? await journal.update(runID) { $0.state = .redone }
        return handle
    }

    // MARK: Crash recovery

    /// Writes "done" for in-flight ops that are visibly applied on disk. Returns how many.
    @discardableResult
    func reconcile(_ run: ThunderJournal.Interrupted) async -> Int {
        var n = 0
        let fm = FileManager.default
        for op in run.inFlight {
            var outcome = ThunderOpOutcome(opID: op.id)
            var applied = false
            switch op.kind {
            case .move:
                if let d = op.destination, fm.fileExists(atPath: d.path), !fm.fileExists(atPath: op.source.path) {
                    outcome.finalURL = d
                    applied = true
                }
            case .copy, .extract:
                if let d = op.destination, fm.fileExists(atPath: d.path) {
                    outcome.finalURL = d
                    applied = true
                }
            case .trash:
                if !fm.fileExists(atPath: op.source.path), let rec = Self.findTrashRecord(original: op.source) {
                    outcome.trash = rec
                    applied = true
                }
            case .tag, .setDates, .createFolder:
                applied = false   // safe to run again
            }
            if applied, (try? await journal.reconcile(run.info.id, outcome)) != nil { n += 1 }
        }
        return n
    }

    /// Finishes an interrupted run: in-flight ops not yet applied + ops never started.
    func resume(_ run: ThunderJournal.Interrupted, options: ThunderRunOptions = ThunderRunOptions()) async throws -> ThunderRunHandle {
        await reconcile(run)
        let fresh = try await journal.entries(run.info.id)
        let settled = Set(fresh.filter { $0.kind == .done || $0.kind == .failed || $0.kind == .skipped }.compactMap(\.opID))
        let plan = try await journal.plan(run.info.id)
        let remaining = plan.ops.filter { !settled.contains($0.id) }
        guard !remaining.isEmpty else { throw ThunderError.journal("Nothing left to finish") }
        var opts = options
        opts.title = "Finish: \(run.info.title)"
        opts.parent = run.info.id
        return start(ThunderPlan(title: run.info.title, ruleIDs: run.info.ruleIDs, ops: remaining), options: opts)
    }

    /// Rolls an interrupted run back (undoes everything it finished).
    func rollback(_ run: ThunderJournal.Interrupted) async throws -> ThunderUndoResult {
        await reconcile(run)
        return try await undo(run.info.id)
    }

    /// Finds the trash folder holding an item that used to be at `original`.
    nonisolated static func findTrashRecord(original: URL) -> ThunderTrashRecord? {
        let fm = FileManager.default
        let target = original.standardizedFileURL.path
        let folders = (try? fm.contentsOfDirectory(at: ThunderPaths.trash, includingPropertiesForKeys: [.creationDateKey],
                                                   options: [])) ?? []
        for folder in folders {
            let originURL = folder.appendingPathComponent(".thunder-origin")
            guard let path = try? String(contentsOf: originURL, encoding: .utf8),
                  URL(fileURLWithPath: path).standardizedFileURL.path == target else { continue }
            let item = folder.appendingPathComponent(original.lastPathComponent)
            guard fm.fileExists(atPath: item.path) else { continue }
            return ThunderTrashRecord(folder: folder, item: item, original: original)
        }
        return nil
    }
}
