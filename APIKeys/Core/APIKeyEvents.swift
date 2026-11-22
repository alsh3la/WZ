//
//  APIKeyEvents.swift
//  Grim · API Keys
//
//  Change events (no values). Any number of subscribers; each gets its own AsyncStream.
//

import Foundation
import os

nonisolated enum APIKeyEvent: Sendable {
    case keysChanged
    case syncStarted(APIKeySyncTrigger)
    case syncFinished(APIKeySyncOutcome)
}

nonisolated final class APIKeyEvents: Sendable {
    static let shared = APIKeyEvents()

    private let continuations = OSAllocatedUnfairLock(initialState: [UUID: AsyncStream<APIKeyEvent>.Continuation]())

    func subscribe() -> AsyncStream<APIKeyEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: APIKeyEvent.self, bufferingPolicy: .bufferingNewest(32))
        let id = UUID()
        continuations.withLock { $0[id] = continuation }
        let store = continuations
        continuation.onTermination = { _ in store.withLock { _ = $0.removeValue(forKey: id) } }
        return stream
    }

    func emit(_ event: APIKeyEvent) {
        let all = continuations.withLock { Array($0.values) }
        for c in all { c.yield(event) }
    }
}
