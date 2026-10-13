//  TMDBCoversFetcher.swift
//  RS Infinity
//
//  Rewritten for pure TMDB API — https://www.themoviedb.org/settings/api
//  All SubDL references removed.  TMDB API key is the sole credential.
//

import UIKit
import os.log

// ═══════════════════════════════════════════════════════════════════════════
// MARK: - TMDBCoverResult
// ═══════════════════════════════════════════════════════════════════════════

/// A single cover-art result from a TMDB title search.
public struct TMDBCoverResult: Sendable, Identifiable, Hashable {

    /// Unique identity — mirrors `tmdbId`.
    public var id: Int { tmdbId }

    /// TMDB internal title ID.
    public let tmdbId: Int

    /// Canonical title returned by TMDB.
    public let name: String

    /// Release year (movie) or first-air year (TV).
    public let year: Int?

    /// `"movie"` or `"tv"`.
    public let mediaType: String

    /// Short plot overview from TMDB.
    public let overview: String?

    /// Full poster URL (w342). `nil` when TMDB returned no poster path.
    public let posterURL: URL?

    /// Full backdrop URL (w780). `nil` when TMDB returned no backdrop path.
    public let backdropURL: URL?

    /// Average user vote (0 – 10).
    public let voteAverage: Double?

    // Hashable / Equatable keyed on tmdbId so duplicates are collapsed.
    public func hash(into hasher: inout Hasher) { hasher.combine(tmdbId) }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.tmdbId == rhs.tmdbId }
}

// ═══════════════════════════════════════════════════════════════════════════
// MARK: - TMDBCoverError
// ═══════════════════════════════════════════════════════════════════════════

public enum TMDBCoverError: Error, LocalizedError, Sendable {
    case missingAPIKey
    case emptyQuery
    case invalidURL
    case networkError(Error)
    case noResultsFound
    case decodingError(Error)
    case imageDecode
    case noPosterAvailable

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:        return "A TMDB API key is required. Get one free at themoviedb.org/settings/api"
        case .emptyQuery:           return "Please enter a title to search."
        case .invalidURL:           return "Could not build a valid request URL."
        case .networkError(let e):  return "Network error: \(e.localizedDescription)"
        case .noResultsFound:       return "No matching titles found on TMDB."
        case .decodingError(let e): return "Decode error: \(e.localizedDescription)"
        case .imageDecode:          return "The server returned an invalid image."
        case .noPosterAvailable:    return "No poster image is available for this title."
        }
    }
}

// ═══════════════════════════════════════════════════════════════════════════
// MARK: - TMDB API Key Management
// ═══════════════════════════════════════════════════════════════════════════

/// Persistent storage helpers for the TMDB v3 API key.
///
/// ```swift
/// // Save once (e.g. on first launch or in a Settings screen)
/// TMDBApiKey.save("abc123…")
///
/// // Load anywhere
/// if let key = await TMDBApiKey.load() { … }
/// ```
public enum TMDBApiKey {

    private static let storageKey = "com.tmdb.apikey.v3"

    /// Load the stored TMDB API key from UserDefaults.
    /// Returns `nil` if no key has been saved.
    @MainActor
    public static func load() -> String? {
        UserDefaults.standard.string(forKey: storageKey)
    }

    /// Persist a TMDB API key.  Whitespace is trimmed automatically.
    @MainActor
    public static func save(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        UserDefaults.standard.set(trimmed, forKey: storageKey)
    }

    /// Remove the stored key.
    @MainActor
    public static func remove() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }

    /// Whether a non-empty key is currently stored.
    @MainActor
    public static func isSet() -> Bool {
        guard let key = load() else { return false }
        return !key.isEmpty
    }
}

// ═══════════════════════════════════════════════════════════════════════════
// MARK: - TMDBCoversFetcher  (Actor)
// ═══════════════════════════════════════════════════════════════════════════

