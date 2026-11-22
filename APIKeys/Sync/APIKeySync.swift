//
//  APIKeySync.swift
//  Grim · API Keys
//
//  Pulls keys.json from R2, decrypts and verifies it, applies it atomically, keeps one
//  previous set for rollback, and logs every attempt (counts only, never values).
//
//  Triggers: launch · foreground (15-min throttle) · manual · auth failure (60-s throttle) ·
//            R2 sign-in change · config change.
//  Single-flight: concurrent calls share one request.
//  Retries: 3 attempts on network / 5xx / 429 with capped exponential backoff + jitter.
//  Clock skew: RequestTimeTooSkewed → offset from the server Date header → one retry.
//

import Foundation

nonisolated enum APIKeySyncTrigger: String, Codable, Sendable {
    case launch, foreground, manual, authFailure, credentialsChanged, configChanged, publish, rollback

    var title: String {
        switch self {
        case .launch: return "Launch"
        case .foreground: return "Foreground"
        case .manual: return "Manual"
        case .authFailure: return "Key rejected"
        case .credentialsChanged: return "R2 sign-in changed"
        case .configChanged: return "Setup changed"
        case .publish: return "Publish"
        case .rollback: return "Rollback"
        }
    }
}

nonisolated struct APIKeySyncSummary: Codable, Sendable, Equatable {
    var added = 0
    var changed = 0
    var removed = 0
    var disabled = 0
    var invalid = 0
    var total = 0

    var text: String {
        var parts = ["\(total) key\(total == 1 ? "" : "s")"]
        if added > 0 { parts.append("+\(added)") }
        if changed > 0 { parts.append("~\(changed) changed") }
        if removed > 0 { parts.append("−\(removed)") }
        if disabled > 0 { parts.append("\(disabled) disabled") }
        if invalid > 0 { parts.append("\(invalid) skipped") }
        return parts.joined(separator: " · ")
    }

    /// Counts only. Compares what this build would actually use before and after.
    static func diff(old: KeysDocument?, new: KeysDocument, env: KeysDocument.Env, now: Date = Date()) -> APIKeySyncSummary {
        let before = old?.usable(env: env, now: now) ?? [:]
        let after = new.usable(env: env, now: now)
        var s = APIKeySyncSummary()
        s.total = after.count
        for (id, entry) in after {
            if let prev = before[id] {
                if prev.trimmedValue != entry.trimmedValue { s.changed += 1 }
            } else {
                s.added += 1
            }
        }
        s.removed = before.keys.filter { after[$0] == nil }.count
        for p in APIProviderRegistry.keyed {
            guard let e = new.entry(for: p.id) else { continue }
            if e.isDisabled { s.disabled += 1 }
            else if e.trimmedValue.isEmpty { s.invalid += 1 }
        }
        return s
    }
}

nonisolated enum APIKeySyncOutcome: Sendable, Equatable {
    case applied(APIKeySyncSummary)
    case notModified
    case skipped(String)
    case failed(String)

    var isSuccess: Bool {
        switch self {
        case .applied, .notModified: return true
        case .skipped, .failed: return false
        }
    }

    var message: String {
        switch self {
        case .applied(let s): return "Updated · \(s.text)"
        case .notModified: return "Up to date"
        case .skipped(let why): return why
        case .failed(let why): return why
        }
    }
}

nonisolated struct APIKeySyncLogEntry: Codable, Sendable, Identifiable, Equatable {
    var id: UUID
    var date: Date
    var trigger: APIKeySyncTrigger
    var ok: Bool
    /// Already redacted.
    var message: String
    var requestID: String?
}

