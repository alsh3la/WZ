import Foundation

/// Resume positions and watched flags, persisted in GrimStore (`StoreKey.progress`). Thread-safe.
/// Writes are batched: a change marks the store dirty and one encode + write runs ~1.5 s later on a
/// background queue (never on the caller's thread). Call `flush()` when the app backgrounds or the player closes.
public final class ProgressStore: @unchecked Sendable {
    public struct Entry: Codable, Sendable {
        public var position: TimeInterval
        public var duration: TimeInterval
        public var watched: Bool
        public var updated: Date
        /// Set by `markUnwatched`: a "reset" record that beats an older watched copy on another device.
        /// nil for normal entries (and for files written before this existed).
        public var reset: Bool? = nil
        /// Watched before and being watched again: keeps its watched mark but has a position to resume.
        public var rewatching: Bool? = nil

        /// Part-way through (for the first time or again).
        public var canResume: Bool { position >= 10 && (!watched || rewatching == true) }
    }

    private let store: GrimStore
    private let storeKey: StoreKey
    private let lock = NSLock()
    private var entries: [String: Entry]

    private let writeQueue = DispatchQueue(label: "grim.progress.write", qos: .utility)
    private var dirty = false            // guarded by `lock`
    private var writeScheduled = false   // guarded by `lock`
    private static let writeDelay: TimeInterval = 1.5

    public init(store: GrimStore = .shared, key: StoreKey = .progress) {
        self.store = store
        self.storeKey = key
        entries = store.load([String: Entry].self, key) ?? [:]
    }

    /// Progress is kept per add-on: the same episode id from two add-ons is two separate records.
    public static func key(_ addonID: String, _ episodeID: String) -> String {
        addonID.isEmpty ? episodeID : "\(addonID)|\(episodeID)"
    }