/// Fetches movie / TV-show poster covers purely from **TMDB**.
///
/// ### Usage
/// ```swift
/// let fetcher = TMDBCoversFetcher(apiKey: "YOUR_TMDB_KEY")
/// let covers  = try await fetcher.fetchCovers(for: "Inception", type: .movie)
/// let image   = try await fetcher.coverImage(for: covers[0])
/// ```
public actor TMDBCoversFetcher {

    // ── Constants ────────────────────────────────────────────────────────────

    /// TMDB image CDN — poster (standard).
    public static let tmdbImageBase   = "https://image.tmdb.org/t/p/w342"

    /// TMDB image CDN — poster (high-res).
    public static let tmdbImageBaseHD = "https://image.tmdb.org/t/p/w500"

    /// TMDB image CDN — backdrop.
    public  static let backdropBase   = "https://image.tmdb.org/t/p/w780"

    /// TMDB API v3 base.
    public  static let tmdbAPIBase    = "https://api.themoviedb.org/3"

    // ── State ────────────────────────────────────────────────────────────────

    private let apiKey:  String
    private let session: URLSession

    /// In-memory poster image cache (thread-safe from actor context).
    nonisolated private let imageCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit     = 80
        c.totalCostLimit = 80 * 1024 * 1024   // ~80 MB
        return c
    }()

    nonisolated private let logger = Logger(
        subsystem: "com.tmdb.client", category: "TMDBCoversFetcher")

    // ── Init ─────────────────────────────────────────────────────────────────

    /// - Parameters:
    ///   - apiKey:  Your TMDB v3 API key (themoviedb.org/settings/api).
    ///   - session: `URLSession` to use. Defaults to `.shared`.
    public init(
        apiKey:  String,
        session: URLSession = .shared
    ) {
        self.apiKey  = apiKey
        self.session = session
    }

    // ── Public API ────────────────────────────────────────────────────────────

    /// Search TMDB for titles matching `name` and return cover results.
    ///
    /// - Parameters:
    ///   - name: Film or show title typed by the user.
    ///   - type: `.movie` or `.tv` — hits the corresponding TMDB search endpoint.
    /// - Returns: Deduplicated array of ``TMDBCoverResult``, ordered by
    ///            relevance (API order preserved).
    public func fetchCovers(
        for name: String,
        type: SubDLMediaType,
        year: Int? = nil
    ) async throws -> [TMDBCoverResult] {

        guard !apiKey.isEmpty else { throw TMDBCoverError.missingAPIKey }

        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw TMDBCoverError.emptyQuery }

        let rawItems = try await searchTMDB(name: trimmed, type: type, year: year)
        guard !rawItems.isEmpty else { throw TMDBCoverError.noResultsFound }

        // Build public results, deduplicating on tmdbId
        var seen    = Set<Int>()
        var results = [TMDBCoverResult]()

        for item in rawItems {
            guard seen.insert(item.tmdbId).inserted else { continue }

            let posterURL   = buildImageURL(from: item.posterPath,   base: Self.tmdbImageBase)
            let backdropURL = buildImageURL(from: item.backdropPath, base: Self.backdropBase)

            if posterURL == nil {
                logger.warning("""
                    [TMDBFetcher] poster=nil for \
                    tmdbId=\(item.tmdbId, privacy: .public) \
                    name='\(item.name, privacy: .public)'
                    """)
            }

            results.append(TMDBCoverResult(
                tmdbId:      item.tmdbId,
                name:        item.name,
                year:        item.year,
                mediaType:   type.rawValue,
                overview:    item.overview,
                posterURL:   posterURL,
                backdropURL: backdropURL,
                voteAverage: item.voteAverage
            ))
        }
        return results
    }

    /// Download (and cache) the poster `UIImage` for a given result.
    ///
    /// - Parameter result: A ``TMDBCoverResult`` with a non-nil `posterURL`.
    /// - Parameter hiRes: Pass `true` to fetch the w500 variant. Default `false`.
    public func coverImage(
        for result: TMDBCoverResult,
        hiRes: Bool = false
    ) async throws -> UIImage {

        guard let url = posterURL(for: result, hiRes: hiRes) else {
            throw TMDBCoverError.noPosterAvailable
        }
        return try await downloadImage(from: url)
    }

    /// Pre-warm the cache for a set of results.  Errors are silently swallowed.
    public func prefetchCovers(_ results: [TMDBCoverResult]) async {
        await withTaskGroup(of: Void.self) { group in
            for result in results {
                group.addTask { _ = try? await self.coverImage(for: result) }
            }
        }
    }

    /// Remove all cached images.
    nonisolated public func clearImageCache() {
        imageCache.removeAllObjects()
    }

    // ── Private helpers ───────────────────────────────────────────────────────

    private func searchTMDB(
        name: String,
        type: SubDLMediaType,
        year: Int? = nil
    ) async throws -> [_TMDBRawResult] {

        // TMDB has separate search endpoints for movies and TV shows.
        let mediaPath = type == .tv ? "tv" : "movie"
        guard var comps = URLComponents(
            string: "\(Self.tmdbAPIBase)/search/\(mediaPath)") else {
            throw TMDBCoverError.invalidURL
        }
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "query",   value: name),
        ]
        // Add the year narrowing parameter — movie uses "year",
        // TV uses "first_air_date_year" per the TMDB v3 spec.
        if let year {
            let paramName = type == .tv ? "first_air_date_year" : "year"
            queryItems.append(URLQueryItem(name: paramName, value: String(year)))
        }
        comps.queryItems = queryItems
        guard let url = comps.url else { throw TMDBCoverError.invalidURL }

        logger.debug("[TMDBFetcher] GET \(url.absoluteString, privacy: .public)")

        do {
            let (data, response) = try await session.data(from: url)

            if let http = response as? HTTPURLResponse,
               !(200...299).contains(http.statusCode) {
                if http.statusCode == 401 {
                    throw TMDBCoverError.missingAPIKey
                }
                throw TMDBCoverError.networkError(
                    NSError(domain: "TMDBCovers", code: http.statusCode,
                            userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]))
            }

            #if DEBUG
            if let pretty = try? JSONSerialization.jsonObject(with: data),
               let prettyData = try? JSONSerialization.data(
                   withJSONObject: pretty, options: .prettyPrinted),
               let prettyStr = String(data: prettyData, encoding: .utf8) {
                logger.debug("[TMDBFetcher] raw response:\n\(prettyStr, privacy: .public)")
            }
            #endif

            let decoded = try JSONDecoder().decode(_TMDBSearchResponse.self, from: data)
            return decoded.results ?? []

        } catch let error as TMDBCoverError {
            throw error
        } catch let error as DecodingError {
            throw TMDBCoverError.decodingError(error)
        } catch {
            throw TMDBCoverError.networkError(error)
        }
    }

    /// Builds a full TMDB CDN URL from a relative poster/backdrop path.
    nonisolated private func buildImageURL(
        from path: String?,
        base: String
    ) -> URL? {
        guard let path = path, !path.isEmpty else { return nil }
        if path.lowercased().hasPrefix("http") { return URL(string: path) }
        let normalised = path.hasPrefix("/") ? path : "/\(path)"
        return URL(string: base + normalised)
    }

    private func downloadImage(from url: URL) async throws -> UIImage {
        let key = url.absoluteString as NSString
        if let cached = imageCache.object(forKey: key) { return cached }

        do {
            let (data, _) = try await session.data(from: url)
            guard let image = UIImage(data: data) else {
                throw TMDBCoverError.imageDecode
            }
            imageCache.setObject(image, forKey: key, cost: data.count)
            return image
        } catch let error as TMDBCoverError {
            throw error
        } catch {
            throw TMDBCoverError.networkError(error)
        }
    }

    nonisolated private func posterURL(
        for result: TMDBCoverResult,
        hiRes: Bool
    ) -> URL? {
        guard let base = result.posterURL else { return nil }
        if !hiRes { return base }
        let hd = base.absoluteString.replacingOccurrences(of: "/w342/", with: "/w500/")
        return URL(string: hd)
    }
}

