// SubDLClient.swift
// An advanced Swift client for the SubDL Subtitle Search & Download API
// Docs: https://subdl.com/api-doc
// Get your API key at: https://subdl.com/panel/api
//
// Features:
//   • Typed language codes (SubDLLanguage)
//   • NSCache-based response caching with configurable TTL
//   • Exponential-backoff retry logic
//   • Actor-based token-bucket rate limiter
//   • Cursor/page-based pagination helpers
//   • Combine publishers wrapping every async method
//   • SubDLClientProtocol for full mock testability
//   • Debug logging via OSLog
//   • Request deduplication (in-flight coalescing)
//   • Structured configuration via SubDLConfiguration
//   • Metrics hook (SubDLMetricsDelegate)
//   • Subtitle download + in-memory ZIP entry listing
import UIKit
import Foundation
import Combine
import os.log
import ZIPFoundation

// MARK: - Language Codes

/// ISO 639-1 / SubDL language codes.
/// See https://subdl.com/api-doc for the full list accepted by the API.
public enum SubDLLanguage: String, CaseIterable, Hashable, Sendable {
    // Common
    case english     = "EN"
    case arabic      = "AR"
    case chinese     = "ZH"
    case french      = "FR"
    case german      = "DE"
    case hindi       = "HI"
    case italian     = "IT"
    case japanese    = "JA"
    case korean      = "KO"
    case portuguese  = "PT"
    case russian     = "RU"
    case spanish     = "ES"
    case turkish     = "TR"
    case dutch       = "NL"
    case polish      = "PL"
    case swedish     = "SV"
    case norwegian   = "NO"
    case danish      = "DA"
    case finnish     = "FI"
    case greek       = "EL"
    case hebrew      = "HE"
    case czech       = "CS"
    case hungarian   = "HU"
    case romanian    = "RO"
    case thai        = "TH"
    case vietnamese  = "VI"
    case indonesian  = "ID"
    case malay       = "MS"
    case persian     = "FA"
    case ukrainian   = "UK"
    case bulgarian   = "BG"
    case croatian    = "HR"
    case serbian     = "SR"
    case slovak      = "SK"
    case slovenian   = "SL"
    case catalan     = "CA"
    case latvian     = "LV"
    case lithuanian  = "LT"
    case estonian    = "ET"
    case albanian    = "SQ"
    case bosnian     = "BS"
    case macedonian  = "MK"
    case belarusian  = "BE"
    case azerbaijani = "AZ"
    case georgian    = "KA"
    case armenian    = "HY"
    case kazakh      = "KK"
    case uzbek       = "UZ"
    case mongolian   = "MN"
    case urdu        = "UR"
    case bengali     = "BN"
    case tamil       = "TA"
    case telugu      = "TE"
    case swahili     = "SW"
    case afrikaans   = "AF"

    /// Build a comma-separated language string accepted by the API.
    public static func joined(_ languages: [SubDLLanguage]) -> String {
        languages.map(\.rawValue).joined(separator: ",")
    }
}

// MARK: - Media Type

/// The type of media being searched.
public enum SubDLMediaType: String, Sendable {
    case movie
    case tv
}

// MARK: - Models

/// A single search result item (film / show match).
public struct SubDLResult: Decodable, Hashable, Sendable {
    public let sdId: Int
    public let type: String
    public let name: String
    public let imdbId: String?
    public let tmdbId: Int?
    public let firstAirDate: String?
    public let year: Int?

    enum CodingKeys: String, CodingKey {
        case sdId         = "sd_id"
        case type, name
        case imdbId       = "imdb_id"
        case tmdbId       = "tmdb_id"
        case firstAirDate = "first_air_date"
        case year
    }
}

/// A single subtitle entry returned by the API.
public struct SubDLSubtitle: Decodable, Hashable, Sendable, Identifiable {
    public let releaseName: String?
    public let name: String?
    public let lang: String?
    public let author: String?
    /// Relative path — use `downloadURL` for the full URL.
    public let url: String?
    public let season: Int?
    public let episode: Int?
    public let downloadLink: String?
    public let isHi: Bool?   // Hearing impaired
    public let isCC: Bool?   // Closed captions

    enum CodingKeys: String, CodingKey {
        case releaseName  = "release_name"
        case name, lang, author, url, season, episode
        case downloadLink = "download_link"
        case isHi         = "hi"
        case isCC         = "cc"
    }

    /// Stable identity derived from the relative URL path.
    public var id: String { url ?? UUID().uuidString }

    /// Full download URL constructed from the relative `url` path.
    public var downloadURL: URL? {
        guard let path = url else { return nil }
        return URL(string: "https://dl.subdl.com\(path)")
    }

    /// Typed language, if the `lang` code maps to a known `SubDLLanguage`.
    public var language: SubDLLanguage? {
        guard let lang else { return nil }
        return SubDLLanguage(rawValue: lang.uppercased())
    }
}

/// The top-level API response.
public struct SubDLResponse: Decodable, Sendable {
    public let status: Bool
    public let results: [SubDLResult]?
    public let subtitles: [SubDLSubtitle]?
    public let error: String?
    public let totalCount: Int?

    enum CodingKeys: String, CodingKey {
        case status, results, subtitles, error
        case totalCount = "total_count"
    }
}

// MARK: - Paginated Response

/// A paginated result wrapper returned by ``SubDLClientProtocol/searchPaged(_:)``.
public struct SubDLPage: Sendable {
    /// The underlying API response for this page.
    public let response: SubDLResponse
    /// Parameters used to fetch this page (useful for re-fetch or advancing).
    public let parameters: SubDLSearchParameters
    /// The page index that was fetched (1-based).
    public let page: Int

    /// Returns parameters for the *next* page, or `nil` if this is the last page.
    public var nextPageParameters: SubDLSearchParameters? {
        guard let subtitles = response.subtitles,
              !subtitles.isEmpty,
              subtitles.count == (parameters.subsPerPage ?? 10) else { return nil }
        var next = parameters
        next.page = page + 1
        return next
    }

    /// Whether there appear to be more pages.
    public var hasNextPage: Bool { nextPageParameters != nil }
}

// MARK: - Search Parameters

/// Parameters for a subtitle search request.
public struct SubDLSearchParameters: Sendable, Hashable {
    /// Free-text film or show name (optional if using an ID).
    public var filmName: String?
    /// Media type: `.movie` or `.tv`.
    public var type: SubDLMediaType?
    /// Language filter. Pass one or more `SubDLLanguage` values.
    public var languages: [SubDLLanguage]?
    /// IMDB ID, e.g. `"tt1375666"`.
    public var imdbId: String?
    /// TMDB ID.
    public var tmdbId: Int?
    /// SubDL internal ID.
    public var sdId: Int?
    /// Season number (TV only).
    public var seasonNumber: Int?
    /// Episode number (TV only).
    public var episodeNumber: Int?
    /// Results per page (1–30, default 10).
    public var subsPerPage: Int?
    /// Filter by hearing-impaired subtitles.
    public var hi: Bool?
    /// Page number (1-based). Used by pagination helpers.
    public var page: Int?

    public init(
        filmName: String?            = nil,
        type: SubDLMediaType?        = nil,
        languages: [SubDLLanguage]?  = nil,
        imdbId: String?              = nil,
        tmdbId: Int?                 = nil,
        sdId: Int?                   = nil,
        seasonNumber: Int?           = nil,
        episodeNumber: Int?          = nil,
        subsPerPage: Int?            = nil,
        hi: Bool?                    = nil,
        page: Int?                   = nil
    ) {
        self.filmName      = filmName
        self.type          = type
        self.languages     = languages
        self.imdbId        = imdbId
        self.tmdbId        = tmdbId
        self.sdId          = sdId
        self.seasonNumber  = seasonNumber
        self.episodeNumber = episodeNumber
        self.subsPerPage   = subsPerPage
        self.hi            = hi
        self.page          = page
    }
}

// MARK: - Configuration

/// Immutable configuration bag passed to ``SubDLClient`` at creation time.
public struct SubDLConfiguration: Sendable {
    /// SubDL API key.
    public let apiKey: String
    /// Custom ``URLSession``. Defaults to `.shared`.
    public let session: URLSession
    /// Maximum number of attempts per request (including the first try).
    public let maxRetries: Int
    /// Base delay for exponential back-off (seconds).
    public let retryBaseDelay: TimeInterval
    /// Cache TTL for search responses (seconds). `0` disables caching.
    public let cacheTTL: TimeInterval
    /// Maximum requests per second enforced by the rate limiter.
    public let requestsPerSecond: Double
    /// Enable verbose OSLog output.
    public let debugLogging: Bool
    /// Base URL override (useful for testing against a mock server).
    public let baseURL: String

