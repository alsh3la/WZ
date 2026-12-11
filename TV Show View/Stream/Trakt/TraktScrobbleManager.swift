import Foundation
import Observation

/// Watches PlaybackEngine and scrobbles to Trakt: start on play, pause on pause, stop when the episode
/// ends, changes or the player closes. Trakt itself decides "watched" (>= 80% on stop), so this never
/// writes history directly. Titles without an IMDb id are skipped (no title matching).
@MainActor
@Observable
final class TraktScrobbleManager {
    static let shared = TraktScrobbleManager()

    /// Short human-readable state for the settings screen; nil when idle.
    private(set) var statusText: String?

    private enum Target: Equatable {
        case movie(imdb: String)
        case episode(imdb: String, season: Int, number: Int)

        var imdb: String {
            switch self {
            case .movie(let imdb), .episode(let imdb, _, _): return imdb
            }
        }
    }

    private struct Session {
        let episodeID: String
        let target: Target
        let label: String
        var lastProgress: Double
        var didStart = false
        var isWatching = false
    }

    private let auth: TraktAuthManager
    private let prefs: TraktPreferences
    private let sync: TraktSyncManager
    private let hubProvider: @MainActor () -> StreamingHub
    private let resolver = TraktMediaResolver()

    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var trackerTask: Task<Void, Never>?
    @ObservationIgnored private var sendQueue: Task<Void, Never>?

    private var hub: StreamingHub { hubProvider() }

    init(auth: TraktAuthManager = .shared,
         prefs: TraktPreferences = .shared,
         sync: TraktSyncManager = .shared,
         hub: @escaping @MainActor () -> StreamingHub = { StreamingHub.shared }) {
        self.auth = auth
        self.prefs = prefs
        self.sync = sync
        self.hubProvider = hub
    }

    func start() {
        guard !started else { return }
        started = true
        observeEngine()
    }

    // MARK: Observation

