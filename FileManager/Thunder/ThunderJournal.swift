//
//  ThunderJournal.swift
//  Write-ahead log for runs: Application Support/Thunder/Journal/<run>.jsonl (+ <run>.plan.json).
//
//  Every op writes an "intent" line before it touches disk and a "done"/"failed"/"skipped" line
//  after, each followed by fsync. That gives:
//  • per-run undo / redo (the "done" lines hold what is needed to reverse each op),
//  • crash recovery: a run whose index state is still `running` at launch was interrupted; its
//    plan + log show what finished, what was in flight, and what never started,
//  • retention limits (count and age).
//

import Foundation

nonisolated struct ThunderOpOutcome: Codable, Hashable, Sendable {
    var opID: UUID
    var finalURL: URL?
    var trash: ThunderTrashRecord?
    var displaced: ThunderTrashRecord?
    var archiveTrash: ThunderTrashRecord?
    var previousTags: [String]?
    var previousCreated: Date?
    var previousModified: Date?
    var createdFolder: Bool = false

    init(opID: UUID) { self.opID = opID }
}

nonisolated struct ThunderRunInfo: Codable, Hashable, Identifiable, Sendable {
    nonisolated enum State: String, Codable, Sendable {
        case running, completed, partial, cancelled, failed, crashed, undone, redone

        var title: String {
            switch self {
            case .running:   return "Running"
            case .completed: return "Completed"
            case .partial:   return "Completed with errors"
            case .cancelled: return "Cancelled"
            case .failed:    return "Failed"
            case .crashed:   return "Interrupted"
            case .undone:    return "Undone"
            case .redone:    return "Redone"
            }
        }

        var canUndo: Bool { [.completed, .partial, .cancelled, .crashed, .redone].contains(self) }
    }

    var id: UUID
    var title: String
    var ruleIDs: [UUID]
    var started: Date
    var finished: Date?
    var state: State
    var total: Int
    var succeeded: Int = 0
    var failed: Int = 0
    var skipped: Int = 0
    var bytes: Int64 = 0
    /// Set on redo runs and resume runs.
    var parent: UUID?
}

nonisolated struct ThunderJournalEntry: Codable, Hashable, Sendable {
    nonisolated enum Kind: String, Codable, Sendable {
        case runBegin, intent, done, failed, skipped, runEnd, undoBegin, undoDone, undoFailed, undoEnd
    }

    var seq: Int
    var time: Date
    var kind: Kind
    var opID: UUID?
    var outcome: ThunderOpOutcome?
    var message: String?
}

