//
//  OMDBInfo.swift
//  Wz
//
//  Created by rs on 13/10/2026.
//


//
//  OMDBService.swift
//  Wz
//
//  OMDB client + caching for posters / movie & TV info.
//  • OMDBInfo        – decoded OMDB response
//  • OMDBStore       – shared observable store (API key, info cache, lookups)
//  • PosterLoader    – memory + disk cache for poster images
//
//  Get a free key at https://www.omdbapi.com/apikey.aspx
//

import SwiftUI
import UIKit

// MARK: - Model

struct OMDBInfo: Codable, Hashable {
    var title: String?
    var year: String?
    var rated: String?
    var released: String?
    var runtime: String?
    var genre: String?
    var director: String?
    var writer: String?
    var actors: String?
    var plot: String?
    var language: String?
    var country: String?
    var awards: String?
    var poster: String?
    var imdbRating: String?
    var imdbVotes: String?
    var imdbID: String?
    var type: String?
    var totalSeasons: String?
    var response: String?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case title = "Title", year = "Year", rated = "Rated", released = "Released"
        case runtime = "Runtime", genre = "Genre", director = "Director", writer = "Writer"
        case actors = "Actors", plot = "Plot", language = "Language", country = "Country"
        case awards = "Awards", poster = "Poster", type = "Type"
        case response = "Response", error = "Error"
        case imdbRating, imdbVotes, imdbID, totalSeasons
    }

    /// OMDB uses "N/A" for missing values.
    private static func v(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s != "N/A" else { return nil }
        return s
    }

    var posterURL: String?   { Self.v(poster) }
    var ratingText: String?  { Self.v(imdbRating) }
    var ratedText: String?   { Self.v(rated) }
    var yearText: String?    { Self.v(year) }
    var runtimeText: String? { Self.v(runtime) }
    var genreText: String?   { Self.v(genre) }
    var plotText: String?    { Self.v(plot) }
    var directorText: String? { Self.v(director) }
    var writerText: String?  { Self.v(writer) }
    var actorsText: String?  { Self.v(actors) }
    var languageText: String? { Self.v(language) }
    var countryText: String? { Self.v(country) }
    var awardsText: String?  { Self.v(awards) }
    var votesText: String?   { Self.v(imdbVotes) }
    var seasonsText: String? { Self.v(totalSeasons) }
    var imdbURL: URL? {
        guard let id = Self.v(imdbID) else { return nil }
        return URL(string: "https://www.imdb.com/title/\(id)/")
    }
}

// MARK: - Store

@MainActor
final class OMDBStore: ObservableObject {
    static let shared = OMDBStore()

    @Published private(set) var items: [String: OMDBInfo] = [:]
    @Published private(set) var missing: Set<String> = []
    /// Bumps whenever the key changes so views re-run their lookups.
    @Published private(set) var generation = 0
    @Published private(set) var lastError: String?
    @Published private(set) var apiKey: String

    private let keyDefaults = "omdb.apiKey"
    private var inflight: Set<String> = []

    var hasKey: Bool { !apiKey.isEmpty }

    private init() {
        apiKey = UserDefaults.standard.string(forKey: keyDefaults) ?? ""
    }

    func setKey(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKey = k
        UserDefaults.standard.set(k, forKey: keyDefaults)
        missing = []
        lastError = nil
        generation += 1
    }

    func info(for key: String) -> OMDBInfo? { items[key] }

    /// Looks up `title` (and optional `year`), using memory → disk → network.
    func load(key: String, title: String, year: Int?, isSeries: Bool) async {
        if items[key] != nil || missing.contains(key) || inflight.contains(key) { return }

        if let cached = await Task.detached(priority: .utility, operation: { Self.readDisk(key) }).value {
            items[key] = cached
            return
        }
        guard hasKey else { return }

        inflight.insert(key)
        defer { inflight.remove(key) }

        let apiKey = self.apiKey
        let outcome = await Task.detached(priority: .userInitiated) {
            await Self.fetch(apiKey: apiKey, title: title, year: year, isSeries: isSeries)
        }.value

        switch outcome {
        case .found(let info):
            items[key] = info
            lastError = nil
            let copy = info
            Task.detached(priority: .utility) { Self.writeDisk(key, copy) }
        case .notFound:
            missing.insert(key)
        case .failure(let message):
            lastError = message   // transient / key problem: don't mark as missing
        }
    }

    // MARK: Network

    private enum Outcome { case found(OMDBInfo), notFound, failure(String) }

    private nonisolated static func fetch(apiKey: String, title: String, year: Int?, isSeries: Bool) async -> Outcome {
        var c = URLComponents(string: "https://www.omdbapi.com/")!
        var q: [URLQueryItem] = [
            .init(name: "apikey", value: apiKey),
            .init(name: "t", value: title),
            .init(name: "type", value: isSeries ? "series" : "movie"),
            .init(name: "plot", value: "full")
        ]
        if let year, !isSeries { q.append(.init(name: "y", value: String(year))) }
        c.queryItems = q
        guard let url = c.url else { return .failure("Bad URL") }

        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let info = try JSONDecoder().decode(OMDBInfo.self, from: data)
            if info.response == "True" { return .found(info) }
            let err = info.error ?? "Unknown error"
            if err.localizedCaseInsensitiveContains("not found") { return .notFound }
            return .failure(err)   // e.g. "Invalid API key!", "Request limit reached!"
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: Disk cache

    private nonisolated static var cacheDir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("omdb-info", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private nonisolated static func file(_ key: String) -> URL {
        let safe = Data(key.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return cacheDir.appendingPathComponent(String(safe.prefix(180)) + ".json")
    }

    private nonisolated static func readDisk(_ key: String) -> OMDBInfo? {
        guard let d = try? Data(contentsOf: file(key)) else { return nil }
        return try? JSONDecoder().decode(OMDBInfo.self, from: d)
    }

    private nonisolated static func writeDisk(_ key: String, _ info: OMDBInfo) {
        if let d = try? JSONEncoder().encode(info) { try? d.write(to: file(key), options: .atomic) }
    }
}

// MARK: - Poster loader

enum PosterLoader {
    private static let memory = NSCache<NSString, UIImage>()

    private static var dir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("omdb-posters", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func load(_ urlString: String?) async -> UIImage? {
        guard let urlString, let url = URL(string: urlString) else { return nil }
        let key = urlString as NSString
        if let img = memory.object(forKey: key) { return img }

        let safe = Data(urlString.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        let path = dir.appendingPathComponent(String(safe.suffix(120)))

        if let d = try? Data(contentsOf: path), let img = UIImage(data: d) {
            memory.setObject(img, forKey: key)
            return img
        }
        guard let (data, _) = try? await URLSession.shared.data(from: url), let img = UIImage(data: data) else { return nil }
        try? data.write(to: path, options: .atomic)
        memory.setObject(img, forKey: key)
        return img
    }
}