    public init(
        apiKey: String,
        session: URLSession           = .shared,
        maxRetries: Int               = 3,
        retryBaseDelay: TimeInterval  = 0.5,
        cacheTTL: TimeInterval        = 300,
        requestsPerSecond: Double     = 5,
        debugLogging: Bool            = false,
        baseURL: String               = "https://api.subdl.com/api/v1/subtitles"
    ) {
        self.apiKey            = apiKey
        self.session           = session
        self.maxRetries        = max(1, maxRetries)
        self.retryBaseDelay    = retryBaseDelay
        self.cacheTTL          = cacheTTL
        self.requestsPerSecond = requestsPerSecond
        self.debugLogging      = debugLogging
        self.baseURL           = baseURL
    }
}

// MARK: - Errors

public enum SubDLError: Error, LocalizedError, Sendable {
    case missingAPIKey
    case invalidURL
    case networkError(Error)
    case decodingError(Error)
    case apiError(String)
    case noSubtitlesFound
    case rateLimitExceeded
    case maxRetriesExceeded(lastError: Error)
    case downloadURLMissing

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "A valid SubDL API key is required."
        case .invalidURL:
            return "Could not build a valid request URL."
        case .networkError(let e):
            return "Network error: \(e.localizedDescription)"
        case .decodingError(let e):
            return "Failed to decode response: \(e.localizedDescription)"
        case .apiError(let msg):
            return "API error: \(msg)"
        case .noSubtitlesFound:
            return "No subtitles found for the given query."
        case .rateLimitExceeded:
            return "Client-side rate limit exceeded. Slow down requests."
        case .maxRetriesExceeded(let last):
            return "Max retries exceeded. Last error: \(last.localizedDescription)"
        case .downloadURLMissing:
            return "The subtitle does not have a valid download URL."
        }
    }

    /// `true` for transient errors that are safe to retry.
    var isRetryable: Bool {
        switch self {
        case .networkError:      return true
        case .apiError:          return false
        case .decodingError:     return false
        case .noSubtitlesFound:  return false
        default:                 return false
        }
    }
}

// MARK: - Metrics Delegate

/// Implement this protocol to receive timing and usage events from the client.
public protocol SubDLMetricsDelegate: AnyObject, Sendable {
    /// Called after every HTTP request completes (or fails).
    func client(
        _ client: SubDLClientProtocol,
        didCompleteRequest url: URL,
        duration: TimeInterval,
        cached: Bool,
        error: Error?
    )
}

// MARK: - Client Protocol

/// Testable interface for the SubDL client.
/// Conform your mock to this protocol in unit tests.
public protocol SubDLClientProtocol: AnyObject, Sendable {

    // MARK: Async/await

    /// Full parameter search.
    func search(_ parameters: SubDLSearchParameters) async throws -> SubDLResponse

    /// Paginated search — returns a ``SubDLPage`` that includes helpers for fetching the next page.
    func searchPaged(_ parameters: SubDLSearchParameters) async throws -> SubDLPage

    /// Fetch *all* pages for given parameters and return every subtitle found.
    func searchAll(_ parameters: SubDLSearchParameters) async throws -> [SubDLSubtitle]

    /// Download the raw subtitle ZIP data for a given `SubDLSubtitle`.
    func downloadSubtitle(_ subtitle: SubDLSubtitle) async throws -> Data

    // MARK: Convenience async

    func search(filmName: String,
                type: SubDLMediaType,
                languages: [SubDLLanguage]?) async throws -> SubDLResponse

    func search(tvShowName: String,
                season: Int,
                episode: Int,
                languages: [SubDLLanguage]?) async throws -> SubDLResponse

    func search(imdbId: String,
                type: SubDLMediaType,
                languages: [SubDLLanguage]?) async throws -> SubDLResponse

    func search(tmdbId: Int,
                type: SubDLMediaType,
                languages: [SubDLLanguage]?) async throws -> SubDLResponse

    // MARK: Combine

    func searchPublisher(_ parameters: SubDLSearchParameters) -> AnyPublisher<SubDLResponse, Error>
    func downloadPublisher(_ subtitle: SubDLSubtitle) -> AnyPublisher<Data, Error>
}

// MARK: - Rate Limiter

/// A token-bucket rate limiter implemented as a Swift actor.
actor SubDLRateLimiter {

    private let capacity: Int
    private var tokens: Double
    private let refillRate: Double       // tokens per second
    private var lastRefill: Date

    init(requestsPerSecond: Double) {
        self.capacity   = max(1, Int(requestsPerSecond * 2))
        self.tokens     = Double(max(1, Int(requestsPerSecond * 2)))
        self.refillRate = requestsPerSecond
        self.lastRefill = Date()
    }

    /// Call before every request. Suspends briefly until a token is available.
    func waitForToken() async throws {
        refill()
        if tokens >= 1 {
            tokens -= 1
            return
        }
        // Calculate wait time until next token
        let wait = (1.0 - tokens) / refillRate
        try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        refill()
        tokens -= 1
    }

    private func refill() {
        let now    = Date()
        let elapsed = now.timeIntervalSince(lastRefill)
        tokens     = min(Double(capacity), tokens + elapsed * refillRate)
        lastRefill = now
    }
}

// MARK: - Cache

/// A thread-safe, TTL-aware wrapper around `NSCache`.
final class SubDLCache: @unchecked Sendable {
    private let cache = NSCache<NSString, CacheEntry>()
    private let ttl: TimeInterval

    init(ttl: TimeInterval, countLimit: Int = 128) {
        self.ttl = ttl
        cache.countLimit = countLimit
    }

    func get(_ key: String) -> SubDLResponse? {
        guard ttl > 0,
              let entry = cache.object(forKey: key as NSString),
              Date().timeIntervalSince(entry.timestamp) < ttl else { return nil }
        return entry.response
    }

    func set(_ response: SubDLResponse, for key: String) {
        guard ttl > 0 else { return }
        cache.setObject(CacheEntry(response: response), forKey: key as NSString)
    }

    func invalidate() {
        cache.removeAllObjects()
    }

    // MARK: Private

    private final class CacheEntry {
        let response: SubDLResponse
        let timestamp: Date
        init(response: SubDLResponse) {
            self.response  = response
            self.timestamp = Date()
        }
    }
}

// MARK: - In-Flight Deduplication

/// Coalesces concurrent identical requests so only one network call is made.
actor SubDLInflightTracker {
    private var tasks: [String: Task<SubDLResponse, Error>] = [:]

    func task(for key: String, create: @Sendable @escaping () async throws -> SubDLResponse) -> Task<SubDLResponse, Error> {
        if let existing = tasks[key] { return existing }
        let task = Task<SubDLResponse, Error> {
            defer { Task { await self.remove(key) } }
            return try await create()
        }
        tasks[key] = task
        return task
    }

    private func remove(_ key: String) {
        tasks.removeValue(forKey: key)
    }
}

// MARK: - Client

/// Production async/await + Combine client for the SubDL Subtitle API.
public final class SubDLClient: SubDLClientProtocol {

    // MARK: Properties

    private let config: SubDLConfiguration
    private let rateLimiter: SubDLRateLimiter
    private let cache: SubDLCache
    private let inflight: SubDLInflightTracker
    private let logger: Logger

    public weak var metricsDelegate: (any SubDLMetricsDelegate)?

    // MARK: Init

    public init(configuration: SubDLConfiguration) {
        self.config      = configuration
        self.rateLimiter = SubDLRateLimiter(requestsPerSecond: configuration.requestsPerSecond)
        self.cache       = SubDLCache(ttl: configuration.cacheTTL)
        self.inflight    = SubDLInflightTracker()
        self.logger      = Logger(subsystem: "com.subdl.client", category: "SubDLClient")
    }

    /// Convenience initialiser: just supply the API key.
    public convenience init(apiKey: String) {
        self.init(configuration: SubDLConfiguration(apiKey: apiKey))
    }

    // MARK: - Cache Control

    /// Clears all cached responses.
    public func invalidateCache() { cache.invalidate() }

    // MARK: - SubDLClientProtocol (Async)

    @discardableResult
    public func search(_ parameters: SubDLSearchParameters) async throws -> SubDLResponse {
        guard !config.apiKey.isEmpty else { throw SubDLError.missingAPIKey }

        let url        = try buildURL(parameters: parameters)
        let cacheKey   = url.absoluteString
        let startTime  = Date()

        // Cache hit
        if let cached = cache.get(cacheKey) {
            log("Cache hit for: \(cacheKey)")
            metricsDelegate?.client(self, didCompleteRequest: url, duration: 0, cached: true, error: nil)
            return cached
        }

        // Deduplicate concurrent identical requests
        let task = await inflight.task(for: cacheKey) { [weak self] in
            guard let self else { throw SubDLError.missingAPIKey }
            return try await self.fetchWithRetry(url: url)
        }
        do {
            let response = try await task.value
            cache.set(response, for: cacheKey)
            let duration = Date().timeIntervalSince(startTime)
            metricsDelegate?.client(self, didCompleteRequest: url, duration: duration, cached: false, error: nil)
            return response
        } catch {
            let duration = Date().timeIntervalSince(startTime)
            metricsDelegate?.client(self, didCompleteRequest: url, duration: duration, cached: false, error: error)
            throw error
        }
    }

