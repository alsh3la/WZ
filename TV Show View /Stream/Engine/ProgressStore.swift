import Foundation

/// Resume positions and watched flags, persisted in UserDefaults. Thread-safe.
public final class ProgressStore: @unchecked Sendable {
    public struct Entry: Codable, Sendable {
        public var position: TimeInterval
        public var duration: TimeInterval
        public var watched: Bool
        public var updated: Date
        /// Set by `markUnwatched`: a "reset" record that beats an older watched copy on another device.
        /// nil for normal entries (and for files written before this existed).
        public var reset: Bool? = nil
    }

    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()
    private var entries: [String: Entry]

    public init(defaults: UserDefaults = .standard, key: String = "qrmzi.progress.v1") {
        self.defaults = defaults
        self.key = key
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        } else {
            entries = [:]
        }
    }

    /// Progress is kept per add-on: the same episode id from two add-ons is two separate records.
    public static func key(_ addonID: String, _ episodeID: String) -> String {
        addonID.isEmpty ? episodeID : "\(addonID)|\(episodeID)"
    }

    public func entry(for episodeID: String) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        return entries[episodeID]
    }

    /// 0 when unseen, already watched, or only a few seconds in.
    public func resumePosition(for episodeID: String) -> TimeInterval {
        guard let e = entry(for: episodeID), !e.watched, e.position >= 10 else { return 0 }
        return e.position
    }

    public func isWatched(_ episodeID: String) -> Bool { entry(for: episodeID)?.watched ?? false }

    /// Marks the episode watched at 92% or more.
    public func save(id: String, position: TimeInterval, duration: TimeInterval) {
        guard position.isFinite, duration.isFinite, duration > 0 else { return }
        lock.lock()
        entries[id] = Entry(position: position, duration: duration,
                            watched: position / duration >= 0.92 || (entries[id]?.watched ?? false), updated: Date())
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

    public func clear(_ id: String) {
        lock.lock()
        entries[id] = nil
        persistLocked()
        lock.unlock()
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

    private func persistLocked() {
        trimLocked()
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
}