actor ThunderJournal {
    let directory: URL
    private var handles: [UUID: FileHandle] = [:]
    private var seq: [UUID: Int] = [:]
    private var index: [ThunderRunInfo] = []
    private var loaded = false
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init(directory: URL? = nil) {
        let dir = directory ?? ThunderPaths.support.appendingPathComponent("Journal", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.directory = dir
    }

    private var indexURL: URL { directory.appendingPathComponent("runs.json") }
    private func logURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).jsonl") }
    private func planURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).plan.json") }

    // MARK: Index

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: indexURL) else { return }
        do { index = try decoder.decode([ThunderRunInfo].self, from: data) }
        catch { ThunderLog.journal.error("Run index unreadable: \(error.localizedDescription, privacy: .public)") }
    }

    private func saveIndex() throws {
        do { try encoder.encode(index).write(to: indexURL, options: .atomic) }
        catch { throw ThunderError.journal(error.localizedDescription) }
    }

    func runs() -> [ThunderRunInfo] {
        loadIfNeeded()
        return index.sorted { $0.started > $1.started }
    }

    func run(_ id: UUID) -> ThunderRunInfo? {
        loadIfNeeded()
        return index.first { $0.id == id }
    }

    func update(_ id: UUID, _ change: @Sendable (inout ThunderRunInfo) -> Void) throws {
        loadIfNeeded()
        guard let i = index.firstIndex(where: { $0.id == id }) else { return }
        change(&index[i])
        try saveIndex()
    }

    // MARK: Writing

    func begin(_ info: ThunderRunInfo, plan: ThunderPlan) throws {
        loadIfNeeded()
        do {
            try encoder.encode(plan).write(to: planURL(info.id), options: .atomic)
            let url = logURL(info.id)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let h = try FileHandle(forWritingTo: url)
            try h.seekToEnd()
            handles[info.id] = h
        } catch {
            throw ThunderError.journal(error.localizedDescription)
        }
        index.removeAll { $0.id == info.id }
        index.append(info)
        try saveIndex()
        try append(info.id, .runBegin)
    }

    func intent(_ run: UUID, _ op: ThunderPlannedOp) throws { try append(run, .intent, opID: op.id) }

    func done(_ run: UUID, _ outcome: ThunderOpOutcome) throws {
        try append(run, .done, opID: outcome.opID, outcome: outcome)
    }

    func failed(_ run: UUID, _ op: ThunderPlannedOp, _ message: String) throws {
        try append(run, .failed, opID: op.id, message: message)
    }

    func skipped(_ run: UUID, _ op: ThunderPlannedOp, _ reason: String) throws {
        try append(run, .skipped, opID: op.id, message: reason)
    }

    func end(_ run: UUID, state: ThunderRunInfo.State, succeeded: Int, failed: Int, skipped: Int, bytes: Int64) throws {
        try append(run, .runEnd, message: state.rawValue)
        try? handles[run]?.close()
        handles[run] = nil
        try update(run) {
            $0.state = state
            $0.finished = Date()
            $0.succeeded = succeeded
            $0.failed = failed
            $0.skipped = skipped
            $0.bytes = bytes
        }
    }

    func undoBegin(_ run: UUID) throws {
        try openForAppend(run)
        try append(run, .undoBegin)
    }

    func undoDone(_ run: UUID, _ opID: UUID) throws { try append(run, .undoDone, opID: opID) }

    func undoFailed(_ run: UUID, _ opID: UUID, _ message: String) throws {
        try append(run, .undoFailed, opID: opID, message: message)
    }

    func undoEnd(_ run: UUID, fullyUndone: Bool) throws {
        try append(run, .undoEnd)
        try? handles[run]?.close()
        handles[run] = nil
        if fullyUndone { try update(run) { $0.state = .undone } }
    }

    private func openForAppend(_ run: UUID) throws {
        guard handles[run] == nil else { return }
        do {
            let h = try FileHandle(forWritingTo: logURL(run))
            try h.seekToEnd()
            handles[run] = h
        } catch { throw ThunderError.journal(error.localizedDescription) }
    }

    /// One JSON line, then fsync (op boundary).
    private func append(_ run: UUID, _ kind: ThunderJournalEntry.Kind, opID: UUID? = nil,
                        outcome: ThunderOpOutcome? = nil, message: String? = nil) throws {
        try openForAppend(run)
        let n = (seq[run] ?? 0) + 1
        seq[run] = n
        let entry = ThunderJournalEntry(seq: n, time: Date(), kind: kind, opID: opID, outcome: outcome, message: message)
        do {
            var line = try encoder.encode(entry)
            line.append(0x0A)
            guard let h = handles[run] else { throw ThunderError.journal("log not open") }
            try h.write(contentsOf: line)
            try h.synchronize()
        } catch let e as ThunderError {
            throw e
        } catch {
            throw ThunderError.journal(error.localizedDescription)
        }
    }

    // MARK: Reading

    func plan(_ run: UUID) throws -> ThunderPlan {
        do { return try decoder.decode(ThunderPlan.self, from: Data(contentsOf: planURL(run))) }
        catch { throw ThunderError.decode(error.localizedDescription) }
    }

    /// Parsed log. A torn last line (crash mid-write) is ignored.
    func entries(_ run: UUID) throws -> [ThunderJournalEntry] {
        guard let data = try? Data(contentsOf: logURL(run)) else { return [] }
        var out: [ThunderJournalEntry] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            if let e = try? decoder.decode(ThunderJournalEntry.self, from: Data(line)) { out.append(e) }
        }
        return out
    }

    /// Ops that finished (and were not undone yet), in the order they ran.
    func completed(_ run: UUID) throws -> [(ThunderPlannedOp, ThunderOpOutcome)] {
        let plan = try self.plan(run)
        let byID = Dictionary(plan.ops.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var done: [(UUID, ThunderOpOutcome)] = []
        var undone = Set<UUID>()
        for e in try entries(run) {
            switch e.kind {
            case .done:     if let o = e.outcome { done.append((o.opID, o)) }
            case .undoDone: if let id = e.opID { undone.insert(id) }
            default: break
            }
        }
        return done.compactMap { id, o in
            guard !undone.contains(id), let op = byID[id] else { return nil }
            return (op, o)
        }
    }

    /// Ops that were completed and later undone (what a redo replays), in original order.
    func undoneOps(_ run: UUID) throws -> [ThunderPlannedOp] {
        let plan = try self.plan(run)
        var undone = Set<UUID>()
        for e in try entries(run) where e.kind == .undoDone {
            if let id = e.opID { undone.insert(id) }
        }
        return plan.ops.filter { undone.contains($0.id) }
    }

    // MARK: Crash recovery

    nonisolated struct Interrupted: Sendable, Hashable, Identifiable {
        let info: ThunderRunInfo
        let finished: Int
        let inFlight: [ThunderPlannedOp]
        let notStarted: [ThunderPlannedOp]
        var id: UUID { info.id }
    }

    /// Runs left in `running` by a previous launch. Marks them `crashed` and describes them.
    func recoverInterrupted() throws -> [Interrupted] {
        loadIfNeeded()
        var out: [Interrupted] = []
        for info in index where info.state == .running && handles[info.id] == nil {
            guard let plan = try? self.plan(info.id) else {
                try update(info.id) { $0.state = .crashed; $0.finished = Date() }
                continue
            }
            var started = Set<UUID>()
            var settled = Set<UUID>()
            var finished = 0
            for e in try entries(info.id) {
                guard let id = e.opID else { continue }
                switch e.kind {
                case .intent: started.insert(id)
                case .done: settled.insert(id); finished += 1
                case .failed, .skipped: settled.insert(id)
                default: break
                }
            }
            let inFlight = plan.ops.filter { started.contains($0.id) && !settled.contains($0.id) }
            let notStarted = plan.ops.filter { !started.contains($0.id) }
            try update(info.id) { $0.state = .crashed; $0.finished = Date(); $0.succeeded = finished }
            var marked = info
            marked.state = .crashed
            out.append(Interrupted(info: marked, finished: finished, inFlight: inFlight, notStarted: notStarted))
        }
        if !out.isEmpty { ThunderLog.journal.notice("Found \(out.count) interrupted Thunder run(s)") }
        return out
    }

    /// Writes a "done" line for an in-flight op that recovery found already applied on disk.
    func reconcile(_ run: UUID, _ outcome: ThunderOpOutcome) throws {
        try openForAppend(run)
        try append(run, .done, opID: outcome.opID, outcome: outcome)
        try? handles[run]?.close()
        handles[run] = nil
    }

    // MARK: Retention

    func prune(maxRuns: Int, maxDays: Int) {
        loadIfNeeded()
        let cutoff = Date().addingTimeInterval(-Double(max(maxDays, 1)) * 86_400)
        let sorted = index.sorted { $0.started > $1.started }
        var keep: [ThunderRunInfo] = []
        var drop: [ThunderRunInfo] = []
        for (i, r) in sorted.enumerated() {
            if r.state == .running || r.state == .crashed || (i < maxRuns && r.started >= cutoff) { keep.append(r) }
            else { drop.append(r) }
        }
        guard !drop.isEmpty else { return }
        for r in drop {
            try? FileManager.default.removeItem(at: logURL(r.id))
            try? FileManager.default.removeItem(at: planURL(r.id))
        }
        index = keep
        try? saveIndex()
    }

    func delete(_ run: UUID) {
        loadIfNeeded()
        try? handles[run]?.close()
        handles[run] = nil
        try? FileManager.default.removeItem(at: logURL(run))
        try? FileManager.default.removeItem(at: planURL(run))
        index.removeAll { $0.id == run }
        try? saveIndex()
    }
}