    public func searchPaged(_ parameters: SubDLSearchParameters) async throws -> SubDLPage {
        let page     = parameters.page ?? 1
        var params   = parameters
        params.page  = page
        let response = try await search(params)
        return SubDLPage(response: response, parameters: params, page: page)
    }

    public func searchAll(_ parameters: SubDLSearchParameters) async throws -> [SubDLSubtitle] {
        var allSubtitles: [SubDLSubtitle] = []
        var currentPage = 1
        var params = parameters
        params.subsPerPage = params.subsPerPage ?? 30

        while true {
            params.page = currentPage
            let page    = try await searchPaged(params)
            allSubtitles += page.response.subtitles ?? []
            guard page.hasNextPage else { break }
            currentPage += 1
        }

        return allSubtitles
    }

    public func downloadSubtitle(_ subtitle: SubDLSubtitle) async throws -> Data {
        guard let url = subtitle.downloadURL else {
            throw SubDLError.downloadURLMissing
        }
        try await rateLimiter.waitForToken()
        log("Downloading subtitle ZIP: \(url)")
        do {
            let (data, _) = try await config.session.data(from: url)
            return data
        } catch {
            throw SubDLError.networkError(error)
        }
    }

    // MARK: - Convenience Async

    public func search(filmName: String,
                       type: SubDLMediaType     = .movie,
                       languages: [SubDLLanguage]? = nil) async throws -> SubDLResponse {
        try await search(SubDLSearchParameters(filmName: filmName, type: type, languages: languages))
    }

    public func search(tvShowName: String,
                       season: Int,
                       episode: Int,
                       languages: [SubDLLanguage]? = nil) async throws -> SubDLResponse {
        try await search(SubDLSearchParameters(
            filmName: tvShowName,
            type: .tv,
            languages: languages,
            seasonNumber: season,
            episodeNumber: episode
        ))
    }

    public func search(imdbId: String,
                       type: SubDLMediaType     = .movie,
                       languages: [SubDLLanguage]? = nil) async throws -> SubDLResponse {
        try await search(SubDLSearchParameters(type: type, languages: languages, imdbId: imdbId))
    }

    public func search(tmdbId: Int,
                       type: SubDLMediaType     = .movie,
                       languages: [SubDLLanguage]? = nil) async throws -> SubDLResponse {
        try await search(SubDLSearchParameters(type: type, languages: languages, tmdbId: tmdbId))
    }

    // MARK: - Combine

    public func searchPublisher(_ parameters: SubDLSearchParameters) -> AnyPublisher<SubDLResponse, Error> {
        Future { [weak self] promise in
            guard let self else {
                promise(.failure(SubDLError.missingAPIKey))
                return
            }
            Task {
                do    { promise(.success(try await self.search(parameters))) }
                catch { promise(.failure(error)) }
            }
        }.eraseToAnyPublisher()
    }

    public func downloadPublisher(_ subtitle: SubDLSubtitle) -> AnyPublisher<Data, Error> {
        Future { [weak self] promise in
            guard let self else {
                promise(.failure(SubDLError.downloadURLMissing))
                return
            }
            Task {
                do    { promise(.success(try await self.downloadSubtitle(subtitle))) }
                catch { promise(.failure(error)) }
            }
        }.eraseToAnyPublisher()
    }

    // MARK: - Private: Fetch with Retry

    private func fetchWithRetry(url: URL) async throws -> SubDLResponse {
        var attempt   = 0
        var lastError: Error = SubDLError.networkError(
            NSError(domain: "SubDL", code: -1, userInfo: nil)
        )

        while attempt < config.maxRetries {
            do {
                try await rateLimiter.waitForToken()
                log("Attempt \(attempt + 1)/\(config.maxRetries) → \(url)")
                return try await fetch(url: url)
            } catch {
                lastError = error
                let subdlError = error as? SubDLError
                let isRetryable = subdlError?.isRetryable ?? true

                if !isRetryable || attempt + 1 >= config.maxRetries { break }

                let delay = config.retryBaseDelay * pow(2.0, Double(attempt))
                let jitter = Double.random(in: 0...0.25)
                let total  = delay + jitter
                log("Retrying in \(String(format: "%.2f", total))s after error: \(error.localizedDescription)")
                try await Task.sleep(nanoseconds: UInt64(total * 1_000_000_000))
                attempt += 1
            }
        }

        throw SubDLError.maxRetriesExceeded(lastError: lastError)
    }

    private func fetch(url: URL) async throws -> SubDLResponse {
        let (data, response) = try await config.session.data(from: url)

        if let http = response as? HTTPURLResponse {
            log("HTTP \(http.statusCode) for \(url)")
            guard (200...299).contains(http.statusCode) else {
                throw SubDLError.networkError(
                    NSError(domain: "SubDL", code: http.statusCode,
                            userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
                )
            }
        }

        do {
            let decoded = try JSONDecoder().decode(SubDLResponse.self, from: data)
            if !decoded.status, let msg = decoded.error { throw SubDLError.apiError(msg) }
            return decoded
        } catch let error as SubDLError {
            throw error
        } catch {
            throw SubDLError.decodingError(error)
        }
    }

    // MARK: - Private: URL Builder

    private func buildURL(parameters: SubDLSearchParameters) throws -> URL {
        guard var components = URLComponents(string: config.baseURL) else {
            throw SubDLError.invalidURL
        }

        var items: [URLQueryItem] = [URLQueryItem(name: "api_key", value: config.apiKey)]

        if let v = parameters.filmName    { items.append(.init(name: "film_name",      value: v)) }
        if let v = parameters.type        { items.append(.init(name: "type",           value: v.rawValue)) }
        if let v = parameters.languages, !v.isEmpty {
            items.append(.init(name: "languages", value: SubDLLanguage.joined(v)))
        }
        if let v = parameters.imdbId      { items.append(.init(name: "imdb_id",        value: v)) }
        if let v = parameters.tmdbId      { items.append(.init(name: "tmdb_id",        value: String(v))) }
        if let v = parameters.sdId        { items.append(.init(name: "sd_id",          value: String(v))) }
        if let v = parameters.seasonNumber { items.append(.init(name: "season_number",  value: String(v))) }
        if let v = parameters.episodeNumber { items.append(.init(name: "episode_number", value: String(v))) }
        if let v = parameters.subsPerPage { items.append(.init(name: "subs_per_page",  value: String(min(v, 30)))) }
        if let v = parameters.hi          { items.append(.init(name: "hi",             value: v ? "1" : "0")) }
        if let v = parameters.page, v > 1 { items.append(.init(name: "page",          value: String(v))) }

        components.queryItems = items
        guard let url = components.url else { throw SubDLError.invalidURL }
        return url
    }

    // MARK: - Logging

    private func log(_ message: String) {
        guard config.debugLogging else { return }
        logger.debug("\(message, privacy: .public)")
    }
}

// MARK: - Async Sequence (Page-by-Page Streaming)

/// An `AsyncSequence` that fetches pages lazily, one at a time.
///
///     for try await page in client.pageSequence(for: params) {
///         let subtitles = page.response.subtitles ?? []
///         process(subtitles)
///     }
public struct SubDLPageSequence: AsyncSequence {
    public typealias Element = SubDLPage

    private let client: any SubDLClientProtocol
    private let initialParameters: SubDLSearchParameters

    public init(client: any SubDLClientProtocol, parameters: SubDLSearchParameters) {
        self.client            = client
        self.initialParameters = parameters
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(client: client, parameters: initialParameters)
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        private let client: any SubDLClientProtocol
        private var nextParameters: SubDLSearchParameters?

        init(client: any SubDLClientProtocol, parameters: SubDLSearchParameters) {
            self.client         = client
            self.nextParameters = parameters
        }

        public mutating func next() async throws -> SubDLPage? {
            guard let params = nextParameters else { return nil }
            let page       = try await client.searchPaged(params)
            nextParameters = page.nextPageParameters
            return page
        }
    }
}

extension SubDLClientProtocol {
    /// Returns a lazy `AsyncSequence` that pages through all results.
    public func pageSequence(for parameters: SubDLSearchParameters) -> SubDLPageSequence {
        SubDLPageSequence(client: self, parameters: parameters)
    }
}

// MARK: - ZIP Entry Listing

/// Lightweight in-memory listing of file entries inside a ZIP archive.
/// Useful for inspecting what subtitle files are inside a downloaded archive
/// without writing anything to disk.
public struct ZIPEntry: Sendable {
    public let filename: String
    public let uncompressedSize: UInt32
    public let compressedSize: UInt32
}

public extension Data {
    /// Returns a list of file entries contained in a ZIP archive.
    /// This is a minimal parser — it reads local file headers only.
    func zipEntries() -> [ZIPEntry] {
        var entries: [ZIPEntry] = []
        var offset = 0

        while offset + 30 <= count {
            // Local file header signature: PK\x03\x04
            let sig = self[offset..<offset+4]
            guard sig.elementsEqual([0x50, 0x4B, 0x03, 0x04]) else { break }

            let compressedSize   = uint32(at: offset + 18)
            let uncompressedSize = uint32(at: offset + 22)
            let filenameLength   = Int(uint16(at: offset + 26))
            let extraLength      = Int(uint16(at: offset + 28))

            guard offset + 30 + filenameLength <= count else { break }
            let nameData = self[(offset + 30)..<(offset + 30 + filenameLength)]
            let filename = String(bytes: nameData, encoding: .utf8)
                        ?? String(bytes: nameData, encoding: .isoLatin1)
                        ?? "<unknown>"

            entries.append(ZIPEntry(
                filename: filename,
                uncompressedSize: uncompressedSize,
                compressedSize: compressedSize
            ))

            offset += 30 + filenameLength + extraLength + Int(compressedSize)
        }

        return entries
    }

