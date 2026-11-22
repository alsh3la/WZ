//
//  ThunderEventBus.swift
//  One AsyncStream-based bus. The Library file layer posts what it changed; automations and the
//  UI subscribe. Each subscriber gets its own stream (multicast), buffered to the newest 64 events.
//

import Foundation
import os

nonisolated enum ThunderEvent: Sendable, Hashable {
    case created([URL])
    case imported([URL], into: URL)
    case moved(from: [URL], to: URL)
    case deleted([URL])
    case mounted([URL])
    case runFinished(runID: UUID, changed: [URL])

    /// Folders this event touched.
    var folders: [URL] {
        switch self {
        case .created(let u), .deleted(let u): return Array(Set(u.map { $0.deletingLastPathComponent() }))
        case .imported(_, let dir):            return [dir]
        case .moved(let from, let to):         return Array(Set(from.map { $0.deletingLastPathComponent() } + [to]))
        case .mounted(let roots):              return roots
        case .runFinished(_, let changed):     return changed
        }
    }
}

nonisolated final class ThunderEventBus: Sendable {
    static let shared = ThunderEventBus()

    private let subscribers = OSAllocatedUnfairLock(initialState: [UUID: AsyncStream<ThunderEvent>.Continuation]())

    init() {}

    func post(_ event: ThunderEvent) {
        let targets = subscribers.withLock { Array($0.values) }
        for c in targets { c.yield(event) }
    }

    func stream() -> AsyncStream<ThunderEvent> {
        let id = UUID()
        let (stream, cont) = AsyncStream<ThunderEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        subscribers.withLock { $0[id] = cont }
        cont.onTermination = { [weak self] _ in
            _ = self?.subscribers.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    var subscriberCount: Int { subscribers.withLock { $0.count } }
}
