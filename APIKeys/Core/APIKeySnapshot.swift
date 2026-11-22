//
//  APIKeySnapshot.swift
//  Grim
//
//  Created by rs on 23/11/2026.
//


//
//  APIKeySnapshot.swift
//  Grim · API Keys
//
//  Synchronous, thread-safe copy of the resolved keys, for call sites that can't await the
//  resolver actor (ObservableObject stores, sync key closures). The resolver rewrites it on every
//  change; before the resolver has bootstrapped, the first read primes it from the Keychain,
//  the encrypted cache and the old storage with the same precedence.
//
//  APIKeyNetwork: an ephemeral URLSession for providers whose key must go in the URL (OMDB,
//  TMDB v3, SerpApi …) so the URL never lands in the on-disk URLCache, plus a fire-and-forget
//  401/403 report that starts the resync / auto-heal path.
//

import Foundation
import os

nonisolated enum APIKeySnapshot {
    private struct State: Sendable {
        var primed = false
        var secrets: [APIProviderID: APISecret] = [:]
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    /// The key the resolver would use now (override > synced > old copy), or nil.
    static func secret(_ id: APIProviderID) -> APISecret? {
        let cached = state.withLock { s -> APISecret?? in s.primed ? .some(s.secrets[id]) : .none }
        if let hit = cached { return hit }
        prime()
        return state.withLock { $0.secrets[id] }
    }

    static func has(_ id: APIProviderID) -> Bool { secret(id) != nil }

    /// Called by the resolver after every change.
    static func replace(_ secrets: [APIProviderID: APISecret]) {
        state.withLock { $0 = State(primed: true, secrets: secrets) }
    }

    /// A local override was just written: it wins over everything, so it can be used right away.
    static func setOverride(_ id: APIProviderID, _ secret: APISecret?) {
        state.withLock {
            $0.primed = true
            $0.secrets[id] = secret
        }
    }

    private static func prime() {
        let doc = APIKeyCache.loadDocument()
        let env = KeysDocument.Env.current
        var out: [APIProviderID: APISecret] = [:]
        for p in APIProviderRegistry.keyed {
            let (r, _) = APIKeyResolver.resolve(override: APIKeyStore.load(p.id), synced: doc?.entry(for: p.id),
                                                legacy: LegacyKeyReader.value(for: p), env: env, now: Date())
            if let r { out[p.id] = r.secret }
        }
        state.withLock {
            guard !$0.primed else { return }      // the resolver got there first
            $0 = State(primed: true, secrets: out)
        }
    }
}

nonisolated enum APIKeyNetwork {
    /// No disk cache, no cookies. Use it for every request that carries a key in its URL.
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpCookieStorage = nil
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c)
    }()

    /// 401/403 (or the provider's own "bad key" answer) from a store that doesn't use `withKey`.
    /// Marks the key invalid and resyncs once (throttled); a new key arrives as `.keysChanged`.
    static func reportBadKey(_ id: APIProviderID, status: Int) {
        Task.detached(priority: .utility) { _ = await APIKeyResolver.shared.reportFailure(id, status: status) }
    }

    /// A key that just worked clears an earlier "Invalid" mark.
    static func reportGoodKey(_ id: APIProviderID) {
        Task.detached(priority: .utility) { await APIKeyResolver.shared.markValid(id) }
    }
}