    // MARK: Helpers

    private func uint16(at offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    private func uint32(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        return UInt32(self[offset])
             | (UInt32(self[offset + 1]) << 8)
             | (UInt32(self[offset + 2]) << 16)
             | (UInt32(self[offset + 3]) << 24)
    }
}

// MARK: - Mock Client (for Testing)

/// A configurable mock you can use in XCTest targets.
/// Inject stubbed responses or errors per-call.
public final class SubDLMockClient: SubDLClientProtocol {

    public var stubbedResponse: SubDLResponse?
    public var stubbedError: Error?
    public var stubbedData: Data?
    public var delay: TimeInterval = 0

    public private(set) var searchCallCount   = 0
    public private(set) var downloadCallCount = 0
    public private(set) var lastParameters: SubDLSearchParameters?

    public init() {}

    private func simulateDelay() async throws {
        guard delay > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }

    private func resolvedResponse() throws -> SubDLResponse {
        if let error = stubbedError { throw error }
        return stubbedResponse ?? SubDLResponse(
            status: true,
            results: [],
            subtitles: [],
            error: nil,
            totalCount: 0
        )
    }

    public func search(_ parameters: SubDLSearchParameters) async throws -> SubDLResponse {
        try await simulateDelay()
        searchCallCount += 1
        lastParameters   = parameters
        return try resolvedResponse()
    }

    public func searchPaged(_ parameters: SubDLSearchParameters) async throws -> SubDLPage {
        let response = try await search(parameters)
        return SubDLPage(response: response, parameters: parameters, page: parameters.page ?? 1)
    }

    public func searchAll(_ parameters: SubDLSearchParameters) async throws -> [SubDLSubtitle] {
        let response = try await search(parameters)
        return response.subtitles ?? []
    }

    public func downloadSubtitle(_ subtitle: SubDLSubtitle) async throws -> Data {
        try await simulateDelay()
        downloadCallCount += 1
        if let error = stubbedError { throw error }
        return stubbedData ?? Data()
    }

    public func search(filmName: String, type: SubDLMediaType, languages: [SubDLLanguage]?) async throws -> SubDLResponse {
        try await search(SubDLSearchParameters(filmName: filmName, type: type, languages: languages))
    }

    public func search(tvShowName: String, season: Int, episode: Int, languages: [SubDLLanguage]?) async throws -> SubDLResponse {
        try await search(SubDLSearchParameters(filmName: tvShowName, type: .tv, languages: languages, seasonNumber: season, episodeNumber: episode))
    }

    public func search(imdbId: String, type: SubDLMediaType, languages: [SubDLLanguage]?) async throws -> SubDLResponse {
        try await search(SubDLSearchParameters(type: type, languages: languages, imdbId: imdbId))
    }

    public func search(tmdbId: Int, type: SubDLMediaType, languages: [SubDLLanguage]?) async throws -> SubDLResponse {
        try await search(SubDLSearchParameters(type: type, languages: languages, tmdbId: tmdbId))
    }

    public func searchPublisher(_ parameters: SubDLSearchParameters) -> AnyPublisher<SubDLResponse, Error> {
        Future { [weak self] promise in
            guard let self else { return }
            Task {
                do    { promise(.success(try await self.search(parameters))) }
                catch { promise(.failure(error)) }
            }
        }.eraseToAnyPublisher()
    }

    public func downloadPublisher(_ subtitle: SubDLSubtitle) -> AnyPublisher<Data, Error> {
        Future { [weak self] promise in
            guard let self else { return }
            Task {
                do    { promise(.success(try await self.downloadSubtitle(subtitle))) }
                catch { promise(.failure(error)) }
            }
        }.eraseToAnyPublisher()
    }
}

// MARK: - UI Layer

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - SubDLTestingViewController
// ─────────────────────────────────────────────────────────────────────────────

/// Pushed by SettingsViewController when the user taps "Testing Ground".
/// Provides a full search UI backed by SubDLClient.
final class SubDLTestingViewController: UIViewController,
    UITableViewDelegate, UITableViewDataSource {

    // MARK: Local Design Tokens (mirrors SettingsViewController.DS)
    enum DS {
        static let bgPrimary   = UIColor(hex: "#0A0A0F")
        static let bgCard      = UIColor(hex: "#111118")
        static let bgElevated  = UIColor(hex: "#16161F")
        static let bgInput     = UIColor(hex: "#1C1C28")
        static let border      = UIColor(hex: "#2A2A3A")
        static let textPrimary = UIColor(hex: "#F0F0FF")
        static let textSecond  = UIColor(hex: "#8888AA")
        static let textMuted   = UIColor(hex: "#444460")
        static let accent      = UIColor(hex: "#7B6FFF")
        static let success     = UIColor(hex: "#34D399")
        static let danger      = UIColor(hex: "#F87171")
    }

    // MARK: State
    private var apiKey: String {
        get { UserDefaults.standard.string(forKey: "SubDLAPIKey") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "SubDLAPIKey") }
    }
    private var filmName   = ""
    private var mediaType  = SubDLMediaType.movie
    private var languages: [SubDLLanguage] = [.arabic]
    private var season:    Int?
    private var episode:   Int?
    private var subsPerPage = 10
    private var subtitles: [SubDLSubtitle] = []
    private var statusText = "Configure above then tap Search"
    private var client: SubDLClient?

    // MARK: Sections
    private enum Sec: Int, CaseIterable {
        case config, search, actions, results
        var title: String {
            switch self {
            case .config:  return "Configuration"
            case .search:  return "Search Parameters"
            case .actions: return "Actions"
            case .results: return "Results"
            }
        }
    }
    private enum SearchRow: Int, CaseIterable {
        case filmName, type, language, season, episode, perPage
    }

    // MARK: UI
    private let tableView: UITableView = {
        let tv = UITableView(frame: .zero, style: .insetGrouped)
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.backgroundColor = .clear
        tv.separatorColor  = UIColor(hex: "#2A2A3A")
        tv.separatorInset  = UIEdgeInsets(top: 0, left: 58, bottom: 0, right: 0)
        return tv
    }()

