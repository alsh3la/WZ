import Foundation

// MARK: - Identifiers & media

struct TraktIDs: Codable, Equatable, Hashable, Sendable {
    var trakt: Int?
    var slug: String?
    var imdb: String?
    var tmdb: Int?
    var tvdb: Int?
}

struct TraktMovie: Codable, Equatable, Sendable {
    let title: String?
    let year: Int?
    let ids: TraktIDs
}

struct TraktShow: Codable, Equatable, Sendable {
    let title: String?
    let year: Int?
    let ids: TraktIDs
}

struct TraktEpisode: Codable, Equatable, Sendable {
    let season: Int
    let number: Int
    let title: String?
    let ids: TraktIDs?
}

// MARK: - Last activities

struct TraktLastActivities: Codable, Equatable, Sendable {
    struct Movies: Codable, Equatable, Sendable {
        var watchedAt: Date?
        var watchlistedAt: Date?
        var pausedAt: Date?
    }
    struct Episodes: Codable, Equatable, Sendable {
        var watchedAt: Date?
        var pausedAt: Date?
    }
    struct Shows: Codable, Equatable, Sendable {
        var watchlistedAt: Date?
    }
    var all: Date?
    var movies: Movies?
    var episodes: Episodes?
    var shows: Shows?
}

// MARK: - Reads

struct TraktWatchedMovie: Decodable, Sendable {
    let plays: Int?
    let lastWatchedAt: Date?
    let movie: TraktMovie
}

struct TraktWatchedShow: Decodable, Sendable {
    struct Season: Decodable, Sendable {
        let number: Int
        let episodes: [Episode]
    }
    struct Episode: Decodable, Sendable {
        let number: Int
        let plays: Int?
        let lastWatchedAt: Date?
    }
    let show: TraktShow
    let seasons: [Season]?
}

struct TraktWatchlistMovie: Decodable, Sendable {
    let listedAt: Date
    let movie: TraktMovie
}

struct TraktWatchlistShow: Decodable, Sendable {
    let listedAt: Date
    let show: TraktShow
}

struct TraktPlaybackItem: Decodable, Sendable {
    let id: Int
    let progress: Double
    let pausedAt: Date
    let type: String
    let movie: TraktMovie?
    let episode: TraktEpisode?
    let show: TraktShow?
}

// MARK: - Writes

struct TraktSyncPayload: Encodable, Sendable {
    struct Movie: Encodable, Sendable {
        let ids: TraktIDs
        var watchedAt: Date?
    }
    struct Show: Encodable, Sendable {
        struct Season: Encodable, Sendable {
            let number: Int
            var episodes: [Episode]
        }
        struct Episode: Encodable, Sendable {
            let number: Int
            var watchedAt: Date?
        }
        let ids: TraktIDs
        var seasons: [Season]?
    }

    var movies: [Movie]?
    var shows: [Show]?

    var isEmpty: Bool { (movies?.isEmpty ?? true) && (shows?.isEmpty ?? true) }
}

struct TraktSyncResponse: Decodable, Sendable {
    struct Counts: Decodable, Sendable {
        let movies: Int?
        let episodes: Int?
    }
    struct NotFound: Decodable, Sendable {
        struct Ref: Decodable, Sendable { let ids: TraktIDs? }
        let movies: [Ref]?
        let shows: [Ref]?
    }
    let added: Counts?
    let deleted: Counts?
    let notFound: NotFound?

    /// IMDb ids Trakt could not match (so they are never resubmitted).
    var notFoundIMDbIDs: Set<String> {
        Set((notFound?.movies ?? []).compactMap { $0.ids?.imdb }
            + (notFound?.shows ?? []).compactMap { $0.ids?.imdb })
    }
}

// MARK: - Scrobble

enum TraktScrobbleAction: String, Sendable {
    case start, pause, stop
}

struct TraktScrobbleBody: Encodable, Sendable {
    struct MovieRef: Encodable, Sendable { let ids: TraktIDs }
    struct ShowRef: Encodable, Sendable { let ids: TraktIDs }
    struct EpisodeRef: Encodable, Sendable {
        let season: Int
        let number: Int
    }

    var movie: MovieRef?
    var show: ShowRef?
    var episode: EpisodeRef?
    let progress: Double
}

struct TraktScrobbleResponse: Decodable, Sendable {
    let id: Int?
    let action: String?
    let progress: Double?
}

// MARK: - Endpoints

extension TraktAPIClient {
    func fetchLastActivities() async throws -> TraktLastActivities {
        try await send(.get("sync/last_activities"))
    }

    // Not paginated on purpose: passing page/limit to these endpoints would truncate the list.
    func fetchWatchedMovies() async throws -> [TraktWatchedMovie] {
        try await send(.get("sync/watched/movies"))
    }

    func fetchWatchedShows() async throws -> [TraktWatchedShow] {
        try await send(.get("sync/watched/shows"))
    }

    func fetchWatchlistMovies() async throws -> [TraktWatchlistMovie] {
        try await send(.get("sync/watchlist/movies"))
    }

    func fetchWatchlistShows() async throws -> [TraktWatchlistShow] {
        try await send(.get("sync/watchlist/shows"))
    }

    func fetchPlayback() async throws -> [TraktPlaybackItem] {
        try await send(.get("sync/playback"))
    }

    func addToHistory(_ payload: TraktSyncPayload) async throws -> TraktSyncResponse {
        let endpoint = try TraktEndpoint.post("sync/history", body: payload)
        return try await send(endpoint)
    }

    func removeFromHistory(_ payload: TraktSyncPayload) async throws -> TraktSyncResponse {
        let endpoint = try TraktEndpoint.post("sync/history/remove", body: payload)
        return try await send(endpoint)
    }

    func addToWatchlist(_ payload: TraktSyncPayload) async throws -> TraktSyncResponse {
        let endpoint = try TraktEndpoint.post("sync/watchlist", body: payload)
        return try await send(endpoint)
    }

    func removeFromWatchlist(_ payload: TraktSyncPayload) async throws -> TraktSyncResponse {
        let endpoint = try TraktEndpoint.post("sync/watchlist/remove", body: payload)
        return try await send(endpoint)
    }

    func scrobble(_ action: TraktScrobbleAction, body: TraktScrobbleBody) async throws -> TraktScrobbleResponse {
        let endpoint = try TraktEndpoint.post("scrobble/\(action.rawValue)", body: body)
        return try await send(endpoint)
    }
}