// ═══════════════════════════════════════════════════════════════════════════
// MARK: - Internal Decode Models  (private to this file)
// ═══════════════════════════════════════════════════════════════════════════

/// Raw decode model for one item in the TMDB search `results` array.
/// Handles both `/search/movie` (which returns `title` + `release_date`)
/// and `/search/tv` (which returns `name` + `first_air_date`).
private struct _TMDBRawResult: Decodable {
    let tmdbId:       Int
    let name:         String
    let year:         Int?
    let overview:     String?
    let posterPath:   String?
    let backdropPath: String?
    let voteAverage:  Double?

    private enum CodingKeys: String, CodingKey {
        case tmdbId       = "id"
        case title, name
        case releaseDate  = "release_date"
        case firstAirDate = "first_air_date"
        case overview
        case posterPath   = "poster_path"
        case backdropPath = "backdrop_path"
        case voteAverage  = "vote_average"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbId       = try c.decode(Int.self, forKey: .tmdbId)

        // Movie endpoint returns "title"; TV endpoint returns "name"
        name         = (try? c.decodeIfPresent(String.self, forKey: .title))
                       ?? (try? c.decodeIfPresent(String.self, forKey: .name))
                       ?? "Unknown"

        // Movie → "release_date" ; TV → "first_air_date"  (format: "2010-07-16")
        let dateStr  = (try? c.decodeIfPresent(String.self, forKey: .releaseDate))
                       ?? (try? c.decodeIfPresent(String.self, forKey: .firstAirDate))
        year         = Self.parseYear(from: dateStr)

        overview     = try? c.decodeIfPresent(String.self, forKey: .overview)
        posterPath   = try? c.decodeIfPresent(String.self, forKey: .posterPath)
        backdropPath = try? c.decodeIfPresent(String.self, forKey: .backdropPath)
        voteAverage  = try? c.decodeIfPresent(Double.self, forKey: .voteAverage)
    }

    private static func parseYear(from s: String?) -> Int? {
        guard let s, s.count >= 4, let y = Int(s.prefix(4)) else { return nil }
        return y
    }
}

private struct _TMDBSearchResponse: Decodable {
    let results: [_TMDBRawResult]?
}

// ═══════════════════════════════════════════════════════════════════════════
// MARK: - TMDB Design System  (local colour constants)
// ═══════════════════════════════════════════════════════════════════════════

/// Colour & metric constants used by the picker UI.
/// Replace with your app's design-system tokens if desired.
private enum TMDBDesign {

    static let bgPrimary   = _hex("#0D0D1A")
    static let bgCard      = _hex("#151524")
    static let accent      = _hex("#7B6FFF")
    static let textPrimary = _hex("#EAEAF0")
    static let textSecond  = _hex("#9898B0")
    static let textMuted   = _hex("#6B6B88")

    static let border      = _hex("#2A2A3A")
    static let darkFill    = _hex("#13131F")
    static let mutedIcon   = _hex("#2E2E4A")
    static let shimmerA    = _hex("#1A1A2E")
    static let shimmerB    = _hex("#22223A")
    static let badgeTV     = _hex("#F472B6")
    static let badgeFilm   = _hex("#7B6FFF")

