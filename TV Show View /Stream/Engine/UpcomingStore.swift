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
//  "Show Upcoming Episodes": lists the episodes TVMaze knows about that come AFTER the add-on's
//  last episode (not aired yet, or aired but the add-on is behind). They are filler rows: info only,
//  never picked by Resume, the player queue or auto-advance.
//

import Foundation

/// Per-title switch. On by default; only the titles switched OFF are stored.
/// Local to this device (not part of the Drive sync).
@MainActor
final class UpcomingStore {
    static let shared = UpcomingStore()
    private let key = "qrmzi.upcomingOff.v1"
    private var off: Set<String>

    private init() { off = Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }

    func isOn(_ id: String) -> Bool { !off.contains(id) }

    func set(_ on: Bool, for id: String) {
        if on { off.remove(id) } else { off.insert(id) }
        UserDefaults.standard.set(Array(off), forKey: key)
    }
}

enum UpcomingEpisodes {
    @MainActor
    static func apply(to d: MediaDetail) -> MediaDetail {
        guard d.episodes.count > 1, UpcomingStore.shared.isOn(d.id) else { return d }
        let tvmaze = TVMazeStore.shared
        guard tvmaze.isEnabled else { return d }
        let q = tvmaze.query(showKey: d.itemID, title: d.name)
        let known = tvmaze.episodes(for: q)
        guard !known.isEmpty else { return d }

        let real = d.episodes.filter { !$0.isFiller && $0.season != 0 }
        guard let last = real.max(by: { ($0.season, $0.number) < ($1.season, $1.number) }) else { return d }
        // Safety: only when the add-on's numbering matches TVMaze's (its last episode exists there).
        // Otherwise (e.g. one long season) "after the last episode" would be meaningless.
        guard tvmaze.episode(for: q, season: last.season, number: last.number) != nil else { return d }

        let taken = Set(d.episodes.map { "\($0.season)|\($0.number)" })
        var extra: [Episode] = []
        for e in known {
            guard !e.isSpecial, let n = e.number, e.releaseDay != nil,
                  (e.season, n) > (last.season, last.number),
                  !taken.contains("\(e.season)|\(n)") else { continue }
            let id = OMDBStore.parseIMDbID(d.itemID).map { "\($0):\(e.season):\(n)" }
                ?? "filler|\(d.itemID)|\(e.season)|\(n)"
            extra.append(Episode(id: id, mediaID: d.itemID, type: d.type,
                                 title: e.name ?? "Episode \(n)", season: e.season, number: n,
                                 thumbnail: nil, overview: nil,
                                 isFiller: true, isUpcoming: !e.hasAired))
        }
        guard !extra.isEmpty else { return d }
        extra.sort { ($0.season, $0.number) < ($1.season, $1.number) }

        let regular = d.episodes.filter { $0.season != 0 }
        let specials = d.episodes.filter { $0.season == 0 }
        return MediaDetail(itemID: d.itemID, type: d.type, name: d.name, overview: d.overview,
                           poster: d.poster, background: d.background, genres: d.genres,
                           releaseInfo: d.releaseInfo, episodes: regular + extra + specials, addonID: d.addonID)
    }
}