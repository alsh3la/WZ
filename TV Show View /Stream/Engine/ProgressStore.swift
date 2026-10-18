import Foundation

/// Resume positions and watched flags, persisted in UserDefaults. Thread-safe.
public final class ProgressStore: @unchecked Sendable {
    public struct Entry: Codable, Sendable {
        public var position: TimeInterval
        public var duration: TimeInterval
        public var watched: Bool
        public var updated: Date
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
                    n.watched = r.watched || l.watched
                    entries[id] = n
                } else if r.watched, !l.watched {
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
        e.updated = Date()
        entries[id] = e
        persistLocked()
        lock.unlock()
    }

    /// Batch version: one write for the whole selection.
    public func markWatched(_ ids: [String]) {
        lock.lock()
        let now = Date()
        for id in ids {
            var e = entries[id] ?? Entry(position: 0, duration: 0, watched: true, updated: now)
            e.watched = true
            e.updated = now
            entries[id] = e
        }
        persistLocked()
        lock.unlock()
    }

    /// Forgets position and watched flag. (Merge never drops "watched", so another device's older copy can bring it back.)
    public func markUnwatched(_ ids: [String]) {
        lock.lock()
        for id in ids { entries[id] = nil }
        persistLocked()
        lock.unlock()
    }

    public func clear(_ id: String) {
        lock.lock()
        entries[id] = nil
        persistLocked()
        lock.unlock()
    }

    private func persistLocked() {
        if entries.count > 500 { // keep the newest 500
            let keep = entries.sorted { $0.value.updated > $1.value.updated }.prefix(500)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
}