    // Private helper to avoid clashing with your project's existing UIColor(hex:)
    private static func _hex(_ hex: String) -> UIColor {
        var hexSanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        hexSanitized = hexSanitized.replacingOccurrences(of: "#", with: "")
        var rgb: UInt64 = 0
        Scanner(string: hexSanitized).scanHexInt64(&rgb)
        return UIColor(
            red:   CGFloat((rgb & 0xFF0000) >> 16) / 255.0,
            green: CGFloat((rgb & 0x00FF00) >>  8) / 255.0,
            blue:  CGFloat((rgb & 0x0000FF) >>  0) / 255.0,
            alpha: 1.0
        )
    }
}

// ═══════════════════════════════════════════════════════════════════════════
// MARK: - TMDBCoverPickerViewController
// ═══════════════════════════════════════════════════════════════════════════

/// A full-screen / sheet view controller showing a 2-column grid of
/// movie / TV-show poster covers returned by TMDB.
///
/// Present this after the user types a film name.  The `completion`
/// closure fires with the chosen ``TMDBCoverResult`` (or `nil` if
/// the user skips without choosing).
final class TMDBCoverPickerViewController: UIViewController,
        UICollectionViewDataSource,
        UICollectionViewDelegateFlowLayout {

    // ── Aliases ───────────────────────────────────────────────────────────────

    /// Called when the user picks a cover (`result` is non-nil) or skips (`nil`).
    typealias Completion = @MainActor (TMDBCoverResult?) -> Void

    // ── Constants ─────────────────────────────────────────────────────────────

    private enum Layout {
        static let columns:     CGFloat = 2
        static let itemSpacing: CGFloat = 12
        static let lineSpacing: CGFloat = 16
        static let hPad:        CGFloat = 16
        static let posterRatio: CGFloat = 1.5
        static let labelArea:   CGFloat = 52
    }

    // ── State ─────────────────────────────────────────────────────────────────

    private var covers:     [TMDBCoverResult] = []
    private var images:     [Int: UIImage]     = [:]   // keyed on tmdbId
    private var fetcher:    TMDBCoversFetcher
    private let filmName:   String
    private let mediaType:  SubDLMediaType
    /// Release year for movies, or first-air year hint for TV — narrows TMDB results.
    private let year:       Int?
    /// "S03E07"-style tag extracted from the filename; shown in the sheet title for TV.
    private let episodeTag: String?
    private let completion: Completion
    private var fetchTask:  Task<Void, Never>?

    // ── UI ────────────────────────────────────────────────────────────────────

    // ── Manual search bar ─────────────────────────────────────────────────────

    /// Lets the user retype the query when the auto-fetched title is wrong.
    private lazy var searchBar: UISearchBar = {
        let sb                         = UISearchBar()
        sb.placeholder                 = "Search TMDB…"
        sb.text                        = filmName
        sb.searchBarStyle              = .minimal
        sb.tintColor                   = TMDBDesign.accent
        sb.barTintColor                = TMDBDesign.bgCard
        sb.backgroundColor             = .clear
        sb.searchTextField.textColor   = TMDBDesign.textPrimary
        sb.searchTextField.backgroundColor = TMDBDesign.bgCard
        sb.delegate                    = self
        sb.returnKeyType               = .search
        sb.translatesAutoresizingMaskIntoConstraints = false
        return sb
    }()

    /// Movie / TV toggle — lets user override the auto-detected media type.
    private lazy var typeSegment: UISegmentedControl = {
        let sc = UISegmentedControl(items: ["🎬 Movie", "📺 TV Show"])
        sc.selectedSegmentIndex    = mediaType == .tv ? 1 : 0
        sc.backgroundColor         = TMDBDesign.bgCard
        sc.selectedSegmentTintColor = TMDBDesign.accent
        sc.setTitleTextAttributes(
            [.foregroundColor: TMDBDesign.textPrimary,
             .font: UIFont.systemFont(ofSize: 12, weight: .semibold)],
            for: .selected)
        sc.setTitleTextAttributes(
            [.foregroundColor: TMDBDesign.textSecond,
             .font: UIFont.systemFont(ofSize: 12, weight: .medium)],
            for: .normal)
        sc.addTarget(self, action: #selector(typeChanged), for: .valueChanged)
        sc.translatesAutoresizingMaskIntoConstraints = false
        return sc
    }()

    /// Tracks the currently-active media type (may differ from the initial value
    /// after the user toggles the segment control).
    private var activeMediaType: SubDLMediaType

    /// Tracks the currently-active search query (may differ from `filmName`
    /// after the user edits the search bar).
    private var activeQuery: String

    private lazy var collectionView: UICollectionView = {
        let layout                      = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing  = Layout.itemSpacing
        layout.minimumLineSpacing       = Layout.lineSpacing
        layout.sectionInset             = UIEdgeInsets(
            top:    Layout.lineSpacing,
            left:   Layout.hPad,
            bottom: Layout.lineSpacing + 34,
            right:  Layout.hPad)
        let cv                          = UICollectionView(
            frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor              = TMDBDesign.bgPrimary
        cv.alwaysBounceVertical         = true
        cv.translatesAutoresizingMaskIntoConstraints = false
        cv.register(TMDBPosterCell.self,
                    forCellWithReuseIdentifier: TMDBPosterCell.reuseID)
        return cv
    }()

    private let spinner: UIActivityIndicatorView = {
        let s              = UIActivityIndicatorView(style: .large)
        s.color            = TMDBDesign.accent
        s.hidesWhenStopped = true
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }()

    private let statusLabel: UILabel = {
        let l           = UILabel()
        l.textColor     = TMDBDesign.textMuted
        l.font          = .systemFont(ofSize: 15)
        l.textAlignment = .center
        l.numberOfLines = 0
        l.isHidden      = true
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    // ── Init ──────────────────────────────────────────────────────────────────

    /// - Parameters:
    ///   - fetcher:    A configured ``TMDBCoversFetcher``.
    ///   - filmName:   Title string already entered by the user.
    ///   - mediaType:  Current `.movie` / `.tv` selection.
    ///   - year:       Release year (movie) or first-air year (TV) for narrowed TMDB search.
    ///   - episodeTag: "SxxExx" tag extracted from the filename (TV only); shown in title.
    ///   - completion: Called on the main actor with the user's choice.
    init(fetcher:    TMDBCoversFetcher,
         filmName:   String,
         mediaType:  SubDLMediaType,
         year:       Int? = nil,
         episodeTag: String? = nil,
         completion: @escaping Completion) {
        self.fetcher     = fetcher
        self.filmName    = filmName
        self.mediaType   = mediaType
        self.year        = year
        self.episodeTag  = episodeTag
        self.completion  = completion
        self.activeMediaType = mediaType
        self.activeQuery     = filmName
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // ── Lifecycle ─────────────────────────────────────────────────────────────

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TMDBDesign.bgPrimary

        // Build a context-rich sheet title:
        //  • Movie:   "Inception (2010)"
        //  • TV show: "Breaking Bad — S03E07"
        //  • Bare:    "«Title»"
        if let tag = episodeTag {
            // TV path — show the episode tag so the user knows what's being searched
            title = "\u{201C}\(filmName)\u{201D} — \(tag)"
        } else if let yr = year {
            title = "\u{201C}\(filmName)\u{201D} (\(yr))"
        } else {
            title = "\u{201C}\(filmName)\u{201D}"
        }

        // Navigation buttons
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "Skip",
            style: .plain,
            target: self,
            action: #selector(skipTapped))
        navigationItem.leftBarButtonItem?.tintColor = TMDBDesign.textSecond

        // API Key button (gear icon)
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "key.fill"),
            style: .plain,
            target: self,
            action: #selector(apiKeyTapped))
        navigationItem.rightBarButtonItem?.tintColor = TMDBDesign.accent

        // Layout subviews
        view.addSubview(searchBar)
        view.addSubview(typeSegment)
        view.addSubview(collectionView)
        view.addSubview(spinner)
        view.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            // Search bar pinned to top of safe area
            searchBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),

            // Movie / TV segment below search bar
            typeSegment.topAnchor.constraint(equalTo: searchBar.bottomAnchor, constant: 6),
            typeSegment.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            typeSegment.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            typeSegment.heightAnchor.constraint(equalToConstant: 32),

            // Collection view fills the rest
            collectionView.topAnchor.constraint(equalTo: typeSegment.bottomAnchor, constant: 8),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
        ])

        collectionView.dataSource = self
        collectionView.delegate   = self

        startFetch()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        fetchTask?.cancel()
    }

    // ── Fetch ─────────────────────────────────────────────────────────────────

    private func startFetch() {
        // When the user manually edited the query, don't pass the original year —
        // it belongs to the auto-detected title and will mislead TMDB for a new query.
        let isManualSearch = activeQuery.trimmingCharacters(in: .whitespaces)
                                        .lowercased() != filmName.lowercased()
        let searchYear: Int? = isManualSearch ? nil : year

        fetchTask?.cancel()
        spinner.startAnimating()
        statusLabel.isHidden = true

        fetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let results = try await self.fetcher
                    .fetchCovers(for: self.activeQuery,
                                 type: self.activeMediaType,
                                 year: searchYear)

                guard !Task.isCancelled else { return }

                self.covers = results
                self.collectionView.reloadData()
                self.spinner.stopAnimating()

                if results.isEmpty {
                    self.showStatus("No results for \u{201C}\(self.activeQuery)\u{201D}\nTry a different title or media type.")
                } else {
                    self.beginImagePrefetch(results)
                }

            } catch {
                guard !Task.isCancelled else { return }
                self.spinner.stopAnimating()
                self.showStatus(error.localizedDescription)
            }
        }
    }

    private func beginImagePrefetch(_ results: [TMDBCoverResult]) {
        for (index, result) in results.enumerated() {
            guard result.posterURL != nil else { continue }

            Task { @MainActor [weak self] in
                guard let self else { return }
                if let image = try? await self.fetcher.coverImage(for: result) {
                    self.images[result.tmdbId] = image
                    let ip = IndexPath(item: index, section: 0)
                    if self.collectionView.indexPathsForVisibleItems.contains(ip) {
                        UIView.performWithoutAnimation {
                            self.collectionView.reloadItems(at: [ip])
                        }
                    }
                }
            }
        }
    }

    private func showStatus(_ text: String) {
        statusLabel.text     = text
        statusLabel.isHidden = false
    }

    // ── Actions ───────────────────────────────────────────────────────────────

    @objc private func skipTapped() {
        // Capture completion before dismiss; the VC may be deallocated by the
        // time the dismiss animation finishes, making [weak self] resolve to nil.
        let completion = self.completion
        dismiss(animated: true) {
            Task { @MainActor in completion(nil) }
        }
    }

    /// Called when the user flips the Movie / TV segment.
    /// Re-runs the current search query against the newly selected endpoint.
    @objc private func typeChanged() {
        activeMediaType = typeSegment.selectedSegmentIndex == 1 ? .tv : .movie
        covers  = []
        images  = [:]
        collectionView.reloadData()
        startFetch()
    }

    // ── API Key Management ────────────────────────────────────────────────────

    @objc private func apiKeyTapped() {
        presentAPIKeyAlert()
    }

    /// Shows an alert allowing the user to enter or update their TMDB API key.
    /// On save the key is persisted via ``TMDBApiKey`` and the search
    /// restarts with a fresh fetcher.
    func presentAPIKeyAlert(currentKey: String? = nil) {
        let alert = UIAlertController(
            title: "TMDB API Key",
            message: "Enter your v3 API key from themoviedb.org/settings/api",
            preferredStyle: .alert)

        alert.addTextField { tf in
            tf.placeholder           = "Paste API key here…"
            tf.text                  = currentKey ?? TMDBApiKey.load()
            tf.autocapitalizationType = .none
            tf.autocorrectionType     = .no
            tf.spellCheckingType      = .no
            tf.clearButtonMode        = .whileEditing
        }

        let saveAction = UIAlertAction(title: "Save & Search", style: .default) { [weak self] _ in
            guard let self,
                  let text = alert.textFields?.first?.text?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return }

            TMDBApiKey.save(text)
            self.fetcher = TMDBCoversFetcher(apiKey: text)
            self.covers  = []
            self.images  = [:]
            self.collectionView.reloadData()
            self.startFetch()   // picks up activeQuery + activeMediaType automatically
        }

        let deleteAction = UIAlertAction(title: "Delete Key", style: .destructive) { [weak self] _ in
            TMDBApiKey.remove()
            self?.showStatus("API key removed. Tap 🔑 to add a new one.")
        }

        alert.addAction(saveAction)
        alert.addAction(deleteAction)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))

        present(alert, animated: true)
    }

    // ── UICollectionViewDataSource ────────────────────────────────────────────

    func collectionView(_ cv: UICollectionView,
                        numberOfItemsInSection section: Int) -> Int { covers.count }

    func collectionView(_ cv: UICollectionView,
                        cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(
            withReuseIdentifier: TMDBPosterCell.reuseID,
            for: indexPath) as! TMDBPosterCell
        let result = covers[indexPath.item]
        cell.configure(with: result, image: images[result.tmdbId])
        return cell
    }

    // ── UICollectionViewDelegateFlowLayout ────────────────────────────────────

    func collectionView(_ cv: UICollectionView,
                        layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let available = cv.bounds.width
            - Layout.hPad * 2
            - Layout.itemSpacing * (Layout.columns - 1)
        let w = floor(available / Layout.columns)
        let h = w * Layout.posterRatio + Layout.labelArea
        return CGSize(width: w, height: h)
    }

    // ── UICollectionViewDelegate ──────────────────────────────────────────────

    func collectionView(_ cv: UICollectionView,
                        didSelectItemAt indexPath: IndexPath) {
        let chosen     = covers[indexPath.item]
        // Capture completion before dismiss for the same reason as skipTapped:
        // the VC is deallocated during the sheet animation, so [weak self]
        // would silently resolve to nil and the caller would never be notified.
        let completion = self.completion
        dismiss(animated: true) {
            Task { @MainActor in completion(chosen) }
        }
    }
}

