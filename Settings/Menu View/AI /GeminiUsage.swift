//
//  GeminiUsage.swift
//  Grim
//
//  Created by rs on 26/10/2026.
//


//
//  GeminiUsage.swift
//  Gemini engine — local usage meter for the free tier.
//
//  Google doesn't expose remaining quota through the API, so this counts what THIS app sends.
//  Daily quotas reset at midnight Pacific time, so days roll over then. Quotas are per Google
//  project and per model; other apps using the same key aren't counted.
//

import Foundation

@MainActor
final class GeminiUsage: ObservableObject {
    static let shared = GeminiUsage()

    struct Day: Codable, Equatable {
        var key: String
        var requests = 0
        var promptTokens = 0
        var outputTokens = 0          // answer + thinking
        var limitHits = 0             // 429s received
    }

    @Published private(set) var today: Day
    /// Your daily request limit from AI Studio. 0 = just count, no bar.
    @Published var dailyRequestLimit: Int { didSet { defaults.set(dailyRequestLimit, forKey: Keys.limit) } }
    /// Your per-minute request limit. 0 = don't warn.
    @Published var perMinuteLimit: Int { didSet { defaults.set(perMinuteLimit, forKey: Keys.rpm) } }

    private enum Keys {
        static let day = "gemini.usage.day"
        static let limit = "gemini.usage.dailyLimit"
        static let rpm = "gemini.usage.rpm"
    }

    private let defaults = UserDefaults.standard
    private var recent: [Date] = []

    private static let pacific: TimeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current

    private static func dayKey(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = pacific
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    private init() {
        dailyRequestLimit = defaults.integer(forKey: Keys.limit)
        perMinuteLimit = defaults.integer(forKey: Keys.rpm)
        if let data = defaults.data(forKey: Keys.day),
           let saved = try? JSONDecoder().decode(Day.self, from: data) {
            today = saved
        } else {
            today = Day(key: Self.dayKey())
        }
        rollIfNeeded()
    }

    // MARK: Recording

    /// Call once per request sent.
    func noteRequest() {
        rollIfNeeded()
        today.requests += 1
        recent.append(Date())
        save()
    }

    func noteTokens(prompt: Int?, output: Int?, thoughts: Int?) {
        rollIfNeeded()
        today.promptTokens += prompt ?? 0
        today.outputTokens += (output ?? 0) + (thoughts ?? 0)
        save()
    }

    func noteLimitHit() {
        rollIfNeeded()
        today.limitHits += 1
        save()
    }

    func resetToday() {
        today = Day(key: Self.dayKey())
        recent = []
        save()
    }

    // MARK: Reading

    var requestsInLastMinute: Int {
        let cutoff = Date().addingTimeInterval(-60)
        return recent.filter { $0 > cutoff }.count
    }

    /// 0...1, nil when no daily limit is set.
    var fraction: Double? {
        dailyRequestLimit > 0 ? min(1, Double(today.requests) / Double(dailyRequestLimit)) : nil
    }

    var remaining: Int? {
        dailyRequestLimit > 0 ? max(0, dailyRequestLimit - today.requests) : nil
    }

    /// Next midnight Pacific.
    var nextReset: Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.pacific
        return cal.nextDate(after: Date(), matching: DateComponents(hour: 0, minute: 0, second: 0),
                            matchingPolicy: .nextTime) ?? Date().addingTimeInterval(86_400)
    }

    /// Re-checks the day (call when a screen appears).
    func refresh() { rollIfNeeded() }

    // MARK: Internals

    private func rollIfNeeded() {
        let key = Self.dayKey()
        if today.key != key {
            today = Day(key: key)
            save()
        }
        let cutoff = Date().addingTimeInterval(-60)
        recent.removeAll { $0 <= cutoff }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(today) { defaults.set(data, forKey: Keys.day) }
    }
}