    private let spinner: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .medium)
        s.color = UIColor(hex: "#7B6FFF")
        s.hidesWhenStopped = true
        return s
    }()

    // MARK: Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Subtitles DL"
        view.backgroundColor = DS.bgPrimary
        navigationController?.navigationBar.tintColor = DS.accent

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        tableView.delegate   = self
        tableView.dataSource = self
        tableView.register(TGValueCell.self,  forCellReuseIdentifier: "TGValue")
        tableView.register(TGActionCell.self, forCellReuseIdentifier: "TGAction")
        tableView.register(TGResultCell.self, forCellReuseIdentifier: "TGResult")

        navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
    }

    // MARK: Data Source

    func numberOfSections(in tableView: UITableView) -> Int { Sec.allCases.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Sec(rawValue: section)! {
        case .config:  return 1
        case .search:  return mediaType == .tv ? 6 : 4
        case .actions: return 2
        case .results: return max(1, subtitles.count)
        }
    }

    func tableView(_ tableView: UITableView,
                   viewForHeaderInSection section: Int) -> UIView? {
        var heading = Sec(rawValue: section)!.title
        if Sec(rawValue: section) == .results, !subtitles.isEmpty {
            heading += " (\(subtitles.count))"
        }
        let container = UIView(); container.backgroundColor = .clear
        let label = UILabel()
        label.text      = heading.uppercased()
        label.font      = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = DS.textMuted
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
        ])
        return container
    }

    func tableView(_ tableView: UITableView,
                   heightForHeaderInSection section: Int) -> CGFloat { 36 }
    func tableView(_ tableView: UITableView,
                   heightForFooterInSection section: Int) -> CGFloat { 4 }
    func tableView(_ tableView: UITableView,
                   viewForFooterInSection section: Int) -> UIView? { UIView() }
    func tableView(_ tableView: UITableView,
                   heightForRowAt indexPath: IndexPath) -> CGFloat {
        (Sec(rawValue: indexPath.section) == .results && !subtitles.isEmpty) ? 68 : 56
    }

    func tableView(_ tableView: UITableView,
                   cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch Sec(rawValue: indexPath.section)! {

        // ── Configuration ─────────────────────────────────────────────────
        case .config:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "TGValue", for: indexPath) as! TGValueCell
            let display = apiKey.isEmpty
                ? "Tap to set"
                : String(repeating: "•", count: min(apiKey.count, 14))
            cell.configure(
                icon: "key.fill", iconColor: UIColor(hex: "#F59E0B"),
                title: "API Key",
                value: display,
                valueColor: apiKey.isEmpty ? DS.danger : DS.textSecond)
            return cell

        // ── Search Parameters ─────────────────────────────────────────────
        case .search:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "TGValue", for: indexPath) as! TGValueCell
            switch SearchRow(rawValue: indexPath.row)! {
            case .filmName:
                cell.configure(
                    icon: "film.fill", iconColor: UIColor(hex: "#60A5FA"),
                    title: "Film / Show Name",
                    value: filmName.isEmpty ? "Required" : filmName,
                    valueColor: filmName.isEmpty ? DS.textMuted : DS.textSecond)
            case .type:
                cell.configure(
                    icon: mediaType == .movie ? "movieclapper.fill" : "tv.fill",
                    iconColor: UIColor(hex: "#A78BFA"),
                    title: "Type",
                    value: mediaType == .movie ? "Movie" : "TV Show",
                    valueColor: DS.accent)
            case .language:
                let display = languages.isEmpty
                    ? "Any" : languages.map(\.rawValue).joined(separator: ", ")
                cell.configure(
                    icon: "globe", iconColor: UIColor(hex: "#34D399"),
                    title: "Language",
                    value: display, valueColor: DS.textSecond)
            case .season:
                cell.configure(
                    icon: "number.circle.fill", iconColor: UIColor(hex: "#FB923C"),
                    title: "Season",
                    value: season.map(String.init) ?? "—",
                    valueColor: DS.textSecond)
            case .episode:
                cell.configure(
                    icon: "play.rectangle.fill", iconColor: UIColor(hex: "#F472B6"),
                    title: "Episode",
                    value: episode.map(String.init) ?? "—",
                    valueColor: DS.textSecond)
            case .perPage:
                cell.configure(
                    icon: "list.number", iconColor: UIColor(hex: "#818CF8"),
                    title: "Results / Page",
                    value: "\(subsPerPage)", valueColor: DS.textSecond)
            }
            return cell

        // ── Actions ───────────────────────────────────────────────────────
        case .actions:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "TGAction", for: indexPath) as! TGActionCell
            if indexPath.row == 0 {
                cell.configure(icon: "magnifyingglass.circle.fill",
                               iconColor: DS.accent,
                               title: "Search", titleColor: DS.accent)
            } else {
                cell.configure(icon: "trash.fill",
                               iconColor: DS.danger,
                               title: "Clear Cache", titleColor: DS.danger)
            }
            return cell

        // ── Results ───────────────────────────────────────────────────────
        case .results:
            if subtitles.isEmpty {
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: "TGAction", for: indexPath) as! TGActionCell
                cell.configure(icon: "magnifyingglass",
                               iconColor: DS.textMuted,
                               title: statusText, titleColor: DS.textMuted)
                cell.selectionStyle = .none
                return cell
            }
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "TGResult", for: indexPath) as! TGResultCell
            cell.configure(with: subtitles[indexPath.row])
            return cell
        }
    }

    // MARK: Delegate
    func tableView(_ tableView: UITableView,
                   didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Sec(rawValue: indexPath.section)! {
        case .config:
            editAPIKey()
        case .search:
            switch SearchRow(rawValue: indexPath.row)! {
            case .filmName: editFilmName()
            case .type:     toggleMediaType()
            case .language: pickLanguages()
            case .season:   editNumber(title: "Season",  current: season)  { self.season  = $0 }
            case .episode:  editNumber(title: "Episode", current: episode) { self.episode = $0 }
            case .perPage:  pickPerPage()
            }
        case .actions:
            indexPath.row == 0 ? performSearch() : clearCache()
        case .results:
            guard !subtitles.isEmpty else { return }
            let detail = SubDLSubtitleDetailViewController(
                subtitle: subtitles[indexPath.row],
                client: resolvedClient())
            navigationController?.pushViewController(detail, animated: true)
        }
    }

    // MARK: Editing Helpers

    private func editAPIKey() {
        let alert = UIAlertController(
            title: "SubDL API Key",
            message: "Get yours at subdl.com/panel/api",
            preferredStyle: .alert)
        alert.addTextField { [weak self] tf in
            tf.text = self?.apiKey
            tf.placeholder = "Paste your API key"
            tf.autocorrectionType = .no
            tf.autocapitalizationType = .none
            tf.tintColor = DS.accent
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            guard let self else { return }
            self.apiKey = alert.textFields?.first?.text?
                .trimmingCharacters(in: .whitespaces) ?? ""
            self.client = nil   // force re-creation with new key
            self.tableView.reloadRows(
                at: [IndexPath(row: 0, section: Sec.config.rawValue)], with: .none)
        })
        present(alert, animated: true)
    }

    private func editFilmName() {
        let alert = UIAlertController(title: "Film / Show Name",
                                      message: nil, preferredStyle: .alert)
        alert.addTextField { [weak self] tf in
            tf.text = self?.filmName
            tf.placeholder = "e.g. Inception"
            tf.autocapitalizationType = .words
            tf.tintColor = DS.accent
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            guard let self else { return }
            self.filmName = alert.textFields?.first?.text?
                .trimmingCharacters(in: .whitespaces) ?? ""
            self.tableView.reloadRows(
                at: [IndexPath(row: SearchRow.filmName.rawValue,
                               section: Sec.search.rawValue)], with: .none)
            
            // Uses TMDBCoverSearch; apiKey auto-loads from UserDefaults or prompts if missing
            TMDBCoverSearch.present(
                from:      self,
                filmName:  self.filmName,
                mediaType: self.mediaType
            ) { [weak self] (result: TMDBCoverResult?) in
                guard let self, let result else { return }
                self.filmName = result.name
                let newType: SubDLMediaType =
                    result.mediaType.lowercased() == "tv" ? .tv : .movie
                if newType != self.mediaType {
                    self.mediaType = newType
                    if self.mediaType == .movie {
                        self.season  = nil
                        self.episode = nil
                    }
                }
                // Use .none — the sheet has just finished dismissing and
                // .automatic can silently conflict with that animation,
                // causing the filmName row to appear stale.
                self.tableView.reloadSections(
                    IndexSet(integer: Sec.search.rawValue), with: .none)
            }
        })
        
        present(alert, animated: true) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                alert.textFields?.first?.becomeFirstResponder()
            }
        }
    }

    private func toggleMediaType() {
        mediaType = mediaType == .movie ? .tv : .movie
        if mediaType == .movie { season = nil; episode = nil }
        tableView.reloadSections(IndexSet(integer: Sec.search.rawValue), with: .automatic)

        // If there is already a film name, open the cover picker under the new
        // media type so the user can pick the correct title (e.g. "Ted" → "Ted 2")
        // and have the name update automatically from the chosen TMDBCoverResult.
        guard !filmName.isEmpty else { return }
        TMDBCoverSearch.present(
            from:      self,
            filmName:  filmName,
            mediaType: mediaType
        ) { [weak self] (result: TMDBCoverResult?) in
            guard let self, let result else { return }

            // Sync name from whichever poster the user tapped
            self.filmName = result.name

            // Also correct the type if the picked result disagrees with the toggle
            let pickedType: SubDLMediaType =
                result.mediaType.lowercased() == "tv" ? .tv : .movie
            if pickedType != self.mediaType {
                self.mediaType = pickedType
                if self.mediaType == .movie {
                    self.season  = nil
                    self.episode = nil
                }
            }

            self.tableView.reloadSections(
                IndexSet(integer: Sec.search.rawValue), with: .automatic)
        }
    }

    private func pickLanguages() {
        let sheet = UIAlertController(title: "Language",
                                      message: "Tap to toggle. Selecting none returns all languages.",
                                      preferredStyle: .actionSheet)
        let popular: [SubDLLanguage] = [
            .english, .arabic, .french, .german, .spanish, .portuguese,
            .italian, .russian, .japanese, .korean, .chinese, .turkish,
            .hindi, .dutch, .polish, .swedish, .norwegian, .danish,
        ]
        popular.forEach { lang in
            let on    = languages.contains(lang)
            let mark  = on ? "✓  " : "     "
            sheet.addAction(UIAlertAction(title: "\(mark)\(lang.rawValue)",
                                          style: .default) { [weak self] _ in
                guard let self else { return }
                if on { self.languages.removeAll { $0 == lang } }
                else  { self.languages.append(lang) }
                self.tableView.reloadRows(
                    at: [IndexPath(row: SearchRow.language.rawValue,
                                   section: Sec.search.rawValue)], with: .none)
            })
        }
        sheet.addAction(UIAlertAction(title: "Any Language (clear all)",
                                      style: .destructive) { [weak self] _ in
            self?.languages = []
            self?.tableView.reloadRows(
                at: [IndexPath(row: SearchRow.language.rawValue,
                               section: Sec.search.rawValue)], with: .none)
        })
        sheet.addAction(UIAlertAction(title: "Done", style: .cancel))
        present(sheet, animated: true)
    }

    private func editNumber(title: String,
                            current: Int?,
                            completion: @escaping (Int?) -> Void) {
        let alert = UIAlertController(title: title, message: nil,
                                      preferredStyle: .alert)
        alert.addTextField { tf in
            tf.text = current.map(String.init) ?? ""
            tf.placeholder = "e.g. 1"
            tf.keyboardType = .numberPad
            tf.tintColor = DS.accent
        }
        alert.addAction(UIAlertAction(title: "Clear", style: .destructive) { [weak self] _ in
            completion(nil)
            self?.tableView.reloadSections(
                IndexSet(integer: Sec.search.rawValue), with: .none)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            let val = Int(alert.textFields?.first?.text ?? "")
            completion(val)
            self?.tableView.reloadSections(
                IndexSet(integer: Sec.search.rawValue), with: .none)
        })
        present(alert, animated: true)
    }

    private func pickPerPage() {
        let sheet = UIAlertController(title: "Results per Page",
                                      message: nil, preferredStyle: .actionSheet)
        [5, 10, 20, 30].forEach { n in
            let mark = n == subsPerPage ? "✓  " : "     "
            sheet.addAction(UIAlertAction(title: "\(mark)\(n)", style: .default) { [weak self] _ in
                self?.subsPerPage = n
                self?.tableView.reloadRows(
                    at: [IndexPath(row: SearchRow.perPage.rawValue,
                                   section: Sec.search.rawValue)], with: .none)
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(sheet, animated: true)
    }

    // MARK: Search

    private func resolvedClient() -> SubDLClient {
        if let existing = client { return existing }
        let cfg = SubDLConfiguration(
            apiKey: apiKey,
            maxRetries: 3,
            cacheTTL: 300,
            requestsPerSecond: 5,
            debugLogging: true)
        let c  = SubDLClient(configuration: cfg)
        client = c
        return c
    }

    private func performSearch() {
        guard !apiKey.isEmpty else {
            let alert = UIAlertController(
                title: "API Key Required",
                message: "Set your SubDL API key in the Configuration section.",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Set Now", style: .default) { [weak self] _ in
                self?.editAPIKey()
            })
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            present(alert, animated: true)
            return
        }
        guard !filmName.isEmpty else {
            let alert = UIAlertController(title: "Film Name Required",
                                          message: "Enter a film or show name to search.",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
                self?.editFilmName()
            })
            present(alert, animated: true)
            return
        }

        setLoading(true)
        subtitles  = []
        statusText = "Searching…"
        tableView.reloadSections(IndexSet(integer: Sec.results.rawValue), with: .automatic)

        let params = SubDLSearchParameters(
            filmName:      filmName,
            type:          mediaType,
            languages:     languages.isEmpty ? nil : languages,
            seasonNumber:  season,
            episodeNumber: episode,
            subsPerPage:   subsPerPage)

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let response   = try await self.resolvedClient().search(params)
                self.subtitles = response.subtitles ?? []
                self.statusText = self.subtitles.isEmpty
                    ? "No subtitles found for this query"
                    : "Tap a result to view details"
            } catch {
                self.statusText = error.localizedDescription
            }
            self.setLoading(false)
            self.tableView.reloadSections(
                IndexSet(integer: Sec.results.rawValue), with: .automatic)
        }
    }

    private func clearCache() {
        resolvedClient().invalidateCache()
        let alert = UIAlertController(title: "Cache Cleared",
                                      message: "All cached responses have been removed.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func setLoading(_ on: Bool) {
        if on { spinner.startAnimating() } else { spinner.stopAnimating() }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - SubDLSubtitleDetailViewController
// ─────────────────────────────────────────────────────────────────────────────

/// Drilled into from SubDLTestingViewController; shows full subtitle
/// metadata, allows download, and lists ZIP file entries.
final class SubDLSubtitleDetailViewController: UIViewController,
    UITableViewDelegate, UITableViewDataSource {

    private typealias DS = SubDLTestingViewController.DS

    // MARK: State
    private let subtitle: SubDLSubtitle
    private let client:   SubDLClient
    private let filmName: String         // folder name used for SubDLFileBridge
    private let mediaType: SubDLMediaType
    private var zipEntries: [ZIPEntry]  = []
    private var rawZipData: Data?        // kept so we can extract later
    private var isDownloading           = false
    private var downloadError: String?
    private var savedFileNames: [String] = []   // names saved to My Files
    private var isSaving                = false
    private var saveError: String?

    // MARK: Sections
    private enum Sec: Int, CaseIterable {
        case metadata, download, zipContents, saveToFiles
        var title: String {
            switch self {
            case .metadata:    return "Subtitle Info"
            case .download:    return "Download"
            case .zipContents: return "ZIP Contents"
            case .saveToFiles: return "Save to My Files"
            }
        }
    }

    // Metadata rows: (icon, iconColor, label, value)
    private var metaRows: [(String, UIColor, String, String)] {
        var rows: [(String, UIColor, String, String)] = []
        if let v = subtitle.name ?? subtitle.releaseName {
            rows.append(("doc.text.fill",  UIColor(hex: "#60A5FA"), "Name",    v))
        }
        if let v = subtitle.lang {
            let langName = SubDLLanguage(rawValue: v.uppercased()).map { _ in v } ?? v
            rows.append(("globe",          UIColor(hex: "#34D399"), "Language", langName))
        }
        if let v = subtitle.author {
            rows.append(("person.fill",    UIColor(hex: "#A78BFA"), "Author",   v))
        }
        if let v = subtitle.season {
            rows.append(("number.circle.fill", UIColor(hex: "#FB923C"), "Season", "\(v)"))
        }
        if let v = subtitle.episode {
            rows.append(("play.rectangle.fill", UIColor(hex: "#F472B6"), "Episode", "\(v)"))
        }
        if let v = subtitle.isHi {
            rows.append(("ear.fill",       UIColor(hex: "#818CF8"), "Hearing Impaired", v ? "Yes" : "No"))
        }
        if let v = subtitle.isCC {
            rows.append(("captions.bubble.fill", UIColor(hex: "#6366F1"), "Closed Captions", v ? "Yes" : "No"))
        }
        if let url = subtitle.downloadURL?.absoluteString {
            rows.append(("link",           UIColor(hex: "#8888AA"), "Download URL", url))
        }
        return rows
    }

    // MARK: UI
    private let tableView: UITableView = {
        let tv = UITableView(frame: .zero, style: .insetGrouped)
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.backgroundColor = .clear
        tv.separatorColor  = UIColor(hex: "#2A2A3A")
        tv.separatorInset  = UIEdgeInsets(top: 0, left: 58, bottom: 0, right: 0)
        return tv
    }()

    private let spinner: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .medium)
        s.color = UIColor(hex: "#7B6FFF")
        s.hidesWhenStopped = true
        return s
    }()

    // MARK: Init
    init(subtitle: SubDLSubtitle, client: SubDLClient,
         filmName: String = "", mediaType: SubDLMediaType = .movie) {
        self.subtitle  = subtitle
        self.client    = client
        self.filmName  = filmName.isEmpty
            ? (subtitle.name ?? subtitle.releaseName ?? "Unknown")
            : filmName
        self.mediaType = mediaType
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Subtitle Detail"
        view.backgroundColor = DS.bgPrimary
        navigationController?.navigationBar.tintColor = DS.accent

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        tableView.delegate   = self
        tableView.dataSource = self
        tableView.register(TGValueCell.self,  forCellReuseIdentifier: "TGValue")
        tableView.register(TGActionCell.self, forCellReuseIdentifier: "TGAction")
        tableView.register(TGZipCell.self,    forCellReuseIdentifier: "TGZip")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Plain")

        navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
    }

    // MARK: Data Source
    func numberOfSections(in tableView: UITableView) -> Int { Sec.allCases.count }

    func tableView(_ tableView: UITableView,
                   numberOfRowsInSection section: Int) -> Int {
        switch Sec(rawValue: section)! {
        case .metadata:    return metaRows.count
        case .download:    return 1
        case .zipContents: return zipEntries.isEmpty ? 0 : zipEntries.count
        case .saveToFiles: return rawZipData != nil ? 1 : 0
        }
    }

    func tableView(_ tableView: UITableView,
                   viewForHeaderInSection section: Int) -> UIView? {
        let sec = Sec(rawValue: section)!
        if sec == .zipContents && zipEntries.isEmpty { return nil }
        if sec == .saveToFiles && rawZipData == nil   { return nil }
        let container = UIView(); container.backgroundColor = .clear
        let label = UILabel()
        label.text      = sec.title.uppercased()
        label.font      = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = DS.textMuted
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
        ])
        return container
    }

    func tableView(_ tableView: UITableView,
                   heightForHeaderInSection section: Int) -> CGFloat {
        let sec = Sec(rawValue: section)!
        if sec == .zipContents && zipEntries.isEmpty { return 0 }
        if sec == .saveToFiles && rawZipData == nil  { return 0 }
        return 36
    }
    func tableView(_ tableView: UITableView,
                   heightForFooterInSection section: Int) -> CGFloat { 4 }
    func tableView(_ tableView: UITableView,
                   viewForFooterInSection section: Int) -> UIView? { UIView() }
    func tableView(_ tableView: UITableView,
                   heightForRowAt indexPath: IndexPath) -> CGFloat { 56 }

    func tableView(_ tableView: UITableView,
                   cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch Sec(rawValue: indexPath.section)! {

        case .metadata:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "TGValue", for: indexPath) as! TGValueCell
            let (icon, color, label, value) = metaRows[indexPath.row]
            cell.configure(icon: icon, iconColor: color,
                           title: label, value: value,
                           valueColor: DS.textSecond)
            cell.selectionStyle = .none
            return cell

        case .download:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "TGAction", for: indexPath) as! TGActionCell
            if isDownloading {
                cell.configure(icon: "arrow.down.circle",
                               iconColor: DS.textMuted,
                               title: "Downloading…", titleColor: DS.textMuted)
                cell.selectionStyle = .none
            } else if let err = downloadError {
                cell.configure(icon: "exclamationmark.triangle.fill",
                               iconColor: DS.danger,
                               title: err, titleColor: DS.danger)
                cell.selectionStyle = .default
            } else if !zipEntries.isEmpty {
                cell.configure(icon: "checkmark.circle.fill",
                               iconColor: DS.success,
                               title: "Downloaded — \(zipEntries.count) file(s) found",
                               titleColor: DS.success)
                cell.selectionStyle = .none
            } else {
                cell.configure(icon: "arrow.down.circle.fill",
                               iconColor: DS.accent,
                               title: subtitle.downloadURL != nil
                                   ? "Download ZIP" : "No download URL",
                               titleColor: subtitle.downloadURL != nil
                                   ? DS.accent : DS.textMuted)
                cell.selectionStyle = subtitle.downloadURL != nil ? .default : .none
            }
            return cell

        case .zipContents:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "TGZip", for: indexPath) as! TGZipCell
            cell.configure(with: zipEntries[indexPath.row])
            return cell

        case .saveToFiles:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "TGAction", for: indexPath) as! TGActionCell
            if isSaving {
                cell.configure(icon: "square.and.arrow.down",
                               iconColor: DS.textMuted,
                               title: "Saving…", titleColor: DS.textMuted)
                cell.selectionStyle = .none
            } else if let err = saveError {
                cell.configure(icon: "exclamationmark.triangle.fill",
                               iconColor: DS.danger,
                               title: err, titleColor: DS.danger)
                cell.selectionStyle = .default
            } else if !savedFileNames.isEmpty {
                let names = savedFileNames.joined(separator: ", ")
                cell.configure(icon: "checkmark.circle.fill",
                               iconColor: DS.success,
                               title: "Saved: \(names)", titleColor: DS.success)
                cell.selectionStyle = .none
            } else {
                cell.configure(icon: "square.and.arrow.down.fill",
                               iconColor: DS.accent,
                               title: "Save to My Files", titleColor: DS.accent)
                cell.selectionStyle = .default
            }
            return cell
        }
    }

    // MARK: Delegate
    func tableView(_ tableView: UITableView,
                   didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Sec(rawValue: indexPath.section)! {
        case .metadata: break
        case .download:
            guard !isDownloading, zipEntries.isEmpty,
                  subtitle.downloadURL != nil else { return }
            downloadSubtitle()
        case .zipContents: break
        case .saveToFiles:
            guard rawZipData != nil, !isSaving, savedFileNames.isEmpty else { return }
            saveToFiles()
        }
    }

    // MARK: Save to My Files
    private func saveToFiles() {
        guard let zipData = rawZipData else { return }

        isSaving  = true
        saveError = nil
        tableView.reloadSections(IndexSet(integer: Sec.saveToFiles.rawValue), with: .none)
        spinner.startAnimating()

        // Capture stored properties before leaving the main actor.
        let mediaName = filmName

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }

            do {
                // Write ZIP bytes to a temp file so ZIPFoundation can open it.
                let tmp    = FileManager.default.temporaryDirectory
                let zipURL = tmp.appendingPathComponent(UUID().uuidString + ".zip")
                try zipData.write(to: zipURL)
                defer { try? FileManager.default.removeItem(at: zipURL) }

                let archive = try Archive(url: zipURL, accessMode: .read)

                // Only keep recognised subtitle formats — skip everything else.
                let subtitleExtensions: Set<String> = ["srt", "vtt", "ass"]
                let subtitleEntries = archive.filter {
                    $0.type == .file &&
                    subtitleExtensions.contains(
                        ($0.path as NSString).pathExtension.lowercased())
                }

                guard !subtitleEntries.isEmpty else {
                    throw NSError(
                        domain: "SubDL", code: -1,
                        userInfo: [NSLocalizedDescriptionKey:
                            "No subtitle files (.srt / .vtt / .ass) found in the download."])
                }

                // Extract each entry's bytes in-memory and hand straight to the bridge.
                var savedNames: [String] = []
                var firstError: Error?

                for entry in subtitleEntries {
                    var entryData = Data()
                    _ = try archive.extract(entry) { chunk in entryData.append(chunk) }

                    let fileName = (entry.path as NSString).lastPathComponent

                    // Bridge completion fires on the main queue; bridge via a continuation
                    // so we serialise the loop and collect results cleanly.
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        SubDLFileBridge.save(data: entryData,
                                            fileName: fileName,
                                            mediaName: mediaName) { result in
                            switch result {
                            case .success:
                                savedNames.append(fileName)
                            case .failure(let error):
                                if firstError == nil { firstError = error }
                            }
                            cont.resume()
                        }
                    }
                }

                // Hard-fail only when nothing was saved at all.
                if savedNames.isEmpty, let error = firstError {
                    throw error
                }

                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isSaving       = false
                    self.savedFileNames = savedNames
                    self.saveError      = nil
                    self.spinner.stopAnimating()
                    self.tableView.reloadSections(
                        IndexSet(integer: Sec.saveToFiles.rawValue), with: .automatic)
                }

            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isSaving  = false
                    self.saveError = error.localizedDescription
                    self.spinner.stopAnimating()
                    self.tableView.reloadSections(
                        IndexSet(integer: Sec.saveToFiles.rawValue), with: .automatic)
                }
            }
        }
    }

    // MARK: Download
    private func downloadSubtitle() {
        isDownloading = true
        downloadError = nil
        spinner.startAnimating()
        tableView.reloadRows(at: [IndexPath(row: 0, section: Sec.download.rawValue)],
                             with: .none)

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let data         = try await self.client.downloadSubtitle(self.subtitle)
                self.rawZipData  = data
                self.zipEntries  = data.zipEntries()
                self.downloadError = self.zipEntries.isEmpty
                    ? "Downloaded but no readable entries found"
                    : nil
            } catch {
                self.downloadError = error.localizedDescription
            }
            self.isDownloading = false
            self.spinner.stopAnimating()
            self.tableView.reloadSections(
                IndexSet([Sec.download.rawValue,
                          Sec.zipContents.rawValue,
                          Sec.saveToFiles.rawValue]),
                with: .automatic)
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - TGValueCell
// ─────────────────────────────────────────────────────────────────────────────