    private func observeEngine() {
        let engine = hub.engine
        withObservationTracking {
            _ = engine.state
            _ = engine.episode?.id
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.engineChanged()
                self?.observeEngine()
            }
        }
    }

    private func engineChanged() {
        let engine = hub.engine

        // Episode changed (or the player closed): the old session ends with its last tracked progress.
        if let current = session, current.episodeID != engine.episode?.id {
            endSession(finalProgress: current.lastProgress)
        }
        guard prefs.autoScrobble, auth.isConnected, let episode = engine.episode else { return }
        // A video opened from the Library tab is a file, not a title: never scrobbled.
        guard LocalMediaPlayback.fileURL(episodeID: episode.id) == nil else { return }

        switch engine.state {
        case .playing:
            beginPlayback(episode)
        case .paused:
            pausePlayback()
        case .idle, .failed:
            if let current = session { endSession(finalProgress: current.lastProgress) }
        case .resolving, .starting, .reconnecting, .waitingForNetwork:
            break   // transient (start-up, reconnect or no network); keep the session as is
        }
    }

    // MARK: Session flow

    private func beginPlayback(_ episode: Episode) {
        if session == nil {
            guard let target = makeTarget(for: episode) else {
                statusText = "Can't match this title to Trakt"
                return
            }
            let label: String
            switch target {
            case .movie: label = hub.playingTitle
            case .episode(_, let season, let number): label = "\(hub.playingTitle) S\(season)E\(number)"
            }
            session = Session(episodeID: episode.id, target: target, label: label, lastProgress: currentProgress())
            startTracker()
        }
        guard session?.isWatching == false else { return }

        // Wait briefly so quick skips don't each hit the API, and for VLC to report the length.
        startTask?.cancel()
        startTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            for _ in 0..<10 {
                guard let self, !Task.isCancelled else { return }
                if self.hub.engine.duration > 0 { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard let self, !Task.isCancelled else { return }
            let engine = self.hub.engine
            guard engine.state == .playing, engine.episode?.id == episode.id, engine.duration > 0,
                  let current = self.session, !current.isWatching else { return }
            self.session?.isWatching = true
            self.session?.didStart = true
            self.statusText = "Scrobbling \(current.label)"
            self.enqueue(.start, progress: self.currentProgress(), target: current.target)
        }
    }

    private func pausePlayback() {
        startTask?.cancel()
        guard let current = session, current.isWatching else { return }
        session?.isWatching = false
        statusText = "Paused \(current.label)"
        enqueue(.pause, progress: currentProgress(), target: current.target)
    }

    private func endSession(finalProgress: Double) {
        startTask?.cancel()
        trackerTask?.cancel()
        trackerTask = nil
        guard let current = session else { return }
        session = nil
        statusText = nil
        guard current.didStart else { return }   // never reported a start: nothing to close
        enqueue(.stop, progress: finalProgress, target: current.target)
    }

    /// Keeps the last known progress, because by the time an episode change is observed the engine
    /// has already reset its position.
    private func startTracker() {
        trackerTask?.cancel()
        trackerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let current = self.session else { return }
                let engine = self.hub.engine
                if engine.episode?.id == current.episodeID, engine.duration > 0 {
                    self.session?.lastProgress = Self.percent(engine.position, of: engine.duration)
                }
            }
        }
    }

    private func currentProgress() -> Double {
        let engine = hub.engine
        guard engine.duration > 0 else { return 0 }
        return Self.percent(engine.position, of: engine.duration)
    }

    private static func percent(_ position: TimeInterval, of duration: TimeInterval) -> Double {
        min(max(position / duration * 100, 0), 100)
    }

    private func makeTarget(for episode: Episode) -> Target? {
        if episode.type.lowercased() == "movie" {
            return resolver.imdbID(itemID: episode.mediaID, title: hub.playingTitle, isSeries: false)
                .map { .movie(imdb: $0) }
        }
        guard episode.id != episode.mediaID,
              let imdb = resolver.imdbID(itemID: episode.mediaID, title: hub.playingTitle, isSeries: true) else { return nil }
        return .episode(imdb: imdb, season: episode.season, number: episode.number)
    }

    // MARK: Sending (serialized so start/pause/stop always arrive in order)

    private func enqueue(_ action: TraktScrobbleAction, progress: Double, target: Target) {
        let previous = sendQueue
        sendQueue = Task { [weak self] in
            await previous?.value
            await self?.send(action, progress: progress, target: target)
        }
    }

    private func send(_ action: TraktScrobbleAction, progress: Double, target: Target) async {
        let clamped = min(max(progress, 0), 100)
        let ids = TraktIDs(imdb: target.imdb)
        let body: TraktScrobbleBody
        switch target {
        case .movie:
            body = TraktScrobbleBody(movie: TraktScrobbleBody.MovieRef(ids: ids), progress: clamped)
        case .episode(_, let season, let number):
            body = TraktScrobbleBody(show: TraktScrobbleBody.ShowRef(ids: ids),
                                     episode: TraktScrobbleBody.EpisodeRef(season: season, number: number),
                                     progress: clamped)
        }

        do {
            let response = try await auth.api.scrobble(action, body: body)
            if action == .stop, response.action == "scrobble" || clamped >= 80 {
                noteWatched(target)
            }
        } catch TraktError.http(let status) where status == 409 {
            // Already scrobbled within the last hour: Trakt has it.
            if action == .stop && clamped >= 80 { noteWatched(target) }
        } catch TraktError.http(let status) where status == 404 || status == 422 {
            statusText = "Trakt couldn't match this title"
        } catch {
            if session != nil { statusText = "Scrobble failed: \(error.localizedDescription)" }
        }
    }

    private func noteWatched(_ target: Target) {
        switch target {
        case .movie(let imdb):
            sync.noteWatched(imdb: imdb, season: nil, number: nil)
        case .episode(let imdb, let season, let number):
            sync.noteWatched(imdb: imdb, season: season, number: number)
        }
    }
}
