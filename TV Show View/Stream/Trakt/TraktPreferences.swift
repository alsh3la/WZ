import Foundation

// MARK: - Preferences

@MainActor
final class TraktPreferences: ObservableObject {
    static let shared = TraktPreferences()

    private enum Keys {
        static let syncHistory = "trakt.pref.syncHistory"
        static let syncWatchlist = "trakt.pref.syncWatchlist"
        static let syncProgress = "trakt.pref.syncProgress"
        static let autoScrobble = "trakt.pref.autoScrobble"
        static let lastSync = "trakt.pref.lastSync"
    }

    private let defaults: UserDefaults

    @Published var syncHistory: Bool { didSet { defaults.set(syncHistory, forKey: Keys.syncHistory) } }
    @Published var syncWatchlist: Bool { didSet { defaults.set(syncWatchlist, forKey: Keys.syncWatchlist) } }
    @Published var syncProgress: Bool { didSet { defaults.set(syncProgress, forKey: Keys.syncProgress) } }
    @Published var autoScrobble: Bool { didSet { defaults.set(autoScrobble, forKey: Keys.autoScrobble) } }
    @Published var lastSyncDate: Date? { didSet { defaults.set(lastSyncDate, forKey: Keys.lastSync) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let store = defaults
        func flag(_ key: String) -> Bool { store.object(forKey: key) as? Bool ?? true }
        syncHistory = flag(Keys.syncHistory)
        syncWatchlist = flag(Keys.syncWatchlist)
        syncProgress = flag(Keys.syncProgress)
        autoScrobble = flag(Keys.autoScrobble)
        lastSyncDate = store.object(forKey: Keys.lastSync) as? Date
    }
}

// MARK: - ID resolution

/// Maps Grim media to an IMDb id. Never matches by title: the title is only passed to
/// TVMaze's existing lookup (the same chain PlaybackEngine uses for SkipDB).
/// Order: the user's pinned IMDb id, the add-on's own id, then TVMaze (series only).
@MainActor
struct TraktMediaResolver {
    func imdbID(itemID: String, title: String, isSeries: Bool) -> String? {
        if let pinned = TMDBStore.shared.imdbOverride(for: itemID) { return pinned }
        if let own = OMDBStore.parseIMDbID(itemID) { return own }
        guard isSeries else { return nil }
        let tvmaze = TVMazeStore.shared
        return tvmaze.show(for: tvmaze.query(showKey: itemID, title: title))?.imdbID
    }

    static func isIMDbID(_ text: String) -> Bool {
        text.count > 2 && text.hasPrefix("tt") && text.dropFirst(2).allSatisfy(\.isNumber)
    }

    /// "tt0944947:1:2" -> (tt0944947, 1, 2). Only the standard Stremio episode id shape.
    static func parseEpisodeID(_ id: String) -> (imdb: String, season: Int, number: Int)? {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, isIMDbID(String(parts[0])),
              let season = Int(parts[1]), let number = Int(parts[2]) else { return nil }
        return (String(parts[0]), season, number)
    }
}