/// Row with icon + title on the left, value + chevron on the right.
/// Used for both configuration and search parameter rows.
final class TGValueCell: UITableViewCell {

    private typealias DS = SubDLTestingViewController.DS

    private let iconBg    = UIView()
    private let iconIV    = UIImageView()
    private let titleLbl  = UILabel()
    private let valueLbl  = UILabel()
    private let chevron   = UIImageView()

    override init(style: UITableViewCell.CellStyle,
                  reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = DS.bgCard
        let sel = UIView(); sel.backgroundColor = DS.bgElevated
        selectedBackgroundView = sel

        // Icon background
        iconBg.layer.cornerRadius = 8
        iconBg.clipsToBounds = true
        iconBg.translatesAutoresizingMaskIntoConstraints = false

        iconIV.contentMode = .scaleAspectFit
        iconIV.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconIV)

        titleLbl.font      = .systemFont(ofSize: 16)
        titleLbl.textColor = DS.textPrimary
        valueLbl.font      = .systemFont(ofSize: 14)
        valueLbl.textColor = DS.textSecond
        valueLbl.textAlignment = .right

        chevron.image = UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        chevron.tintColor = DS.textMuted

        [iconBg, titleLbl, UIView(), valueLbl, chevron].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = true
        }

        let stack = UIStackView(arrangedSubviews: [iconBg, titleLbl, UIView(), valueLbl, chevron])
        stack.axis = .horizontal; stack.spacing = 14; stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            iconBg.widthAnchor.constraint(equalToConstant: 32),
            iconBg.heightAnchor.constraint(equalToConstant: 32),
            iconIV.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconIV.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),
            iconIV.widthAnchor.constraint(equalToConstant: 16),
            iconIV.heightAnchor.constraint(equalToConstant: 16),
            chevron.widthAnchor.constraint(equalToConstant: 12),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(icon: String, iconColor: UIColor,
                   title: String, value: String,
                   valueColor: UIColor) {
        iconBg.backgroundColor = iconColor.withAlphaComponent(0.15)
        iconBg.layer.borderWidth = 1
        iconBg.layer.borderColor = iconColor.withAlphaComponent(0.3).cgColor
        iconIV.image = UIImage(
            systemName: icon,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        iconIV.tintColor  = iconColor
        titleLbl.text     = title
        valueLbl.text     = value
        valueLbl.textColor = valueColor
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - TGActionCell
// ─────────────────────────────────────────────────────────────────────────────

/// Centred icon + title row used for action rows (Search, Clear Cache, Download).
final class TGActionCell: UITableViewCell {

    private typealias DS = SubDLTestingViewController.DS

    private let iconBg   = UIView()
    private let iconIV   = UIImageView()
    private let titleLbl = UILabel()

    override init(style: UITableViewCell.CellStyle,
                  reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = DS.bgCard
        let sel = UIView(); sel.backgroundColor = DS.bgElevated
        selectedBackgroundView = sel

        iconBg.layer.cornerRadius = 8; iconBg.clipsToBounds = true
        iconBg.translatesAutoresizingMaskIntoConstraints = false
        iconIV.contentMode = .scaleAspectFit
        iconIV.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconIV)

        titleLbl.font = .systemFont(ofSize: 16, weight: .medium)

        let stack = UIStackView(arrangedSubviews: [iconBg, titleLbl])
        stack.axis = .horizontal; stack.spacing = 14; stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            iconBg.widthAnchor.constraint(equalToConstant: 32),
            iconBg.heightAnchor.constraint(equalToConstant: 32),
            iconIV.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconIV.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),
            iconIV.widthAnchor.constraint(equalToConstant: 16),
            iconIV.heightAnchor.constraint(equalToConstant: 16),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(icon: String, iconColor: UIColor,
                   title: String, titleColor: UIColor) {
        iconBg.backgroundColor = iconColor.withAlphaComponent(0.15)
        iconBg.layer.borderWidth = 1
        iconBg.layer.borderColor = iconColor.withAlphaComponent(0.3).cgColor
        iconIV.image = UIImage(
            systemName: icon,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        iconIV.tintColor  = iconColor
        titleLbl.text      = title
        titleLbl.textColor = titleColor
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - TGResultCell
// ─────────────────────────────────────────────────────────────────────────────

/// Two-line result row showing subtitle name, language, author, and badges.
final class TGResultCell: UITableViewCell {

    private typealias DS = SubDLTestingViewController.DS

    private let iconBg    = UIView()
    private let iconIV    = UIImageView()
    private let nameLbl   = UILabel()
    private let metaLbl   = UILabel()
    private let hiBadge   = TGBadge(text: "HI",  color: UIColor(hex: "#818CF8"))
    private let ccBadge   = TGBadge(text: "CC",  color: UIColor(hex: "#34D399"))
    private let chevron   = UIImageView()

    override init(style: UITableViewCell.CellStyle,
                  reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = DS.bgCard
        let sel = UIView(); sel.backgroundColor = DS.bgElevated
        selectedBackgroundView = sel

        // Icon
        iconBg.layer.cornerRadius = 8; iconBg.clipsToBounds = true
        iconBg.backgroundColor    = UIColor(hex: "#7B6FFF").withAlphaComponent(0.15)
        iconBg.layer.borderWidth  = 1
        iconBg.layer.borderColor  = UIColor(hex: "#7B6FFF").withAlphaComponent(0.3).cgColor
        iconBg.translatesAutoresizingMaskIntoConstraints = false
        iconIV.image = UIImage(
            systemName: "captions.bubble.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        iconIV.tintColor = UIColor(hex: "#7B6FFF")
        iconIV.contentMode = .scaleAspectFit
        iconIV.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconIV)

        // Labels
        nameLbl.font = .systemFont(ofSize: 14, weight: .medium)
        nameLbl.textColor = DS.textPrimary
        nameLbl.lineBreakMode = .byTruncatingTail

        metaLbl.font = .systemFont(ofSize: 12)
        metaLbl.textColor = DS.textSecond

        // Badges stack
        let badgeStack = UIStackView(arrangedSubviews: [hiBadge, ccBadge])
        badgeStack.axis = .horizontal; badgeStack.spacing = 4

        // Info stack (name + meta row)
        let metaRow = UIStackView(arrangedSubviews: [metaLbl, badgeStack, UIView()])
        metaRow.axis = .horizontal; metaRow.spacing = 6; metaRow.alignment = .center

        let infoStack = UIStackView(arrangedSubviews: [nameLbl, metaRow])
        infoStack.axis = .vertical; infoStack.spacing = 3

        // Chevron
        chevron.image = UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        chevron.tintColor = DS.textMuted

        let outer = UIStackView(arrangedSubviews: [iconBg, infoStack, chevron])
        outer.axis = .horizontal; outer.spacing = 14; outer.alignment = .center
        outer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(outer)

        NSLayoutConstraint.activate([
            iconBg.widthAnchor.constraint(equalToConstant: 32),
            iconBg.heightAnchor.constraint(equalToConstant: 32),
            iconIV.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconIV.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),
            iconIV.widthAnchor.constraint(equalToConstant: 16),
            iconIV.heightAnchor.constraint(equalToConstant: 16),
            chevron.widthAnchor.constraint(equalToConstant: 12),
            outer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            outer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            outer.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            outer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(with sub: SubDLSubtitle) {
        nameLbl.text = sub.name ?? sub.releaseName ?? "Unknown"
        var parts: [String] = []
        if let l = sub.lang   { parts.append(l) }
        if let a = sub.author { parts.append("by \(a)") }
        if let s = sub.season, let e = sub.episode { parts.append("S\(s)E\(e)") }
        metaLbl.text = parts.joined(separator: " · ")
        hiBadge.isHidden = !(sub.isHi ?? false)
        ccBadge.isHidden = !(sub.isCC ?? false)
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - TGZipCell
// ─────────────────────────────────────────────────────────────────────────────

/// One row per ZIP entry in SubDLSubtitleDetailViewController.
final class TGZipCell: UITableViewCell {

    private typealias DS = SubDLTestingViewController.DS

    private let iconBg   = UIView()
    private let iconIV   = UIImageView()
    private let nameLbl  = UILabel()
    private let sizeLbl  = UILabel()

    override init(style: UITableViewCell.CellStyle,
                  reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = DS.bgCard
        selectionStyle  = .none

        iconBg.layer.cornerRadius = 8; iconBg.clipsToBounds = true
        iconBg.backgroundColor    = UIColor(hex: "#34D399").withAlphaComponent(0.15)
        iconBg.layer.borderWidth  = 1
        iconBg.layer.borderColor  = UIColor(hex: "#34D399").withAlphaComponent(0.3).cgColor
        iconBg.translatesAutoresizingMaskIntoConstraints = false
        iconIV.image = UIImage(
            systemName: "doc.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        iconIV.tintColor = UIColor(hex: "#34D399")
        iconIV.contentMode = .scaleAspectFit
        iconIV.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconIV)

        nameLbl.font = .systemFont(ofSize: 14)
        nameLbl.textColor = DS.textPrimary
        nameLbl.lineBreakMode = .byTruncatingMiddle

        sizeLbl.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        sizeLbl.textColor = DS.textSecond

        let stack = UIStackView(arrangedSubviews: [iconBg, nameLbl, UIView(), sizeLbl])
        stack.axis = .horizontal; stack.spacing = 14; stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            iconBg.widthAnchor.constraint(equalToConstant: 32),
            iconBg.heightAnchor.constraint(equalToConstant: 32),
            iconIV.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconIV.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),
            iconIV.widthAnchor.constraint(equalToConstant: 16),
            iconIV.heightAnchor.constraint(equalToConstant: 16),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(with entry: ZIPEntry) {
        nameLbl.text = entry.filename
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB]
        formatter.countStyle   = .file
        sizeLbl.text = formatter.string(fromByteCount: Int64(entry.uncompressedSize))
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - TGBadge
// ─────────────────────────────────────────────────────────────────────────────

/// Tiny pill badge ("HI", "CC") used inside TGResultCell.
private final class TGBadge: UIView {
    init(text: String, color: UIColor) {
        super.init(frame: .zero)
        backgroundColor = color.withAlphaComponent(0.15)
        layer.cornerRadius = 4
        layer.borderWidth  = 1
        layer.borderColor  = color.withAlphaComponent(0.4).cgColor

        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 9, weight: .bold)
        label.textColor = color
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}
