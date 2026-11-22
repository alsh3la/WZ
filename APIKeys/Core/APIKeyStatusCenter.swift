//
//  APIKeyStatusCenter.swift
//  Grim · API Keys
//
//  Main-actor snapshot of key statuses (never values) for SwiftUI and UIKit.
//  SwiftUI: read it in `body` (Observation tracks it). UIKit: iterate `updates()`.
//

import Foundation
import Observation
import Combine

@Observable @MainActor
final class APIKeyStatusCenter {
    static let shared = APIKeyStatusCenter()

    private(set) var statuses: [APIProviderID: APIKeyStatus] = [:]
    private(set) var isReady = false
    private(set) var isSyncing = false
    private(set) var isSyncConfigured = false
    private(set) var hasPassphrase = false
    private(set) var lastOutcome: APIKeySyncOutcome?
    private(set) var lastCheckedAt: Date?
    private(set) var log: [APIKeySyncLogEntry] = []
    private(set) var hasLegacyCopies = false
    private(set) var syncLocation: String?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var authCancellable: AnyCancellable?
    @ObservationIgnored private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]

    private init() {}

    /// Call once at launch (GrimApp). Safe to call again.
    func start() async {
        guard !started else { return }
        started = true
        await APIKeyResolver.shared.bootstrap()
        eventTask = Task { [weak self] in
            for await event in APIKeyEvents.shared.subscribe() {
                guard let self else { return }
                await self.handle(event)
            }
        }
        // Signing in / out of R2 changes what sync can reach.
        authCancellable = R2AuthManager.shared.$authRecord
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { _ in Task { _ = await APIKeySync.shared.sync(.credentialsChanged) } }
        await refresh()
        isReady = true
        notify()
    }

    @discardableResult
    func syncNow(_ trigger: APIKeySyncTrigger = .manual, allowOlder: Bool = false) async -> APIKeySyncOutcome {
        let outcome = await APIKeySync.shared.sync(trigger, allowOlder: allowOlder)
        await refresh()
        return outcome
    }

    func refresh() async {
        statuses = await APIKeyResolver.shared.statuses()
        log = await APIKeySync.shared.logEntries()
        let config = APIKeySyncSecrets.loadConfig()
        isSyncConfigured = config?.isConfigured == true
        syncLocation = config?.isConfigured == true ? config?.locationText : nil
        hasPassphrase = APIKeySyncSecrets.hasPassphrase
        hasLegacyCopies = LegacyKeyReader.hasAny
        lastCheckedAt = APIKeyCache.loadMeta().lastCheckedAt
        notify()
    }

    private func handle(_ event: APIKeyEvent) async {
        switch event {
        case .syncStarted:
            isSyncing = true
        case .syncFinished(let outcome):
            isSyncing = false
            lastOutcome = outcome
            await refresh()
        case .keysChanged:
            await refresh()
        }
        notify()
    }

    // MARK: Queries

    func status(_ id: APIProviderID) -> APIKeyStatus { statuses[id] ?? .missing }

    func isAvailable(_ id: APIProviderID) -> Bool { status(id).isUsable }

    func missing(_ ids: [APIProviderID]) -> [APIProviderID] {
        guard isReady else { return [] }
        return ids.filter { !isAvailable($0) }
    }

    var keyedReadyCount: Int { APIProviderRegistry.keyed.filter { isAvailable($0.id) }.count }

    /// Keys that exist but are broken (invalid / expired). A key never set isn't counted: not every
    /// feature is used, so "missing" shows in the "N of M keys ready" summary instead.
    var attentionCount: Int {
        APIProviderRegistry.keyed.filter {
            switch status($0.id) { case .invalid, .expired: return true; default: return false }
        }.count
    }

    /// "3 of 3 keys ready · synced 2 min ago" for the Settings row.
    var summary: String {
        let total = APIProviderRegistry.keyed.count
        var parts = ["\(keyedReadyCount) of \(total) keys ready"]
        if isSyncing { parts.append("syncing…") }
        else if !isSyncConfigured { parts.append("sync not set up") }
        else if let last = lastCheckedAt { parts.append("synced " + Self.relative(last)) }
        return parts.joined(separator: " · ")
    }

    static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: date, relativeTo: Date())
    }

    // MARK: UIKit observation

    /// Yields after every status change. Cancel the iterating Task to stop.
    func updates() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        listeners[id] = continuation
        continuation.onTermination = { _ in
            Task { @MainActor in APIKeyStatusCenter.shared.removeListener(id) }
        }
        return stream
    }

    private func removeListener(_ id: UUID) { listeners[id] = nil }

    private func notify() { for c in listeners.values { c.yield(()) } }
}