// ═══════════════════════════════════════════════════════════════════════════
// MARK: - TMDBCoverPickerViewController + UISearchBarDelegate
// ═══════════════════════════════════════════════════════════════════════════

extension TMDBCoverPickerViewController: UISearchBarDelegate {

    /// User tapped the Search / Return key — run a fresh fetch with the new query.
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        let query = searchBar.text?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !query.isEmpty else { return }
        searchBar.resignFirstResponder()
        activeQuery = query
        covers  = []
        images  = [:]
        collectionView.reloadData()
        startFetch()
    }

    /// Dismiss keyboard when the user taps outside the search bar.
    func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }
}

// ═══════════════════════════════════════════════════════════════════════════
// MARK: - TMDBPosterCell
// ═══════════════════════════════════════════════════════════════════════════

/// Two-zone collection cell: poster image on top, title + year + type badge below.
final class TMDBPosterCell: UICollectionViewCell {

    static let reuseID = "TMDBPosterCell"

    // ── Sub-views ─────────────────────────────────────────────────────────────

    private let posterIV: UIImageView = {
        let iv              = UIImageView()
        iv.contentMode      = .scaleAspectFill
        iv.clipsToBounds    = true
        iv.layer.cornerRadius = 10
        iv.layer.borderWidth  = 1
        iv.layer.borderColor  = TMDBDesign.border.cgColor
        iv.backgroundColor    = TMDBDesign.darkFill
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()

    private let placeholderIcon: UIImageView = {
        let iv          = UIImageView()
        iv.image        = UIImage(systemName: "film.stack",
                                  withConfiguration:
                                      UIImage.SymbolConfiguration(pointSize: 28, weight: .light))
        iv.tintColor    = TMDBDesign.mutedIcon
        iv.contentMode  = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()

    private let shimmerLayer: CAGradientLayer = {
        let g           = CAGradientLayer()
        g.colors        = [
            TMDBDesign.shimmerA.cgColor,
            TMDBDesign.shimmerB.cgColor,
            TMDBDesign.shimmerA.cgColor,
        ]
        g.locations     = [0, 0.5, 1]
        g.startPoint    = CGPoint(x: 0, y: 0.5)
        g.endPoint      = CGPoint(x: 1, y: 0.5)
        return g
    }()

    /// Accent ring that appears when the cell is selected.
    private let selectionRing: UIView = {
        let v                   = UIView()
        v.layer.cornerRadius    = 11
        v.layer.borderWidth     = 3
        v.layer.borderColor     = TMDBDesign.accent.cgColor
        v.backgroundColor       = .clear
        v.isHidden              = true
        v.translatesAutoresizingMaskIntoConstraints = false
        v.isUserInteractionEnabled = false
        return v
    }()

    private let typeBadge: UILabel = {
        let l               = UILabel()
        l.font              = .systemFont(ofSize: 9, weight: .bold)
        l.textColor         = .white
        l.textAlignment     = .center
        l.layer.cornerRadius = 4
        l.clipsToBounds     = true
        l.layer.masksToBounds = true
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let titleLabel: UILabel = {
        let l           = UILabel()
        l.font          = .systemFont(ofSize: 12, weight: .semibold)
        l.textColor     = TMDBDesign.textPrimary
        l.numberOfLines = 2
        l.textAlignment = .center
        l.lineBreakMode = .byTruncatingTail
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let yearLabel: UILabel = {
        let l           = UILabel()
        l.font          = .systemFont(ofSize: 11)
        l.textColor     = TMDBDesign.textMuted
        l.textAlignment = .center
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    // ── Init ──────────────────────────────────────────────────────────────────

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .clear

        contentView.addSubview(posterIV)
        posterIV.addSubview(placeholderIcon)
        contentView.addSubview(selectionRing)
        contentView.addSubview(typeBadge)
        contentView.addSubview(titleLabel)
        contentView.addSubview(yearLabel)

        NSLayoutConstraint.activate([
            posterIV.topAnchor.constraint(equalTo: contentView.topAnchor),
            posterIV.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            posterIV.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            posterIV.heightAnchor.constraint(equalTo: posterIV.widthAnchor, multiplier: 1.5),

            placeholderIcon.centerXAnchor.constraint(equalTo: posterIV.centerXAnchor),
            placeholderIcon.centerYAnchor.constraint(equalTo: posterIV.centerYAnchor),
            placeholderIcon.widthAnchor.constraint(equalToConstant: 40),
            placeholderIcon.heightAnchor.constraint(equalToConstant: 40),

            selectionRing.topAnchor.constraint(equalTo: posterIV.topAnchor),
            selectionRing.leadingAnchor.constraint(equalTo: posterIV.leadingAnchor),
            selectionRing.trailingAnchor.constraint(equalTo: posterIV.trailingAnchor),
            selectionRing.bottomAnchor.constraint(equalTo: posterIV.bottomAnchor),

            typeBadge.topAnchor.constraint(equalTo: posterIV.topAnchor, constant: 7),
            typeBadge.trailingAnchor.constraint(equalTo: posterIV.trailingAnchor, constant: -7),
            typeBadge.heightAnchor.constraint(equalToConstant: 17),
            typeBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),

            titleLabel.topAnchor.constraint(equalTo: posterIV.bottomAnchor, constant: 7),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),

            yearLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            yearLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            yearLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            yearLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -4),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        shimmerLayer.frame = posterIV.bounds
    }

    // ── Configuration ─────────────────────────────────────────────────────────

    func configure(with result: TMDBCoverResult, image: UIImage?) {
        titleLabel.text = result.name
        yearLabel.text  = result.year.map { "(\($0))" }

        let isTV                 = result.mediaType.lowercased() == "tv"
        typeBadge.text           = isTV ? "  TV  " : " FILM "
        typeBadge.backgroundColor = isTV
            ? TMDBDesign.badgeTV.withAlphaComponent(0.88)
            : TMDBDesign.badgeFilm.withAlphaComponent(0.88)

        if let img = image {
            if posterIV.image == nil {
                posterIV.alpha = 0
                posterIV.image = img
                UIView.animate(withDuration: 0.25) { self.posterIV.alpha = 1 }
            } else {
                posterIV.image = img
            }
            placeholderIcon.isHidden = true
            shimmerLayer.removeFromSuperlayer()
        } else {
            posterIV.image           = nil
            placeholderIcon.isHidden = false

            if result.posterURL != nil {
                if shimmerLayer.superlayer == nil {
                    posterIV.layer.addSublayer(shimmerLayer)
                    animateShimmer()
                }
            } else {
                shimmerLayer.removeFromSuperlayer()
            }
        }
    }

    override var isSelected: Bool {
        didSet {
            selectionRing.isHidden = !isSelected
            UIView.animate(withDuration: 0.15) {
                self.contentView.transform = self.isSelected
                    ? CGAffineTransform(scaleX: 0.96, y: 0.96)
                    : .identity
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        posterIV.image           = nil
        posterIV.alpha           = 1
        placeholderIcon.isHidden = false
        selectionRing.isHidden   = true
        contentView.transform    = .identity
        shimmerLayer.removeFromSuperlayer()
    }

    // ── Shimmer animation (while poster loads) ────────────────────────────────

    private func animateShimmer() {
        let anim            = CABasicAnimation(keyPath: "locations")
        anim.fromValue      = [-0.5, 0, 0.5]
        anim.toValue        = [0.5, 1, 1.5]
        anim.duration       = 1.4
        anim.repeatCount    = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        shimmerLayer.add(anim, forKey: "shimmer")
    }
}

// ═══════════════════════════════════════════════════════════════════════════
// MARK: - TMDBCoverSearch  (Static Entry-Point)
// ═══════════════════════════════════════════════════════════════════════════

/// Namespace containing the static method you call from your view
/// controller to kick off the cover-search flow.
///
/// **All cover logic lives in this file. Your ViewController only needs
/// one call-site.**
public enum TMDBCoverSearch {

    /// Present the cover-picker sheet from any `UIViewController`.
    ///
    /// The method:
    /// 1. Resolves the TMDB API key (explicit parameter → stored key → prompt).
    /// 2. Creates a ``TMDBCoversFetcher`` with the resolved key.
    /// 3. Wraps ``TMDBCoverPickerViewController`` in a navigation controller.
    /// 4. Presents it as a `.pageSheet` (`.large` detent).
    /// 5. Calls `completion` on the main thread when the user picks or skips.
    ///
    /// - Parameters:
    ///   - presenter:  The `UIViewController` that presents the sheet.
    ///   - apiKey:     Your TMDB v3 API key.  Pass `nil` to auto-load the
    ///                 key previously saved via ``TMDBApiKey/save(_:)``.
    ///                 If no stored key exists either, the picker will show
    ///                 an inline API-key entry alert.
    ///   - filmName:   Title already entered by the user.
    ///   - mediaType:  Current media-type toggle state.
    ///   - year:       Release year (movies) or first-air year (TV) extracted
    ///                 from the filename.  Passed as `year` / `first_air_date_year`
    ///                 to the TMDB search endpoint to narrow results.
    ///   - episodeTag: "SxxExx" tag (TV only) shown in the picker sheet title
    ///                 so the user knows which episode context is active.
    ///   - session:    Custom `URLSession` (defaults to `.shared`).
    ///   - completion: Fired with the chosen ``TMDBCoverResult`` or `nil`.
    @MainActor
    public static func present(
        from presenter: UIViewController,
        apiKey:         String? = nil,
        filmName:       String,
        mediaType:      SubDLMediaType,
        year:           Int?    = nil,
        episodeTag:     String? = nil,
        session:        URLSession = .shared,
        completion:     @escaping @MainActor (TMDBCoverResult?) -> Void
    ) {
        let trimmed = filmName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            completion(nil)
            return
        }

        // Resolve API key: explicit → stored → empty (picker will prompt)
        let resolvedKey = apiKey
            ?? TMDBApiKey.load()
            ?? ""

        let fetcher = TMDBCoversFetcher(apiKey: resolvedKey, session: session)

        let picker = TMDBCoverPickerViewController(
            fetcher:    fetcher,
            filmName:   trimmed,
            mediaType:  mediaType,
            year:       year,
            episodeTag: episodeTag,
            completion: completion)

        let nav = _buildNavController(for: picker)

        // If no API key is available at all, immediately show the key-entry
        // alert so the user can provide one before the doomed search fires.
        if resolvedKey.isEmpty {
            picker.presentAPIKeyAlert()
        }

        presenter.present(nav, animated: true)
    }

    // ── Private builder ───────────────────────────────────────────────────────

    @MainActor
    private static func _buildNavController(
        for vc: UIViewController
    ) -> UINavigationController {

        let nav = UINavigationController(rootViewController: vc)

        let appearance                        = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor            = TMDBDesign.bgCard
        appearance.titleTextAttributes        = [.foregroundColor: TMDBDesign.textPrimary]
        appearance.largeTitleTextAttributes   = [.foregroundColor: TMDBDesign.textPrimary]
        nav.navigationBar.standardAppearance  = appearance
        nav.navigationBar.scrollEdgeAppearance = appearance
        nav.navigationBar.tintColor           = TMDBDesign.accent

        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents                = [.large()]
            sheet.prefersGrabberVisible  = true
            sheet.preferredCornerRadius  = 20
        }
        return nav
    }
}
