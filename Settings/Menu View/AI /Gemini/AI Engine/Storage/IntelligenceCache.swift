//
//  IntelligenceCache.swift
//  Storage — cached retrieval results with per-category lifetimes.
//
//  This is also Grim's source repository: each entry keeps the full source metadata
//  (URL, title, domain, publication date, retrieval time, excerpt, verification), so a
//  separate SourceRepository would only duplicate it.
//
//  Rules:
//  • lifetimes come from CachePolicy (user-configurable), never hardcoded at the call site
//  • lookup() reports .expired explicitly — callers must refresh, or label the result as stale
//  • expired entries are kept for a grace period only so they can be shown, clearly labelled,
//    when a refresh fails; they are never presented as current
//

import Foundation

/// Per-category time-to-live. Stored in UserDefaults; edited in Settings → Live Intelligence.
struct CachePolicy: Codable, Equatable, Sendable {
    var ttl: [String: TimeInterval]

    static let defaults: [InformationCategory: TimeInterval] = [
        .breakingNews:     10 * 60,       // 5–15 min suggested
        .prices:           15 * 60,       // 5–30 min suggested
        .softwareVersions: 6 * 3600,
        .technicalDocs:    12 * 3600,     // 6–24 h suggested
        .websiteInfo:      1 * 3600,
        .statistics:       24 * 3600,
        .generalReference: 48 * 3600,     // 24 h or longer
        .conversational:   0,
        .weather:          20 * 60,
        .localTime:        0,             // computed on the device every time
    ]

    /// Allowed range for each slider in Settings.
    static func range(for c: InformationCategory) -> ClosedRange<TimeInterval> {
        switch c {
        case .breakingNews:     return 60...3600
        case .prices:           return 60...6 * 3600
        case .softwareVersions, .technicalDocs, .websiteInfo: return 600...7 * 86_400
        case .statistics, .generalReference: return 3600...30 * 86_400
        case .conversational, .localTime: return 0...0
        case .weather:          return 300...3 * 3600
        }
    }

    init(ttl: [InformationCategory: TimeInterval] = CachePolicy.defaults) {
        self.ttl = Dictionary(uniqueKeysWithValues: ttl.map { ($0.key.rawValue, $0.value) })
    }

    func lifetime(for c: InformationCategory) -> TimeInterval {
        ttl[c.rawValue] ?? Self.defaults[c] ?? 3600
    }

    mutating func set(_ value: TimeInterval, for c: InformationCategory) {
        let r = Self.range(for: c)
        ttl[c.rawValue] = min(max(value, r.lowerBound), r.upperBound)
    }
}

actor IntelligenceCache {
    static let shared = IntelligenceCache()

    struct Entry: Codable, Equatable, Sendable {
        var key: String
        var category: InformationCategory
        var question: String
        var retrievalMethod: String
        var searchQueries: [String]
        var sources: [RetrievedSource]
        var supports: [ClaimSupport]
        /// The grounding model's search notes (untrusted, model-written).
        var findings: String?
        var conflicts: [String]
        var notes: [String]
        var searchSuggestionsHTML: String?
        var fetchedAt: Date
        var expiresAt: Date
    }

    enum Lookup: Equatable {
        case fresh(Entry)
        case expired(Entry)
        case miss
    }

    private var entries: [String: Entry] = [:]
    private var loaded = false
    private let fileURL: URL?
    private let maxEntries = 200
    /// Expired entries are kept this long so a failed refresh can show them, labelled as stale.
    private let staleGrace: TimeInterval = 7 * 86_400

    /// `fileURL: nil` keeps the cache in memory only (tests).
    init(fileURL: URL? = IntelligenceCache.defaultFileURL) {
        self.fileURL = fileURL
    }

    static var defaultFileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("LiveIntelligenceCache.json")
    }

    // MARK: Keys

    /// Same question (ignoring case, spacing and punctuation) in the same category → same entry.
    static func key(question: String, category: InformationCategory) -> String {
        let folded = question.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let words = folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return category.rawValue + "|" + words.joined(separator: " ")
    }

    // MARK: API

    func lookup(_ key: String, now: Date = Date()) -> Lookup {
        loadIfNeeded()
        guard let e = entries[key] else { return .miss }
        return now < e.expiresAt ? .fresh(e) : .expired(e)
    }

    func store(_ entry: Entry) {
        loadIfNeeded()
        entries[entry.key] = entry
        prune(now: Date())
        persist()
    }

    func remove(_ key: String) {
        loadIfNeeded()
        entries[key] = nil
        persist()
    }

    func removeAll() {
        entries = [:]
        loaded = true
        persist()
    }

    func count() -> Int {
        loadIfNeeded()
        return entries.count
    }

    // MARK: Persistence

    private func prune(now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.expiresAt) < staleGrace }
        if entries.count > maxEntries {
            let keep = entries.values.sorted { $0.fetchedAt > $1.fetchedAt }.prefix(maxEntries)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0) })
        }
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else { return }
        entries = decoded
        prune(now: Date())
    }

    private func persist() {
        guard let fileURL, let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
