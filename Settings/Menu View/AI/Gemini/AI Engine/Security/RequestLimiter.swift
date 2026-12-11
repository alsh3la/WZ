//
//  RequestLimiter.swift
//  Security — per-host pacing and the daily free-tier budget for Google Search grounding.
//
//  Free plan: Grounding with Google Search is free only on gemini-2.5-flash / -flash-lite,
//  up to 500 requests per day shared by both (ai.google.dev/gemini-api/docs/pricing, checked
//  2026-11-26). Quotas reset at midnight Pacific, so this counter rolls over then too.
//

import Foundation

/// Spaces requests to the same host (default 1 s apart) and refuses to queue for too long.
actor HostRateLimiter {
    static let shared = HostRateLimiter()

    private var nextAllowed: [String: Date] = [:]
    private let minInterval: TimeInterval
    private let maxWait: TimeInterval

    init(minInterval: TimeInterval = 1.0, maxWait: TimeInterval = 6) {
        self.minInterval = minInterval
        self.maxWait = maxWait
    }

    struct Busy: Error {}

    func acquire(host: String) async throws {
        let key = host.lowercased()
        let now = Date()
        let slot = max(now, nextAllowed[key] ?? now)
        let wait = slot.timeIntervalSince(now)
        guard wait <= maxWait else { throw Busy() }
        nextAllowed[key] = slot.addingTimeInterval(minInterval)
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }
}

/// Counts grounded requests per Pacific day against the user's budget (default 450, under the 500 free RPD).
actor SearchQuotaTracker {
    static let shared = SearchQuotaTracker()

    private let defaults: UserDefaults
    private let key = "ai.grounding.quotaDay"
    private struct Day: Codable { var day: String; var used: Int }

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private static let pacific = TimeZone(identifier: "America/Los_Angeles") ?? .current

    static func dayKey(_ date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = pacific
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func load(now: Date) -> Day {
        let today = Self.dayKey(now)
        if let data = defaults.data(forKey: key), let d = try? JSONDecoder().decode(Day.self, from: data), d.day == today { return d }
        return Day(day: today, used: 0)
    }

    private func save(_ d: Day) {
        if let data = try? JSONEncoder().encode(d) { defaults.set(data, forKey: key) }
    }

    func used(now: Date = Date()) -> Int { load(now: now).used }

    /// Reserves one request. False when today's budget is spent (budget 0 = unlimited).
    func reserve(budget: Int, now: Date = Date()) -> Bool {
        var d = load(now: now)
        if budget > 0 && d.used >= budget { return false }
        d.used += 1
        save(d)
        return true
    }

    /// Google said the quota is exhausted: stop trying until the day rolls over.
    func markExhausted(budget: Int, now: Date = Date()) {
        var d = load(now: now)
        d.used = max(d.used, max(budget, 1))
        save(d)
    }
}
