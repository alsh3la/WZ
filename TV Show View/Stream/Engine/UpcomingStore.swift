//
//  UpcomingStore.swift
//  Grim
//
//  Created by rs on 31/10/2026.
//


//
//  UpcomingEpisodes.swift
//  Grim
//
//  "Show Upcoming Episodes": lists the episodes TVMaze and / or Trakt know about that come AFTER the add-on's
//  last episode (not aired yet, or aired but the add-on is behind). They are filler rows: info only,
//  never picked by Resume, the player queue or auto-advance.
//
//  Source per show = the TV Calendar's air-times source (TVCalSource.effective: the show's pin, else the
//  calendar setting). Auto uses both: an episode either one lists is added, its title from TVMaze first, and it
//  counts as aired when either source says so (the earlier release wins). Trakt data comes from TraktAirStore,
//  which the title page fills when it opens.
//

import Foundation

/// Per-title switch. On by default; only the titles switched OFF are stored (GrimStore `StoreKey.upcomingOff`).
/// Local to this device (not part of the Drive sync).
@MainActor
final class UpcomingStore {
    static let shared = UpcomingStore()
    private var off: Set<String>

    private init() { off = Set(GrimStore.shared.load([String].self, .upcomingOff) ?? []) }

    func isOn(_ id: String) -> Bool { !off.contains(id) }

    func set(_ on: Bool, for id: String) {
        if on { off.remove(id) } else { off.insert(id) }
        GrimStore.shared.save(off.sorted(), .upcomingOff)
    }

    func moveAddon(from old: String, to new: String) {
        let moved = Set(off.map { AddonMove.key($0, from: old, to: new) ?? $0 })
        guard moved != off else { return }
        off = moved
        GrimStore.shared.save(off.sorted(), .upcomingOff)
    }
}

enum UpcomingEpisodes {
    /// One episode after the add-on's last, as a source reports it.
    private struct Candidate {
        let season: Int
        let number: Int
        var title: String?
        var aired: Bool
    }

    @MainActor
    static func apply(to d: MediaDetail) -> MediaDetail {
        guard d.episodes.count > 1, UpcomingStore.shared.isOn(d.id) else { return d }
        let real = d.episodes.filter { !$0.isFiller && $0.season != 0 }
        guard let last = real.max(by: { ($0.season, $0.number) < ($1.season, $1.number) }) else { return d }

        let source = TVCalSource.effective(for: d.itemID)
        var found: [String: Candidate] = [:]
        var order: [String] = []
        func add(_ c: Candidate) {
            let k = "\(c.season)|\(c.number)"
            if var have = found[k] {
                have.title = have.title ?? c.title
                have.aired = have.aired || c.aired   // the earlier release wins
                found[k] = have
            } else {
                found[k] = c
                order.append(k)
            }
        }
        if source != .trakt { tvmazeCandidates(d, after: last).forEach(add) }
        if source != .tvmaze { traktCandidates(d, after: last).forEach(add) }

        let taken = Set(d.episodes.map { "\($0.season)|\($0.number)" })
        var extra: [Episode] = []
        for k in order where !taken.contains(k) {
            guard let c = found[k] else { continue }
            let id = OMDBStore.parseIMDbID(d.itemID).map { "\($0):\(c.season):\(c.number)" }
                ?? "filler|\(d.itemID)|\(c.season)|\(c.number)"
            let title = (c.title?.isEmpty == false ? c.title : nil) ?? "Episode \(c.number)"
            extra.append(Episode(id: id, mediaID: d.itemID, type: d.type,
                                 title: title, season: c.season, number: c.number,
                                 thumbnail: nil, overview: nil,
                                 isFiller: true, isUpcoming: !c.aired))
        }
        guard !extra.isEmpty else { return d }
        extra.sort { ($0.season, $0.number) < ($1.season, $1.number) }

        let regular = d.episodes.filter { $0.season != 0 }
        let specials = d.episodes.filter { $0.season == 0 }
        return MediaDetail(itemID: d.itemID, type: d.type, name: d.name, overview: d.overview,
                           poster: d.poster, background: d.background, genres: d.genres,
                           releaseInfo: d.releaseInfo, episodes: regular + extra + specials, addonID: d.addonID)
    }

    /// TVMaze episodes after `last`. Safety: only when the add-on's numbering matches TVMaze's (its last episode
    /// exists there). Otherwise (e.g. one long season) "after the last episode" would be meaningless.
    @MainActor
    private static func tvmazeCandidates(_ d: MediaDetail, after last: Episode) -> [Candidate] {
        let tvmaze = TVMazeStore.shared
        guard tvmaze.isEnabled else { return [] }
        let q = tvmaze.query(showKey: d.itemID, title: d.name)
        let known = tvmaze.episodes(for: q)
        guard !known.isEmpty, tvmaze.episode(for: q, season: last.season, number: last.number) != nil else { return [] }
        return known.compactMap { e in
            guard !e.isSpecial, let n = e.number, e.releaseDay != nil, (e.season, n) > (last.season, last.number) else { return nil }
            return Candidate(season: e.season, number: n, title: e.name, aired: e.hasAired)
        }
    }

    /// Trakt episodes after `last` (seasons of Trakt's last and next episode). Same safety rule as TVMaze.
    @MainActor
    private static func traktCandidates(_ d: MediaDetail, after last: Episode) -> [Candidate] {
        guard let s = TraktAirStore.shared.schedule(for: d.itemID),
              s.episode(season: last.season, number: last.number) != nil else { return [] }
        let now = Date()
        return s.episodes.compactMap { e in
            guard e.season > 0, let aired = e.firstAired, (e.season, e.number) > (last.season, last.number) else { return nil }
            return Candidate(season: e.season, number: e.number, title: e.title, aired: aired <= now)
        }
        .sorted { ($0.season, $0.number) < ($1.season, $1.number) }
    }
}
