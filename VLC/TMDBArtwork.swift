//
//  TMDBArtwork.swift
//  Shared TMDB artwork lookup for BOTH players (stream + local VLC).
//
//  One key (TMDBApiKey), one fetcher (TMDBCoversFetcher), one cache.
//  Stream player:  let url = await TMDBArtwork.backdropURL(title: t, year: y, isTV: tv)
//  Local player:   let url = await TMDBArtwork.backdropURL(forFile: fileURL)
//  Either:         let img = await TMDBArtwork.image(at: url)
//

import UIKit

enum TMDBArtwork {

    private static let urlCache   = NSCache<NSString, NSURL>()
    private static let missCache  = NSCache<NSString, NSNumber>()
    private static let imageCache = NSCache<NSURL, UIImage>()

    /// Backdrop (w780) for a title. Falls back to the poster when TMDB has no backdrop.
    @MainActor
    static func backdropURL(title: String, year: Int? = nil, isTV: Bool) async -> URL? {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let key = TMDBApiKey.load(), !key.isEmpty else { return nil }

        let ck = "\(isTV ? "tv" : "movie")|\(clean.lowercased())|\(year ?? 0)" as NSString
        if let hit = urlCache.object(forKey: ck) { return hit as URL }
        if missCache.object(forKey: ck) != nil { return nil }

        let fetcher = TMDBCoversFetcher(apiKey: key)
        var results = (try? await fetcher.fetchCovers(for: clean, type: isTV ? .tv : .movie, year: year)) ?? []
        if results.isEmpty, year != nil {   // a wrong year in a filename shouldn't kill the lookup
            results = (try? await fetcher.fetchCovers(for: clean, type: isTV ? .tv : .movie)) ?? []
        }
        guard let url = results.lazy.compactMap({ $0.backdropURL ?? $0.posterURL }).first else {
            missCache.setObject(1, forKey: ck)
            return nil
        }
        urlCache.setObject(url as NSURL, forKey: ck)
        return url
    }

    /// Local files: parses "Show.Name.S01E02.1080p.mkv" / "Movie (2010).mkv" first.
    @MainActor
    static func backdropURL(forFile file: URL) async -> URL? {
        let p = SubtitleBestMatchQueryBuilder.parse(file)
        return await backdropURL(title: p.title, year: p.year, isTV: p.season != nil)
    }

    /// Downloads (and caches) an image.
    static func image(at url: URL) async -> UIImage? {
        if let c = imageCache.object(forKey: url as NSURL) { return c }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let img = UIImage(data: data) else { return nil }
        imageCache.setObject(img, forKey: url as NSURL, cost: data.count)
        return img
    }
}