    public func entry(for episodeID: String) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        return entries[episodeID]
    }

    /// 0 when unseen, finished, or only a few seconds in.
    public func resumePosition(for episodeID: String) -> TimeInterval {
        guard let e = entry(for: episodeID), e.canResume else { return 0 }
        return e.position
    }

    public func isWatched(_ episodeID: String) -> Bool { entry(for: episodeID)?.watched ?? false }

    /// Marks the episode watched at 92% or more.
    /// An "unwatched" tombstone survives partial playback: it is only replaced by a real new watch, so a
    /// removal that hasn't reached Trakt yet can't be undone by just opening the episode again.
    public func save(id: String, position: TimeInterval, duration: TimeInterval) {
        guard position.isFinite, duration.isFinite, duration > 0 else { return }
        lock.lock()
        let old = entries[id]
        let atEnd = position / duration >= 0.92 || duration - position <= 10
        let watched = position / duration >= 0.92 || (old?.watched ?? false)
        entries[id] = Entry(position: position, duration: duration, watched: watched, updated: Date(),
                            reset: watched ? nil : old?.reset,
                            rewatching: watched && !atEnd ? true : nil)
        persistLocked()
        lock.unlock()
    }

    /// Copy of every entry, for Drive sync.
    public func snapshot() -> [String: Entry] {
        lock.lock(); defer { lock.unlock() }
        return entries
    }

    /// Merges entries from another device: the newer one wins, "watched" is never lost.
    public func merge(_ remote: [String: Entry]) {
        lock.lock()
        for (id, r) in remote {
            if let l = entries[id] {
                if r.updated > l.updated {
                    var n = r
                    // "watched" is never lost, except when the newer record is an explicit unwatch.
                    n.watched = r.watched || (l.watched && r.reset != true)
                    entries[id] = n
                } else if r.watched, !l.watched, l.reset != true {
                    entries[id]?.watched = true
                }
            } else {
                entries[id] = r
            }
        }
        persistLocked()
        lock.unlock()
    }

    public func markWatched(_ id: String) {
        lock.lock()
        var e = entries[id] ?? Entry(position: 0, duration: 0, watched: true, updated: Date())
        e.watched = true
        e.reset = nil   // a new watch replaces the "unwatched" tombstone
        e.rewatching = nil
        e.updated = Date()
        entries[id] = e
        persistLocked()
        lock.unlock()
    }

    /// Ids (among `ids`) the user explicitly marked unwatched. Used to stop remote sources (Trakt)
    /// from bringing them back as watched.
    public func unwatchedTombstones(among ids: [String]) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return ids.filter { entries[$0]?.reset == true && entries[$0]?.watched == false }
    }

    /// Batch version: one write for the whole selection.
    public func markWatched(_ ids: [String]) {
        lock.lock()
        let now = Date()
        for id in ids {
            var e = entries[id] ?? Entry(position: 0, duration: 0, watched: true, updated: now)
            e.watched = true
            e.reset = nil
            e.rewatching = nil
            e.updated = now
            entries[id] = e
        }
        persistLocked()
        lock.unlock()
    }

    /// Forgets position and watched flag. Leaves a small reset record (not a deletion) so the unwatch
    /// wins over another device's older "watched" copy when merging.
    public func markUnwatched(_ ids: [String]) {
        lock.lock()
        let now = Date()
        for id in ids {
            entries[id] = Entry(position: 0, duration: 0, watched: false, updated: now, reset: true)
        }
        persistLocked()
        lock.unlock()
    }

    /// The add-on's link changed: its records follow (the newer one wins if both links have one).
    func moveAddon(from old: String, to new: String) {
        lock.lock(); defer { lock.unlock() }
        var changed = false
        for (k, value) in entries {
            guard let moved = AddonMove.key(k, from: old, to: new) else { continue }
            changed = true
            entries[k] = nil
            guard var there = entries[moved] else { entries[moved] = value; continue }
            if value.updated > there.updated {
                let seen = there.watched && value.reset != true
                there = value
                there.watched = there.watched || seen
            } else if value.watched, there.reset != true {
                there.watched = true
            }
            entries[moved] = there
        }
        if changed { persistLocked() }
    }

    public func clear(_ id: String) {
        lock.lock()
        entries[id] = nil
        persistLocked()
        lock.unlock()
    }

    /// Writes any pending change now (blocks briefly). Call on app background and when the player closes.
    public func flush() {
        writeQueue.sync { self.write() }
        store.flush()
    }

    /// Only unfinished entries (resume positions) are capped. A watched mark is a few bytes and is never
    /// trimmed by that cap; the high total cap only guards against runaway growth.
    private static let maxResumeEntries = 500
    private static let maxTotalEntries = 10_000

    /// Oldest first; equal timestamps (a batch mark shares one `Date`) fall back to the id so the order is stable.
    private func oldestFirst(_ pairs: [(key: String, value: Entry)]) -> [(key: String, value: Entry)] {
        pairs.sorted { a, b in
            a.value.updated != b.value.updated ? a.value.updated < b.value.updated : a.key < b.key
        }
    }

    private func trimLocked() {
        // Reset records only need to outlive the other devices' stale copies.
        let cutoff = Date().addingTimeInterval(-180 * 24 * 60 * 60)
        for (id, e) in entries where e.reset == true && e.updated < cutoff { entries[id] = nil }
        let partial = entries.filter { !$0.value.watched }.map { (key: $0.key, value: $0.value) }
        if partial.count > Self.maxResumeEntries {
            for pair in oldestFirst(partial).prefix(partial.count - Self.maxResumeEntries) { entries[pair.key] = nil }
        }
        if entries.count > Self.maxTotalEntries {
            let all = entries.map { (key: $0.key, value: $0.value) }
            for pair in oldestFirst(all).prefix(entries.count - Self.maxTotalEntries) { entries[pair.key] = nil }
        }
    }

    /// Called with `lock` held: marks dirty and schedules one deferred write.
    private func persistLocked() {
        dirty = true
        guard !writeScheduled else { return }
        writeScheduled = true
        writeQueue.asyncAfter(deadline: .now() + Self.writeDelay) { [weak self] in self?.write() }
    }

    /// Runs on `writeQueue` only. Trims, snapshots under the lock, encodes and writes outside it.
    private func write() {
        lock.lock()
        writeScheduled = false
        guard dirty else { lock.unlock(); return }
        dirty = false
        trimLocked()
        let snapshot = entries
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) { store.write(data, for: storeKey) }
    }
}
