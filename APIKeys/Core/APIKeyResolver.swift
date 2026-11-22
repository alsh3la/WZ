//
//  APIKeyResolver.swift
//  Grim · API Keys
//
//  The one place views and services get keys from.
//    precedence: local override > R2-synced (env, expiry, disabled) > legacy UserDefaults (migration only)
//  `withKey` runs a request with the key and, on 401/403, resyncs once (single-flight per
//  provider) and retries once if the key changed.
//

import Foundation

nonisolated enum APIKeySource: String, Sendable {
    case override, synced, legacy
}

nonisolated enum APIKeyStatus: Sendable, Equatable {
    case synced
    case localOverride
    case legacy
    case missing
    case invalid(Int)
    case expired
    case disabled
    /// Owned by another sign-in. `true` = signed in.
    case external(Bool)

    var label: String {
        switch self {
        case .synced:           return "Synced"
        case .localOverride:    return "Local override"
        case .legacy:           return "Local (old copy)"
        case .missing:          return "Missing"
        case .invalid(let c):   return "Invalid (\(c))"
        case .expired:          return "Expired"
        case .disabled:         return "Disabled"
        case .external(let on): return on ? "Signed in" : "Not signed in"
        }
    }

    /// A key exists and isn't known to be bad.
    var isUsable: Bool {
        switch self {
        case .synced, .localOverride, .legacy: return true
        case .external(let on): return on
        case .missing, .invalid, .expired, .disabled: return false
        }
    }

    var needsAttention: Bool {
        switch self {
        case .missing, .invalid, .expired: return true
        default: return false
        }
    }
}

nonisolated struct APIKeyResolution: Sendable, Equatable {
    let secret: APISecret
    let source: APIKeySource
}

/// What the detail screen shows. Never the value.
nonisolated struct APIKeyDetail: Sendable, Equatable {
    var status: APIKeyStatus = .missing
    var source: APIKeySource?
    var length: Int?
    var hasOverride = false
    var overrideUpdatedAt: Date?
    var hasSynced = false
    var syncedUpdatedAt: Date?
    var syncedExpiresAt: Date?
    var syncedNote: String?
    var syncedEnv: String?
    var syncedDisabled = false
}

nonisolated enum APIKeyRetryDecision: Sendable, Equatable { case retry, giveUp }

