//
//  SeasonLayoutStore.swift
//  Grim
//
//  Created by rs on 20/10/2026.
//
//  Fixes add-ons that list a show as one long season (e.g. S1 E1-60 where IMDb / TMDB
//  have S1 = 29 and S2 = 31). Only the season / episode NUMBERS are remapped; every
//  episode keeps its own `id`, so streams, subtitles and watch progress still match.
//  Saved per title as episode counts per season, e.g. [29, 31].
//
//  Synced through StreamContinueBundle (Drive): a reset stays as a "removed" record,
//  and the newest record wins when merging devices.
//

import Foundation

/// One layout choice for a title. Keyed by `MediaDetail.id`.
struct SeasonLayoutEntry: Codable, Identifiable, Hashable {
    var id: String
    var sizes: [Int]?
    var updated: Date
    var removed: Bool
}

@MainActor
final class SeasonLayoutStore {
    static let shared = SeasonLayoutStore()

    private let defaults = UserDefaults.standard
    private let key = "qrmzi.seasonLayouts.v2"
    /// Every record, including removed ones (needed for sync).
    private var records: [String: SeasonLayoutEntry]

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: "qrmzi.seasonLayouts.v2"),
           let decoded = try? JSONDecoder().decode([SeasonLayoutEntry].self, from: data) {
            records = Self.byID(Self.pruned(decoded))
        } else if let old = d.dictionary(forKey: "qrmzi.seasonLayouts.v1") as? [String: [Int]] {
            // First launch after the sync upgrade: carry the v1 layouts over.
            let now = Date()
            records = old.reduce(into: [:]) { out, pair in
                out[pair.key] = SeasonLayoutEntry(id: pair.key, sizes: pair.value, updated: now, removed: false)
            }
            persist()
        } else {
            records = [:]
        }
    }

    private func sizes(for id: String) -> [Int]? {
        guard let r = records[id], !r.removed, let s = r.sizes, !s.isEmpty else { return nil }
        return s
    }

    func has(_ id: String) -> Bool { sizes(for: id) != nil }

    func set(_ sizes: [Int], for id: String) {
        records[id] = SeasonLayoutEntry(id: id, sizes: sizes, updated: Date(), removed: false)
        changed()
    }

    func clear(_ id: String) {
        guard has(id) else { return }
        records[id] = SeasonLayoutEntry(id: id, sizes: nil, updated: Date(), removed: true)
        changed()
    }

    // MARK: Sync

    /// Copy of every record (resets included), for Drive sync.
    func snapshot() -> [SeasonLayoutEntry] { Array(records.values) }

    /// Merges records from another device: per title the most recently changed one wins.
    /// Does not post `streamSyncDirty` (no sync loop).
    func merge(_ remote: [SeasonLayoutEntry]) {
        for r in remote {
            if let l = records[r.id], l.updated >= r.updated { continue }
            records[r.id] = r
        }
        records = Self.byID(Self.pruned(Array(records.values)))
        persist()
    }

    // MARK: Internals

    private func changed() {
        persist()
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    private static func byID(_ list: [SeasonLayoutEntry]) -> [String: SeasonLayoutEntry] {
        Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updated >= b.updated ? a : b })
    }

    /// Reset records older than 180 days are dropped.
    private static func pruned(_ list: [SeasonLayoutEntry]) -> [SeasonLayoutEntry] {
        let cutoff = Date().addingTimeInterval(-180 * 24 * 60 * 60)
        return list.filter { !($0.removed && $0.updated < cutoff) }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(Array(records.values)) { defaults.set(data, forKey: key) }
    }

    /// Fits the sizes to `total` episodes: too many are cut off, and the last season takes any rest.
    static func normalized(_ sizes: [Int], total: Int) -> [Int] {
        var out: [Int] = []
        var left = total
        for size in sizes where size > 0 && left > 0 {
            let take = min(size, left)
            out.append(take)
            left -= take
        }
        if left > 0 { if out.isEmpty { out = [left] } else { out[out.count - 1] += left } }
        return out
    }

    /// Returns the detail with its regular episodes renumbered by the saved layout. Specials (season 0) stay as they are.
    func apply(to d: MediaDetail) -> MediaDetail {
        guard let saved = sizes(for: d.id) else { return d }
        let regular = d.episodes.filter { $0.season != 0 }   // already in (season, number) order
        let specials = d.episodes.filter { $0.season == 0 }
        let sizes = Self.normalized(saved, total: regular.count)

        var out: [Episode] = []
        var index = 0
        for (s, size) in sizes.enumerated() {
            for n in 0..<size {
                let e = regular[index + n]
                out.append(Episode(id: e.id, mediaID: e.mediaID, type: e.type, title: e.title,
                                   season: s + 1, number: n + 1, thumbnail: e.thumbnail, overview: e.overview))
            }
            index += size
        }
        return MediaDetail(itemID: d.itemID, type: d.type, name: d.name, overview: d.overview,
                           poster: d.poster, background: d.background, genres: d.genres,
                           releaseInfo: d.releaseInfo, episodes: out + specials, addonID: d.addonID)
    }
}
