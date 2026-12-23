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
//  and the newest record wins when merging devices. Stored in GrimStore (`StoreKey.seasonLayouts`).
//

import Foundation

/// One layout choice for a title. Keyed by `MediaDetail.id`.
struct SeasonLayoutEntry: Codable, Identifiable, Hashable {
    var id: String
    var sizes: [Int]?
    var updated: Date
    var removed: Bool
    /// Beta. true: the add-on's episodes are the TAIL of the layout (earlier seasons are missing), so they are
    /// matched to the end of the layout and the missing seasons are skipped. nil / false: the old behaviour.
    /// Optional so records written before this existed (and by other devices) still decode.
    var ignoreMissing: Bool? = nil
    /// Beta, only with `ignoreMissing`: also generate the missing episodes (info from TVMaze / TMDB, no add-on source).
    var fillMissing: Bool? = nil
}

@MainActor
final class SeasonLayoutStore {
    static let shared = SeasonLayoutStore()

    private let store = GrimStore.shared
    /// Every record, including removed ones (needed for sync).
    private var records: [String: SeasonLayoutEntry]

    private init() {
        if let decoded = GrimStore.shared.load([SeasonLayoutEntry].self, .seasonLayouts) {
            records = Self.byID(Self.pruned(decoded))
        } else if let old = UserDefaults.standard.dictionary(forKey: "qrmzi.seasonLayouts.v1") as? [String: [Int]] {
            // Very old installs: carry the v1 layouts over.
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

    /// The saved layout as typed (e.g. [14, 34, 31, 32, 37, 36, 7]), before it is fitted to the add-on's episodes.
    func savedSizes(for id: String) -> [Int]? { sizes(for: id) }

    func ignoresMissing(_ id: String) -> Bool { has(id) && records[id]?.ignoreMissing == true }
    func fillsMissing(_ id: String) -> Bool { ignoresMissing(id) && records[id]?.fillMissing == true }

    /// Saving a new layout keeps both beta switches as they were.
    func set(_ sizes: [Int], for id: String) {
        let ignore = ignoresMissing(id), fill = fillsMissing(id)
        records[id] = SeasonLayoutEntry(id: id, sizes: sizes, updated: Date(), removed: false,
                                        ignoreMissing: ignore ? true : nil, fillMissing: fill ? true : nil)
        changed()
    }

    /// Beta switch; only meaningful while a layout is saved. Turning it off also turns Fill off.
    func setIgnoreMissing(_ on: Bool, for id: String) {
        guard let r = records[id], !r.removed, r.sizes != nil, ignoresMissing(id) != on else { return }
        records[id] = SeasonLayoutEntry(id: id, sizes: r.sizes, updated: Date(), removed: false,
                                        ignoreMissing: on ? true : nil,
                                        fillMissing: (on && fillsMissing(id)) ? true : nil)
        changed()
    }

    /// Beta switch under Ignore Missing: generate the missing episodes instead of leaving them out.
    func setFillMissing(_ on: Bool, for id: String) {
        guard let r = records[id], ignoresMissing(id), fillsMissing(id) != on else { return }
        records[id] = SeasonLayoutEntry(id: id, sizes: r.sizes, updated: Date(), removed: false,
                                        ignoreMissing: true, fillMissing: on ? true : nil)
        changed()
    }

    func clear(_ id: String) {
        guard has(id) else { return }
        records[id] = SeasonLayoutEntry(id: id, sizes: nil, updated: Date(), removed: true)
        changed()
    }

    /// The add-on's link changed: keep its records under the new one.
    func moveAddon(from old: String, to new: String) {
        guard let moved = AddonMove.records(records, from: old, to: new, id: \.id, updated: \.updated) else { return }
        records = moved
        persist()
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
        store.save(Array(records.values), .seasonLayouts)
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

    /// One season to build: `fill` generated episodes (numbers 1...fill) come first, then `count` real ones
    /// starting at number `first`.
    typealias Slot = (season: Int, fill: Int, first: Int, count: Int)

    /// Normal mode: the add-on's episodes fill the layout from the start (see `normalized`).
    /// Ignore Missing: when the add-on has FEWER episodes than the layout, they are the tail of the layout.
    /// Wholly missing seasons are skipped (or, with `fill`, generated), and a season that is only partly there
    /// starts at its real episode number. Layout 14,34,31,32,37,36,7 with 43 episodes gives S6 (36) and S7 (7);
    /// with `fill` S1-S5 are generated as well.
    static func plan(_ sizes: [Int], total: Int, ignoreMissing: Bool, fill: Bool = false) -> [Slot] {
        let positive = sizes.filter { $0 > 0 }
        let sum = positive.reduce(0, +)
        guard ignoreMissing, total < sum else {
            return normalized(sizes, total: total).enumerated()
                .map { (season: $0.offset + 1, fill: 0, first: 1, count: $0.element) }
        }
        var skip = sum - total
        var out: [Slot] = []
        for (i, size) in positive.enumerated() {
            if skip >= size {
                skip -= size
                if fill { out.append((season: i + 1, fill: size, first: size + 1, count: 0)) }
                continue
            }
            out.append((season: i + 1, fill: fill ? skip : 0, first: skip + 1, count: size - skip))
            skip = 0
        }
        return out
    }

    /// An episode the add-on doesn't list. With an IMDb show id it gets the Stremio video id `tt…:season:episode`
    /// (the add-on may still answer it); otherwise a private id that never reaches an add-on.
    private static func filler(season: Int, number: Int, of d: MediaDetail) -> Episode {
        let id: String
        if let imdb = OMDBStore.parseIMDbID(d.itemID) { id = "\(imdb):\(season):\(number)" }
        else { id = "filler|\(d.itemID)|\(season)|\(number)" }
        return Episode(id: id, mediaID: d.itemID, type: d.type, title: "Episode \(number)",
                       season: season, number: number, thumbnail: nil, overview: nil, isFiller: true)
    }

    /// Returns the detail with its regular episodes renumbered by the saved layout. Specials (season 0) stay as they are.
    func apply(to d: MediaDetail) -> MediaDetail {
        guard let saved = sizes(for: d.id) else { return d }
        let regular = d.episodes.filter { $0.season != 0 }   // already in (season, number) order
        let specials = d.episodes.filter { $0.season == 0 }
        let ignore = records[d.id]?.ignoreMissing == true
        let slots = Self.plan(saved, total: regular.count, ignoreMissing: ignore,
                              fill: ignore && records[d.id]?.fillMissing == true)

        var out: [Episode] = []
        var index = 0
        for slot in slots {
            if slot.fill > 0 {
                for n in 1...slot.fill { out.append(Self.filler(season: slot.season, number: n, of: d)) }
            }
            for n in 0..<slot.count {
                let e = regular[index + n]
                out.append(Episode(id: e.id, mediaID: e.mediaID, type: e.type, title: e.title,
                                   season: slot.season, number: slot.first + n, thumbnail: e.thumbnail, overview: e.overview))
            }
            index += slot.count
        }
        return MediaDetail(itemID: d.itemID, type: d.type, name: d.name, overview: d.overview,
                           poster: d.poster, background: d.background, genres: d.genres,
                           releaseInfo: d.releaseInfo, episodes: out + specials, addonID: d.addonID)
    }
}
