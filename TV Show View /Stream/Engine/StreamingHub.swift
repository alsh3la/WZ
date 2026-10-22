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
    /// Title whose poster picker is open (the sheet lives in StreamingRootView).
    var posterEditing: CatalogItem?

    var showPlayer = false
    private(set) var playingTitle = ""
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
        history.touch(Self.itemKey(for: detail))   // last played goes first, immediately
        engine.play(episode, queue: detail.episodes)
        showPlayer = true
    }

    func closePlayer() {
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