actor APIKeySync {
    static let shared = APIKeySync()

    private var inFlight: Task<APIKeySyncOutcome, Never>?
    private var lastCheck: Date?
    private var lastAuthSync: Date?
    private var clockOffset: TimeInterval = 0
    private var entries: [APIKeySyncLogEntry]

    static let foregroundThrottle: TimeInterval = 15 * 60
    static let authThrottle: TimeInterval = 60
    private static let maxAttempts = 3
    private static let maxLog = 50

    init() { entries = APIKeySyncLog.load() }

    // MARK: Public

    func sync(_ trigger: APIKeySyncTrigger, allowOlder: Bool = false) async -> APIKeySyncOutcome {
        if let inFlight { return await inFlight.value }
        if let reason = throttleReason(trigger) { return .skipped(reason) }
        let task = Task { await self.perform(trigger, allowOlder: allowOlder) }
        inFlight = task
        let outcome = await task.value
        inFlight = nil
        return outcome
    }

    func logEntries() -> [APIKeySyncLogEntry] { entries }

    func clearLog() {
        entries = []
        APIKeySync.persist(entries)
    }

    /// Encrypts `doc` with the stored passphrase and uploads it as keys.json, then applies it locally.
    func publish(_ doc: KeysDocument) async throws -> APIKeySyncSummary {
        let config = try requireConfig()
        let passphrase = try requirePassphrase()
        let credentials = try Self.credentials(for: config)
        var doc = doc
        doc.updatedAt = Date()
        doc.schemaVersion = KeysDocument.supportedSchema

        let salt = KeysCrypto.randomSalt()
        let key = try APIKeySyncSecrets.derivedKey(passphrase: passphrase, salt: salt, iterations: KeysCrypto.defaultIterations)
        let data = try KeysCrypto.sealDocument(doc, keyData: key, salt: salt)

        let engine = R2Engine.ephemeral(credentials: credentials)
        do {
            try await withSkewRetry {
                try await engine.putKeysObject(bucket: config.bucket, key: config.objectKey, data: data,
                                               clockOffset: self.clockOffset)
            }
        } catch {
            record(.publish, ok: false, message: Self.describe(error), requestID: (error as? R2Error)?.requestId)
            throw error
        }

        let old = APIKeyCache.loadDocument()
        let summary = APIKeySyncSummary.diff(old: old, new: doc, env: .current)
        var meta = APIKeyCache.loadMeta()
        meta.etag = nil                                   // next GET returns 200 + the new ETag
        meta.lastAppliedAt = Date()
        meta.documentUpdatedAt = doc.updatedAt
        try APIKeyCache.save(doc, meta: meta)
        await APIKeyResolver.shared.setSynced(doc)
        record(.publish, ok: true, message: "Published · \(summary.text)", requestID: nil)
        APIKeyEvents.shared.emit(.syncFinished(.applied(summary)))
        return summary
    }

    /// Fetches keys.json once with `config`/`passphrase` (not yet saved) and reports what it found.
    func testConnection(_ config: APIKeySyncConfig, passphrase: String?) async -> (ok: Bool, message: String) {
        guard config.isConfigured else { return (false, "Enter a bucket and object path.") }
        let credentials: R2Credentials
        do { credentials = try Self.credentials(for: config) } catch { return (false, Self.describe(error)) }
        let engine = R2Engine.ephemeral(credentials: credentials)
        do {
            let result = try await fetchWithRetry(engine, config, etag: nil)
            guard case .modified(let data, _) = result else { return (true, "Connected.") }
            guard let passphrase, !passphrase.isEmpty else {
                return (true, "Connected. keys.json found; enter the passphrase to open it.")
            }
            let doc = try KeysCrypto.openDocument(data, trusted: config.trustedKeyData) { salt, iterations in
                try APIKeySyncSecrets.derivedKey(passphrase: passphrase, salt: salt, iterations: iterations)
            }
            return (true, "Connected · keys.json opens · \(doc.usable(env: .current).count) usable keys.")
        } catch R2Error.objectMissing {
            return (true, "Connected. No keys.json yet: use Publish Keys to R2 to create it.")
        } catch {
            return (false, Self.describe(error))
        }
    }

    /// Drops the synced set (overrides stay). The next sync downloads it again.
    func forgetSyncedKeys() async {
        APIKeyCache.clear()
        await APIKeyResolver.shared.setSynced(nil)
        record(.manual, ok: true, message: "Forgot synced keys on this device.", requestID: nil)
        APIKeyEvents.shared.emit(.keysChanged)
    }

    /// Restores the previous synced set.
    func rollback() async throws -> Bool {
        guard let prev = try APIKeyCache.rollback() else { return false }
        await APIKeyResolver.shared.setSynced(prev)
        record(.rollback, ok: true, message: "Rolled back to the previous keys (\(prev.redactedSummary)).", requestID: nil)
        APIKeyEvents.shared.emit(.keysChanged)
        return true
    }

    // MARK: Pipeline

    private func throttleReason(_ trigger: APIKeySyncTrigger) -> String? {
        let now = Date()
        switch trigger {
        case .foreground:
            if let last = lastCheck, now.timeIntervalSince(last) < Self.foregroundThrottle { return "Checked recently" }
        case .authFailure:
            if let last = lastAuthSync, now.timeIntervalSince(last) < Self.authThrottle { return "Resynced recently" }
        default:
            break
        }
        return nil
    }

    private func perform(_ trigger: APIKeySyncTrigger, allowOlder: Bool) async -> APIKeySyncOutcome {
        APIKeyEvents.shared.emit(.syncStarted(trigger))
        var requestID: String?
        let outcome: APIKeySyncOutcome
        do {
            outcome = try await run(trigger, allowOlder: allowOlder)
        } catch {
            requestID = (error as? R2Error)?.requestId
            outcome = .failed(Self.describe(error))
        }
        switch outcome {
        case .skipped where trigger == .foreground || trigger == .launch:
            break                                          // don't fill the log with "not set up"
        default:
            record(trigger, ok: outcome.isSuccess, message: outcome.message, requestID: requestID)
        }
        APIKeyLog.logger.info("sync \(trigger.rawValue, privacy: .public): \(outcome.isSuccess ? "ok" : "not ok", privacy: .public)")
        APIKeyEvents.shared.emit(.syncFinished(outcome))
        return outcome
    }

    private func run(_ trigger: APIKeySyncTrigger, allowOlder: Bool) async throws -> APIKeySyncOutcome {
        guard let config = APIKeySyncSecrets.loadConfig(), config.isConfigured else {
            return .skipped(APIKeyError.notConfigured.localizedDescription)
        }
        guard let passphrase = APIKeySyncSecrets.loadPassphrase() else {
            return .skipped(APIKeyError.passphraseMissing.localizedDescription)
        }
        let credentials: R2Credentials
        do { credentials = try Self.credentials(for: config) }
        catch { return .skipped(APIKeyError.noCredentials.localizedDescription) }

        if trigger == .authFailure { lastAuthSync = Date() }

        let cached = APIKeyCache.loadDocument()
        var meta = APIKeyCache.loadMeta()
        let engine = R2Engine.ephemeral(credentials: credentials)
        // No readable cache (wiped Keychain, first run) → never send the old ETag.
        let result = try await fetchWithRetry(engine, config, etag: cached == nil ? nil : meta.etag)

        lastCheck = Date()
        meta.lastCheckedAt = Date()

        switch result {
        case .notModified:
            APIKeyCache.saveMeta(meta)
            return .notModified

        case .modified(let data, let etag):
            let doc = try KeysCrypto.openDocument(data, trusted: config.trustedKeyData) { salt, iterations in
                try APIKeySyncSecrets.derivedKey(passphrase: passphrase, salt: salt, iterations: iterations)
            }
            if !allowOlder, let cached, doc.updatedAt < cached.updatedAt {
                APIKeyCache.saveMeta(meta)
                throw APIKeyError.olderThanCurrent
            }
            let summary = APIKeySyncSummary.diff(old: cached, new: doc, env: .current)
            meta.etag = etag
            meta.lastAppliedAt = Date()
            meta.documentUpdatedAt = doc.updatedAt
            try APIKeyCache.save(doc, meta: meta)
            await APIKeyResolver.shared.setSynced(doc)
            return .applied(summary)
        }
    }

    private func fetchWithRetry(_ engine: R2Engine, _ config: APIKeySyncConfig,
                                etag: String?) async throws -> R2Engine.ConditionalResult {
        var attempt = 0
        while true {
            do {
                return try await withSkewRetry {
                    try await engine.getObjectConditional(bucket: config.bucket, key: config.objectKey,
                                                          ifNoneMatch: etag, clockOffset: self.clockOffset)
                }
            } catch {
                attempt += 1
                guard attempt < Self.maxAttempts, Self.isRetryable(error), !Task.isCancelled else { throw error }
                try await Task.sleep(nanoseconds: UInt64(Self.backoff(attempt: attempt) * 1_000_000_000))
            }
        }
    }

    /// Runs `body`; on RequestTimeTooSkewed adopts the server clock and runs it once more.
    private func withSkewRetry<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch R2KeysTransportError.clockSkewed(let serverDate) {
            guard let serverDate else { throw APIKeyError.clockSkewed }
            clockOffset = serverDate.timeIntervalSince(Date())
            APIKeyLog.logger.notice("clock offset applied: \(Int(self.clockOffset), privacy: .public) s")
            do { return try await body() }
            catch R2KeysTransportError.clockSkewed { throw APIKeyError.clockSkewed }
        }
    }

    // MARK: Helpers

    static func backoff(attempt: Int, jitter: Double = Double.random(in: 0.5...1.5)) -> TimeInterval {
        min(pow(2, Double(attempt)), 30) * jitter
    }

    static func isRetryable(_ error: Error) -> Bool {
        guard let e = error as? R2Error else { return false }
        switch e {
        case .requestTimeout, .ioError: return true
        case .httpError(let status, _, _): return status == 429 || status >= 500
        default: return false
        }
    }

    private static func credentials(for config: APIKeySyncConfig) throws -> R2Credentials {
        switch config.source {
        case .r2SignIn:
            do { return try R2AuthManager.shared.requireCredentials() }
            catch { throw APIKeyError.noCredentials }
        case .dedicated:
            guard let c = config.dedicated, c.isComplete else { throw APIKeyError.noCredentials }
            return c
        }
    }

    private func requireConfig() throws -> APIKeySyncConfig {
        guard let c = APIKeySyncSecrets.loadConfig(), c.isConfigured else { throw APIKeyError.notConfigured }
        return c
    }

    private func requirePassphrase() throws -> String {
        guard let p = APIKeySyncSecrets.loadPassphrase() else { throw APIKeyError.passphraseMissing }
        return p
    }

    static func describe(_ error: Error) -> String {
        let text: String
        switch error {
        case R2Error.objectMissing:
            text = "No keys.json at that path yet. Use Publish Keys to R2 to create it."
        case R2Error.bucketMissing:
            text = "That bucket doesn't exist or this key can't see it."
        case let e as R2Error:
            text = e.errorDescription ?? "R2 error."
        case let e as APIKeyError:
            text = e.errorDescription ?? "Key error."
        default:
            text = error.localizedDescription
        }
        return APIKeyRedaction.scrub(text)
    }

    private func record(_ trigger: APIKeySyncTrigger, ok: Bool, message: String, requestID: String?) {
        entries.insert(APIKeySyncLogEntry(id: UUID(), date: Date(), trigger: trigger, ok: ok,
                                          message: APIKeyRedaction.scrub(message), requestID: requestID), at: 0)
        if entries.count > Self.maxLog { entries.removeLast(entries.count - Self.maxLog) }
        APIKeySync.persist(entries)
    }

    private static func persist(_ entries: [APIKeySyncLogEntry]) { APIKeySyncLog.save(entries) }
}

/// Sync log on disk (no secrets: time, trigger, outcome text, cf-ray).
nonisolated enum APIKeySyncLog {
    private static var url: URL { APIKeyCache.directory.appendingPathComponent("sync-log.json") }

    static func load() -> [APIKeySyncLogEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? KeysCoding.decoder().decode([APIKeySyncLogEntry].self, from: data)) ?? []
    }

    static func save(_ entries: [APIKeySyncLogEntry]) {
        guard let data = try? KeysCoding.encoder().encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
