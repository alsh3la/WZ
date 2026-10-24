//
//  RecipeAddonModels.swift
//  Addon Playground — Stage 2 (task 2.6)
//
//  Maps a `RoleResult` to Stremio-style objects. Field-name conventions a step's
//  `values` / `items` should use:
//
//    catalog / search items   id, name, poster, year          (+ url for chaining)
//    meta values              name, poster, background, description, releaseInfo, genres
//    meta items (episodes)    season, episode, title, id, url
//    streams items            url, title, name, quality       (+ header.<Name> → request header)
//

import Foundation

struct PGCatalogItem: Codable, Hashable {
    var id: String
    var type: String
    var name: String
    var poster: String?
    var year: String?
    var url: String?
}

struct EpisodeItem: Codable, Hashable {
    var id: String
    var season: Int
    var episode: Int
    var title: String?
}

struct MetaItem: Codable, Hashable {
    var id: String
    var type: String
    var name: String
    var poster: String?
    var background: String?
    var description: String?
    var releaseInfo: String?
    var genres: [String]
    var episodes: [EpisodeItem]
}

struct StreamItem: Codable, Hashable {
    var url: String
    var title: String?
    var name: String?
    var quality: String?
    var headers: [String: String]
    var isHLS: Bool { url.lowercased().contains(".m3u8") }
}

extension RoleResult {

    /// Results of a `search` or `catalog` role.
    var catalog: [PGCatalogItem] {
        items.compactMap { d in
            guard let name = d["name"], let id = d["id"] ?? d["url"] else { return nil }
            return PGCatalogItem(id: id, type: contentType, name: name,
                               poster: d["poster"], year: d["year"], url: d["url"])
        }
    }

    /// Result of a `meta` role. `fallbackID` is the id the addon was asked for.
    func meta(id fallbackID: String) -> MetaItem? {
        guard let name = values["name"] else { return nil }
        let genres = (values["genres"] ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let episodes: [EpisodeItem] = items.enumerated().compactMap { index, d in
            let season = Int(d["season"] ?? "") ?? 1
            let episode = Int(d["episode"] ?? "") ?? (index + 1)
            return EpisodeItem(id: d["id"] ?? "\(fallbackID):\(season):\(episode)",
                               season: season, episode: episode, title: d["title"])
        }
        return MetaItem(id: values["id"] ?? fallbackID, type: contentType, name: name,
                        poster: values["poster"], background: values["background"],
                        description: values["description"], releaseInfo: values["releaseInfo"],
                        genres: genres, episodes: episodes)
    }

    /// Result of a `streams` role.
    var streams: [StreamItem] {
        items.compactMap { d in
            guard let url = d["url"], !url.isEmpty else { return nil }
            var headers: [String: String] = [:]
            for (k, v) in d where k.hasPrefix("header.") { headers[String(k.dropFirst("header.".count))] = v }
            return StreamItem(url: url, title: d["title"], name: d["name"], quality: d["quality"], headers: headers)
        }
    }
}
