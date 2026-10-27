//
//  StreamingHub.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  StreamingHub.swift
//  Shared state for the streaming screens: the client, the one PlaybackEngine,
//  player presentation and a progress tick so rows refresh after playback.
//

import SwiftUI
import UIKit

@MainActor
@Observable
final class StreamingHub {
    /// One hub for the app: a view re-initialising must not build a new AVPlayer / audio session.
    static let shared = StreamingHub()

    let client = QrmziClient.shared
    let engine: PlaybackEngine
    /// Recently watched titles, shown as the Continue Watching rail.
    let history = ContinueStore()
    /// Favorite TV shows and movies, shown in My Private Library.
    let favorites = FavoritesStore()
    /// Custom collections the user builds from their favorites (My Library).
    let collections = CollectionsStore()
    /// Custom posters (TMDB pick or image link), keyed by CatalogItem.id.
    let posters = PosterOverrideStore()
    /// Custom backdrops (TMDB pick or image link), keyed by CatalogItem.id. Used by the title page and the player.
    let backdrops = BackdropOverrideStore()
    /// Title whose poster picker is open (the sheet lives in StreamingRootView).
    var posterEditing: CatalogItem?

    var showPlayer = false
    private(set) var playingTitle = ""
    /// Backdrop the player shows while the stream loads (TMDB fanart, else the add-on's background).
    private(set) var playingBackdrop: URL?
    /// Bumped when the player closes so episode rows re-read watch progress.
    private(set) var progressVersion = 0
    /// Bumped when the add-on list changed so Discover reloads.
    var catalogVersion = 0

    @ObservationIgnored private var playingDetail: MediaDetail?

    private init() {
        PlaybackEngine.configureAudioSession()
        engine = PlaybackEngine(client: QrmziClient.shared)
        PluginHost.tmdbKeyProvider = { TMDBStore.shared.apiKey }

        // Re-check add-on manifests whenever the app comes back to the foreground
        // (the client only does it if the last refresh is over 6 hours old).
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.autoRefreshAddons() }
        }
    }

    /// Quietly refreshes add-on manifests when they are stale; Discover reloads only if a version changed.
    func autoRefreshAddons() async {
        let updated = await client.refreshAddonsIfStale()
        if !updated.isEmpty { catalogVersion += 1 }
    }

    func play(_ episode: Episode, in detail: MediaDetail) {
        playingTitle = detail.name
        playingDetail = detail
        engine.titleHint = detail.name   // lets the engine find the show's IMDb id (SkipDB)
        beginBackdrop(for: detail)
        history.touch(Self.itemKey(for: detail))   // last played goes first, immediately
        engine.play(episode, queue: detail.episodes)
        OrientationController.lockLandscape()   // landscape from the first frame of the boot screen
        showPlayer = true
    }

    // MARK: Player backdrop

    private static func isSeries(_ detail: MediaDetail) -> Bool { detail.type.lowercased() != "movie" }

    /// Called when a title page finishes loading, so the TMDB lookup and image are ready before Play is tapped.
    func prefetchBackdrop(for detail: MediaDetail) {
        let tmdb = TMDBStore.shared
        if let custom = backdrops.url(for: Self.itemKey(for: detail)) {
            Task { _ = await PosterLoader.load(custom.absoluteString) }
            return
        }
        guard tmdb.hasKey else { return }
        let imdb = OMDBStore.parseIMDbID(detail.itemID)
        let series = Self.isSeries(detail)
        Task {
            if let url = await tmdb.backdrop(showKey: detail.itemID, title: detail.name, imdbID: imdb, isSeries: series) {
                _ = await PosterLoader.load(url.absoluteString)
            }
        }
    }

    /// Sets the player's backdrop right away when it is known; otherwise resolves it in the background.
    /// Without a TMDB key the add-on's own background is used.
    private func beginBackdrop(for detail: MediaDetail) {
        let tmdb = TMDBStore.shared
        let fallback = detail.background ?? detail.poster
        if let custom = backdrops.url(for: Self.itemKey(for: detail)) {   // the user's own pick wins
            playingBackdrop = custom
            return
        }
        guard tmdb.hasKey else { playingBackdrop = fallback; return }
        let imdb = OMDBStore.parseIMDbID(detail.itemID)
        let series = Self.isSeries(detail)
        playingBackdrop = tmdb.cachedBackdrop(showKey: detail.itemID, imdbID: imdb, isSeries: series)
        guard playingBackdrop == nil else { return }
        let id = detail.id
        Task { [weak self] in
            let found = await tmdb.backdrop(showKey: detail.itemID, title: detail.name, imdbID: imdb, isSeries: series)
            guard let self, self.playingDetail?.id == id else { return }
            self.playingBackdrop = found ?? fallback
        }
    }

    func closePlayer() {
        OrientationController.restore()
        recordHistory()   // must run before stop(), which clears engine.episode
        engine.stop()
        showPlayer = false
        progressVersion += 1
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    /// Called after watch progress was edited by hand (mark watched / unwatched).
    func progressChanged() {
        progressVersion += 1
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    /// Called after Drive sync merged data in, so rails and rows refresh.
    func didSync(addons: Bool) {
        progressVersion += 1
        if addons { catalogVersion += 1 }
    }

    /// Latest partly-watched episode (resume), else the first unwatched one, else the first.
    func target(for detail: MediaDetail) -> (episode: Episode, resuming: Bool) {
        let store = engine.progress
        let started = detail.episodes.compactMap { ep -> (Episode, Date)? in
            guard let e = store.entry(for: ep.id), !e.watched, e.position >= 10 else { return nil }
            return (ep, e.updated)
        }
        if let latest = started.max(by: { $0.1 < $1.1 }) { return (latest.0, true) }
        if let next = detail.episodes.first(where: { !store.isWatched($0.id) }) { return (next, false) }
        return (detail.episodes[0], false)
    }

    // MARK: Continue Watching

    private static func itemKey(for detail: MediaDetail) -> String {
        CatalogItem(itemID: detail.itemID, type: detail.type, name: detail.name,
                    poster: detail.poster, addonID: detail.addonID, addonName: "").id
    }

    /// Resume the partly-watched episode, or point at the next one when this one is finished.
    private func recordHistory() {
        guard let detail = playingDetail, let ep = engine.episode else { return }
        // Make sure the latest position is on disk before reading it back.
        engine.progress.save(id: ep.id, position: engine.position, duration: engine.duration)
        let entry = engine.progress.entry(for: ep.id)
        let finished = entry?.watched ?? false

        let itemKey = Self.itemKey(for: detail)

        var target = ep
        var upNext = false
        if finished {
            guard let next = engine.nextEpisode else {   // fully watched: drop it from the rail
                history.remove(itemKey)
                return
            }
            target = next
            upNext = true
        } else if (entry?.position ?? 0) < 10 {
            history.touch(itemKey)   // barely started: no new entry, but it still counts as last played
            return
        }

        history.record(ContinueEntry(
            id: itemKey,
            itemID: detail.itemID,
            type: detail.type,
            name: detail.name,
            poster: detail.poster,
            thumbnail: target.thumbnail ?? detail.background,   // nil falls back to the first letter
            addonID: detail.addonID,
            addonName: "",
            episodeID: target.id,
            season: target.season,
            number: target.number,
            single: detail.episodes.count == 1,
            upNext: upNext,
            updated: Date()
        ))
    }
}