actor APIKeyResolver {
    static let shared = APIKeyResolver()

    private var overrides: [APIProviderID: APIKeyOverride] = [:]
    private var synced: KeysDocument?
    private var invalid: [APIProviderID: (status: Int, source: APIKeySource)] = [:]
    private var heals: [APIProviderID: Task<Bool, Never>] = [:]
    private var lastHeal: [APIProviderID: Date] = [:]
    private var bootstrapped = false
    private let env = KeysDocument.Env.current

    // MARK: Pure precedence (unit-tested)

    static func resolve(override: APIKeyOverride?, synced: KeysDocument.Entry?, legacy: String?,
                        env: KeysDocument.Env, now: Date) -> (APIKeyResolution?, APIKeyStatus) {
        if let o = override, let s = APISecret(o.value) {
            return (APIKeyResolution(secret: s, source: .override), .localOverride)
        }
        var blocked: APIKeyStatus?
        if let e = synced, e.applies(to: env) {
            if e.isDisabled {
                return (nil, .disabled)            // a remote disable is never revived by the old copy
            } else if e.isExpired(at: now) {
                blocked = .expired
            } else if let s = APISecret(e.value) {
                return (APIKeyResolution(secret: s, source: .synced), .synced)
            }
        }
        if let l = legacy, let s = APISecret(l) {
            return (APIKeyResolution(secret: s, source: .legacy), .legacy)
        }
        return (nil, blocked ?? .missing)
    }

    // MARK: Lifecycle

    func bootstrap() {
        guard !bootstrapped else { return }
        bootstrapped = true
        overrides = APIKeyStore.loadAll()
        synced = APIKeyCache.loadDocument()
        migrateLegacyIfNeeded()
        dedupeMigratedOverrides()
        changed()       // primes APIKeySnapshot and wakes stores that read before bootstrap
    }

    private func ensureReady() { if !bootstrapped { bootstrap() } }

    /// One-time copy of each provider's old key (UserDefaults or its own Keychain item) into a
    /// Keychain override. Tracked per provider id, so providers added later migrate too.
    /// The old copies stay until API Manager › Remove Old Key Copies (or P5 cleanup).
    private func migrateLegacyIfNeeded() {
        var done = LegacyKeyReader.migratedIDs()
        var count = 0
        for p in APIProviderRegistry.keyed where !done.contains(p.id.rawValue) {
            if overrides[p.id] == nil, let value = LegacyKeyReader.value(for: p) {
                let o = APIKeyOverride(value: value, updatedAt: Date(), migrated: true)
                guard (try? APIKeyStore.save(o, for: p.id)) != nil else { continue }   // retried next launch
                overrides[p.id] = o
                count += 1
            }
            done.insert(p.id.rawValue)
        }
        LegacyKeyReader.markMigrated(done)
        APIKeyLog.logger.info("legacy migration: \(count, privacy: .public) new overrides")
    }

    /// A migrated override equal to the synced value is redundant: drop it so the key shows as Synced.
    private func dedupeMigratedOverrides() {
        guard let synced else { return }
        let usable = synced.usable(env: env)
        for (id, o) in overrides where o.migrated == true {
            if let e = usable[id], e.trimmedValue == o.value.trimmingCharacters(in: .whitespacesAndNewlines) {
                try? APIKeyStore.delete(id)
                overrides[id] = nil
            }
        }
    }

    // MARK: Reads

    private func current(_ id: APIProviderID) -> (APIKeyResolution?, APIKeyStatus) {
        ensureReady()
        guard let p = APIProviderRegistry.provider(id) else {
            // Unknown to this build: only keys.json can carry it.
            let r = Self.resolve(override: nil, synced: synced?.entry(for: id), legacy: nil, env: env, now: Date())
            return r
        }
        if case .external = p.management { return (nil, .external(p.external?.isSignedIn() ?? false)) }
        return Self.resolve(override: overrides[id], synced: synced?.entry(for: id),
                            legacy: LegacyKeyReader.value(for: p), env: env, now: Date())
    }

    func resolution(for id: APIProviderID) -> APIKeyResolution? { current(id).0 }

    func key(for id: APIProviderID) -> APISecret? { current(id).0?.secret }

    func require(_ id: APIProviderID) throws -> APISecret {
        guard let s = key(for: id) else { throw APIKeyError.missing(id) }
        return s
    }

    /// The value itself, for the detail screen after device authentication.
    func reveal(_ id: APIProviderID) -> String? { key(for: id)?.reveal() }

    func status(for id: APIProviderID) -> APIKeyStatus {
        let (resolution, status) = current(id)
        if let bad = invalid[id], let resolution, bad.source == resolution.source { return .invalid(bad.status) }
        return status
    }

    func statuses() -> [APIProviderID: APIKeyStatus] {
        var out: [APIProviderID: APIKeyStatus] = [:]
        for p in APIProviderRegistry.all { out[p.id] = status(for: p.id) }
        return out
    }

    func detail(for id: APIProviderID) -> APIKeyDetail {
        let (resolution, _) = current(id)
        var d = APIKeyDetail()
        d.status = status(for: id)
        d.source = resolution?.source
        d.length = resolution?.secret.length
        if let o = overrides[id] { d.hasOverride = true; d.overrideUpdatedAt = o.updatedAt }
        if let e = synced?.entry(for: id) {
            d.hasSynced = true
            d.syncedUpdatedAt = e.updatedAt
            d.syncedExpiresAt = e.expiresAt
            d.syncedNote = e.note
            d.syncedEnv = e.env
            d.syncedDisabled = e.isDisabled
        }
        return d
    }

    var syncedDocument: KeysDocument? { synced }

    /// Everything this device would use, as a keys.json document (for Publish and Export).
    /// Starts from the synced file so unknown ids, notes and expiry dates survive a round trip.
    func effectiveDocument() -> KeysDocument {
        ensureReady()
        var doc = synced ?? KeysDocument()
        let now = Date()
        for p in APIProviderRegistry.keyed {
            guard let r = current(p.id).0, r.source != .synced else { continue }
            let name = doc.keys.keys.first { APIProviderRegistry.resolve(name: $0) == p.id } ?? p.id.rawValue
            var entry = doc.keys[name] ?? KeysDocument.Entry(value: "")
            entry.value = r.secret.reveal()
            entry.updatedAt = now
            entry.disabled = nil
            if entry.env == nil { entry.env = KeysDocument.Env.all.rawValue }
            doc.keys[name] = entry
        }
        doc.updatedAt = now
        doc.schemaVersion = KeysDocument.supportedSchema
        return doc
    }

    // MARK: Writes

    func setOverride(_ id: APIProviderID, value: String?) throws {
        ensureReady()
        if let value, let secret = APISecret(value) {
            let o = APIKeyOverride(value: secret.reveal(), updatedAt: Date(), migrated: nil)
            try APIKeyStore.save(o, for: id)
            overrides[id] = o
        } else {
            try APIKeyStore.delete(id)
            overrides[id] = nil
        }
        invalid[id] = nil
        changed()
    }

    /// Sync write for call sites that can't await (old `save()` shims). The Keychain write happens
    /// now and the snapshot is updated now; the actor picks it up right after.
    static func setOverrideNow(_ id: APIProviderID, value: String?) throws {
        if let value, let secret = APISecret(value) {
            try APIKeyStore.save(APIKeyOverride(value: secret.reveal(), updatedAt: Date(), migrated: nil), for: id)
            APIKeySnapshot.setOverride(id, secret)
        } else {
            try APIKeyStore.delete(id)
            APIKeySnapshot.setOverride(id, nil)       // corrected by the reload below (synced may apply)
        }
        Task { await shared.reloadOverride(id) }
    }

    /// Re-reads one override from the Keychain (after `setOverrideNow`).
    func reloadOverride(_ id: APIProviderID) {
        ensureReady()
        overrides[id] = APIKeyStore.load(id)
        invalid[id] = nil
        changed()
    }

    /// An `.external` sign-in changed (GitHub account added/removed, R2 sign-in): status + redactor.
    func externalChanged() {
        ensureReady()
        changed()
    }

    func setSynced(_ doc: KeysDocument?) {
        ensureReady()
        synced = doc
        for (id, bad) in invalid where bad.source == .synced { invalid[id] = nil }
        dedupeMigratedOverrides()
        changed()
    }

    /// After Publish: overrides equal to the synced value are dropped, so those keys show as Synced.
    func clearOverridesMatchingSynced() {
        ensureReady()
        guard let synced else { return }
        let usable = synced.usable(env: env)
        for (id, o) in overrides {
            if let e = usable[id], e.trimmedValue == o.value.trimmingCharacters(in: .whitespacesAndNewlines) {
                try? APIKeyStore.delete(id)
                overrides[id] = nil
            }
        }
        changed()
    }

    /// Import: every usable entry becomes a local override. Returns how many were applied.
    func importOverrides(_ doc: KeysDocument) throws -> Int {
        ensureReady()
        var count = 0
        for (id, e) in doc.usable(env: env) {
            let o = APIKeyOverride(value: e.trimmedValue, updatedAt: Date(), migrated: nil)
            try APIKeyStore.save(o, for: id)
            overrides[id] = o
            invalid[id] = nil
            count += 1
        }
        changed()
        return count
    }

    /// API Manager › Remove Old Key Copies. Only after the values are safe elsewhere.
    func purgeLegacyCopies() {
        LegacyKeyReader.purge()
        changed()
    }

    // MARK: Failures

    func markInvalid(_ id: APIProviderID, status: Int) {
        guard let r = current(id).0 else { return }
        invalid[id] = (status, r.source)
        changed()
    }

    func markValid(_ id: APIProviderID) {
        guard invalid[id] != nil else { return }
        invalid[id] = nil
        changed()
    }

    /// 401/403 from a provider. Marks the key invalid, resyncs (one sync shared by every caller,
    /// at most once a minute per provider) and says whether a retry makes sense.
    func reportFailure(_ id: APIProviderID, status: Int) async -> APIKeyRetryDecision {
        let before = key(for: id)
        if before != nil { markInvalid(id, status: status) }
        if let running = heals[id] { return await running.value ? .retry : .giveUp }
        if let last = lastHeal[id], Date().timeIntervalSince(last) < APIKeySync.authThrottle { return .giveUp }
        lastHeal[id] = Date()
        let task = Task { () -> Bool in
            _ = await APIKeySync.shared.sync(.authFailure)
            let after = await self.key(for: id)
            return after != nil && after != before
        }
        heals[id] = task
        let changed = await task.value
        heals[id] = nil
        return changed ? .retry : .giveUp
    }

    /// Runs `body` with the provider's key. 401/403 (`APIKeyError.unauthorized`) → one resync,
    /// one retry. Throws `APIKeyError.missing` when there is no key.
    func withKey<T: Sendable>(_ id: APIProviderID,
                              _ body: @Sendable (APISecret) async throws -> T) async throws -> T {
        let first = try require(id)
        do {
            let value = try await body(first)
            markValid(id)
            return value
        } catch let APIKeyError.unauthorized(pid, status) where pid == id {
            guard await reportFailure(id, status: status) == .retry else {
                throw APIKeyError.unauthorized(pid, status)
            }
            let second = try require(id)
            do {
                let value = try await body(second)
                markValid(id)
                return value
            } catch let APIKeyError.unauthorized(pid2, status2) where pid2 == id {
                markInvalid(id, status: status2)
                throw APIKeyError.unauthorized(pid2, status2)
            }
        }
    }

    // MARK: Internals

    private func changed() {
        refreshRedactor()
        var snapshot: [APIProviderID: APISecret] = [:]
        for p in APIProviderRegistry.keyed { if let s = current(p.id).0?.secret { snapshot[p.id] = s } }
        APIKeySnapshot.replace(snapshot)
        APIKeyEvents.shared.emit(.keysChanged)
    }

    private func refreshRedactor() {
        var secrets = overrides.values.map(\.value)
        if let synced { secrets += synced.keys.values.map(\.value) }
        secrets += APIProviderRegistry.keyed.compactMap { LegacyKeyReader.value(for: $0) }
        for p in APIProviderRegistry.all { secrets += p.external?.secrets() ?? [] }
        if let c = APIKeySyncSecrets.loadConfig()?.dedicated { secrets.append(c.secretAccessKey) }
        APIKeyRedaction.update(APIKeyRedactor(secrets: secrets))
    }
}
