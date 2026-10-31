//
//  SeasonLayoutAuto.swift
//  Grim
//
//  Created by rs on 31/10/2026.
//


//
//  SeasonLayoutAuto.swift
//  Grim
//
//  "Auto Layout" for Customizer › Season Layout: asks IMDb (through OMDB), TVMaze and/or TMDB how many episodes
//  each season has, and returns sizes like [39, 34, 33, 26] for SeasonLayoutStore.
//
//  • Best match  – asks every source that is available, in parallel, and takes the one whose total equals the
//                  add-on's episode count (ties go TVMaze > IMDb > TMDB); otherwise the closest total.
//  • One source  – uses just that one.
//  Specials (season 0) are never counted. Unaired TVMaze episodes are left out, because the add-on can't have them.
//

import Foundation

@MainActor
enum SeasonLayoutAuto {
    enum Source: String, CaseIterable, Identifiable {
        case tvmaze = "TVMaze", imdb = "IMDb", tmdb = "TMDB"
        var id: String { rawValue }
    }

    struct Found {
        let source: Source
        let sizes: [Int]
        var total: Int { sizes.reduce(0, +) }
    }

    enum Outcome {
        case success(Found)
        case failure(String)
    }

    /// `total`: the add-on's own episode count (regular episodes only). `imdbID`: the show's IMDb id when known.
    static func resolve(_ only: Source?, detail: MediaDetail, imdbID: String?, total: Int) async -> Outcome {
        let sources = only.map { [$0] } ?? Source.allCases
        var found: [Found] = []
        var errors: [String] = []

        await withTaskGroup(of: (Source, [Int], String?).self) { group in
            for source in sources {
                group.addTask { @MainActor in
                    let r = await Self.fetch(source, detail: detail, imdbID: imdbID)
                    return (source, r.sizes, r.error)
                }
            }
            for await (source, sizes, error) in group {
                if !sizes.isEmpty { found.append(Found(source: source, sizes: sizes)) }
                else if let error { errors.append("\(source.rawValue): \(error)") }
            }
        }

        // Fixed priority, so the pick doesn't depend on which request finished first.
        let order = Source.allCases
        found.sort { (order.firstIndex(of: $0.source) ?? 0) < (order.firstIndex(of: $1.source) ?? 0) }

        if let exact = found.first(where: { $0.total == total }) { return .success(exact) }
        if let closest = found.min(by: { abs($0.total - total) < abs($1.total - total) }) { return .success(closest) }

        if only == nil, errors.count > 1 { return .failure("No source had this show. " + (errors.first ?? "")) }
        return .failure(errors.first ?? "No season list found.")
    }

    private static func fetch(_ source: Source, detail: MediaDetail, imdbID: String?) async -> (sizes: [Int], error: String?) {
        switch source {
        case .tvmaze:
            let tv = TVMazeStore.shared
            guard tv.isEnabled else { return ([], "turned off (Discover › API Keys).") }
            let q = tv.query(showKey: detail.itemID, title: detail.name)
            await tv.load(q)
            let aired = tv.episodes(for: q).filter { e in
                !e.isSpecial && e.season > 0 && !(e.airDate != nil && !e.hasAired)
            }
            guard !aired.isEmpty else { return ([], tv.lastError ?? "no match.") }
            let bySeason = Dictionary(grouping: aired, by: \.season)
            return (bySeason.keys.sorted().map { bySeason[$0]?.count ?? 0 }, nil)

        case .imdb:
            guard let id = imdbID ?? tvmazeIMDb(detail) else { return ([], "no IMDb id for this show.") }
            return await OMDBStore.shared.seasonSizes(imdbID: id)

        case .tmdb:
            return await TMDBStore.shared.seasonSizes(showKey: detail.itemID, title: detail.name, imdbID: imdbID)
        }
    }

    /// TVMaze knows the IMDb id of most shows, even when the add-on's own id isn't one.
    private static func tvmazeIMDb(_ detail: MediaDetail) -> String? {
        let tv = TVMazeStore.shared
        return tv.show(for: tv.query(showKey: detail.itemID, title: detail.name))?.imdbID
    }
}