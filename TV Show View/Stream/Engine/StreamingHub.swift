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

/// Setting: do add-ons that serve the same IMDb id pool their streams? On = yes (old behavior).
enum AddonMixing {
    static let key = "qrmzi.addons.mixStreams"
    static var isOn: Bool { (UserDefaults.standard.object(forKey: key) as? Bool) ?? true }
}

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
    /// Beta "Linked Source": a title that borrows streams from the same show in another add-on.
    let links = LinkedSourceStore()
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
    /// Detail of linked titles, so each episode doesn't reload it (the client caches too).
    @ObservationIgnored private var linkedDetails: [String: MediaDetail] = [:]

    private init() {
        PlaybackEngine.configureAudioSession()
        engine = PlaybackEngine(client: QrmziClient.shared)
        // API Manager's TMDB key (thread-safe snapshot; no main-actor hop, never logged).
        PluginHost.tmdbKeyProvider = { APIKeySnapshot.secret(.tmdb)?.reveal() ?? "" }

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

    /// `startAt` overrides the saved resume position (e.g. a moment picked by scrubbing a Library card).
    func play(_ episode: Episode, in detail: MediaDetail, startAt: TimeInterval? = nil) {
        playingTitle = detail.name
        playingDetail = detail
        engine.titleHint = detail.name   // lets the engine find the show's IMDb id (SkipDB)
        // Linked Source: the engine also asks the linked title's add-on for this episode's streams.
        if links.has(Self.itemKey(for: detail)) {
            engine.linkedEpisode = { [weak self] (ep: Episode) async -> Episode? in
                await self?.linkedEpisode(for: ep, in: detail)
            }
        } else {
            engine.linkedEpisode = nil
        }
        engine.ownAddonID = AddonMixing.isOn ? nil : detail.addonID
        engine.linkedAddonID = links.link(for: Self.itemKey(for: detail))?.addonID
        beginBackdrop(for: detail)
        // Library files have no add-on page to return to, so they stay out of Continue Watching.
        if detail.addonID != LocalMediaPlayback.scope {
            history.touch(Self.itemKey(for: detail))   // last played goes first, immediately
        }
        engine.play(episode, queue: detail.episodes.filter { !$0.isFiller }, startAt: startAt, scope: detail.addonID)   // added rows never auto-play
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
        // Library file: no TMDB lookup (the "title" is just a file name).
        guard detail.addonID != LocalMediaPlayback.scope else { playingBackdrop = nil; return }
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

    // MARK: Linked Source

    /// Removes the link and drops everything cached from the linked title, so nothing of it lingers.
    func unlinkSource(_ id: String) {
        links.clear(id)
        linkedDetails.removeAll()
        engine.linkedEpisode = nil
    }

    /// The same episode of the linked title, or nil (no link, not loadable, or no match).
    func linkedEpisode(for ep: Episode, in detail: MediaDetail) async -> Episode? {
        guard let link = links.link(for: Self.itemKey(for: detail)) else { return nil }
        let target = link.catalogItem
        let other: MediaDetail
        if let cached = linkedDetails[target.id] {
            other = cached
        } else {
            guard let loaded = try? await client.detail(for: target) else { return nil }
            linkedDetails[target.id] = loaded
            other = loaded
        }
        // The linked title may have its own Season Layout (saved when it was opened): use its numbers too.
        return Self.matchLinked(ep, in: detail, with: SeasonLayoutStore.shared.apply(to: other))
    }

    /// Finds the episode of the linked title that is the same as `ep`. Tried in this order, first answer wins:
    ///
    /// 1. **Same season layout** (both titles have the same episodes per season, e.g. after Season Layout / Auto Layout):
    ///    match by season + episode number. Exact, and independent of how either add-on orders its list.
    /// 2. **Numbers or names in the titles**: "الحفرة 4 – الحلقة 1" carries two numbers, so it is found even when the
    ///    other add-on lists the seasons in another order. Only a single, unambiguous hit counts. A title with only
    ///    one number ("Episode 5") is not used: it may be per-season in one add-on and absolute in the other.
    /// 3. **Position** among regular episodes (specials / added rows don't count), the linked list assumed to END where
    ///    the show ends. With Ignore Missing Episodes the show is the whole saved layout, and the episode's place in
    ///    it comes from its layout season + number (this title's list is only the tail).
    static func matchLinked(_ ep: Episode, in detail: MediaDetail, with other: MediaDetail) -> Episode? {
        guard ep.season != 0, !ep.isFiller else { return nil }
        let mine = detail.episodes.filter { !$0.isFiller && $0.season != 0 }
        let theirs = other.episodes.filter { !$0.isFiller && $0.season != 0 }
        guard !theirs.isEmpty else { return nil }
        if mine.count <= 1 { return theirs.count == 1 ? theirs[0] : nil }   // movie <-> movie
        guard let i = mine.firstIndex(where: { $0.id == ep.id }) else { return nil }

        // 1. Same shape: season + number.
        if seasonShape(mine) == seasonShape(theirs),
           let hit = theirs.first(where: { $0.season == ep.season && $0.number == ep.number }) {
            return hit
        }

        // 2. Titles.
        if let hit = matchByTitle(ep, among: theirs) { return hit }

        // 3. Position.
        // Upcoming rows (TVMaze, not aired yet) are not in `mine`, but the other add-on may already list them.
        // The end of the show is therefore the aired episodes PLUS the scheduled ones.
        let upcoming = detail.episodes.filter { $0.isUpcoming }.count
        var position = i                  // 0-based place of this episode in the whole show
        var total = mine.count + upcoming // length of the whole show as known
        let layout = SeasonLayoutStore.shared
        if layout.ignoresMissing(detail.id), let sizes = layout.savedSizes(for: detail.id) {
            let full = sizes.filter { $0 > 0 }
            let before = full.prefix(max(ep.season - 1, 0)).reduce(0, +)
            position = before + ep.number - 1
            total = max(full.reduce(0, +), mine.count + upcoming)
        }
        let j = position - max(total - theirs.count, 0)
        return theirs.indices.contains(j) ? theirs[j] : nil
    }

    /// Episodes per season, e.g. [1: 39, 2: 34].
    private static func seasonShape(_ list: [Episode]) -> [Int: Int] {
        list.reduce(into: [:]) { $0[$1.season, default: 0] += 1 }
    }

    /// Every number written in a title, Arabic-Indic digits included: "الحفرة ٤ – الحلقة 1" -> [4, 1].
    private static func numberTokens(_ title: String) -> [Int] {
        var out: [Int] = []
        var run = ""
        for ch in title {
            if ch.isNumber, let d = ch.wholeNumberValue, (0...9).contains(d) {
                run += String(d)
            } else if !run.isEmpty {
                out.append(Int(run.prefix(9)) ?? 0)
                run = ""
            }
        }
        if !run.isEmpty { out.append(Int(run.prefix(9)) ?? 0) }
        return out
    }

    private static func foldedName(_ s: String) -> String {
        let f = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(f.filter { $0.isLetter }).lowercased()
    }

    /// Unambiguous title match: the same two-or-more numbers, or the same digit-free name (4+ letters).
    private static func matchByTitle(_ ep: Episode, among theirs: [Episode]) -> Episode? {
        let tokens = numberTokens(ep.title)
        if tokens.count >= 2 {
            let hits = theirs.filter { numberTokens($0.title) == tokens }
            if hits.count == 1 { return hits[0] }
            return nil   // none, or several: don't guess by name
        }
        if tokens.count == 1 {
            // One number that differs from the layout number = an absolute episode number ("الحلقة 70" at S3 · E7).
            // Per-season titles ("Episode 5" at E5) stay ambiguous and fall through to position.
            let n = tokens[0]
            guard n > 0, n != ep.number else { return nil }
            let hits = theirs.filter { numberTokens($0.title) == tokens }
            return hits.count == 1 ? hits[0] : nil
        }
        if tokens.isEmpty {
            let name = foldedName(ep.title)
            guard name.count >= 4 else { return nil }
            let hits = theirs.filter { numberTokens($0.title).isEmpty && foldedName($0.title) == name }
            if hits.count == 1 { return hits[0] }
        }
        return nil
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

    /// Rows and rails re-read progress; nothing new to upload.
    func progressVersionChanged() { progressVersion += 1 }

    /// Called after Drive sync merged data in, so rails and rows refresh.
    func didSync(addons: Bool) {
        progressVersion += 1
        if addons { catalogVersion += 1 }
    }

    /// Latest partly-watched episode (resume), else the first unwatched one, else the first.
    func target(for detail: MediaDetail) -> (episode: Episode, resuming: Bool) {
        let store = engine.progress
        // Episodes added by Season Layout > Fill Missing are never picked automatically.
        let real = detail.episodes.filter { !$0.isFiller }
        let list = real.isEmpty ? detail.episodes : real
        let started = list.compactMap { ep -> (Episode, Date)? in
            guard let e = store.entry(for: ProgressStore.key(detail.addonID, ep.id)), e.canResume else { return nil }
            return (ep, e.updated)
        }
        if let latest = started.max(by: { $0.1 < $1.1 }) { return (latest.0, true) }
        if let next = list.first(where: { !store.isWatched(ProgressStore.key(detail.addonID, $0.id)) }) { return (next, false) }
        return (list[0], false)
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
        engine.progress.save(id: ProgressStore.key(detail.addonID, ep.id), position: engine.position, duration: engine.duration)
        let entry = engine.progress.entry(for: ProgressStore.key(detail.addonID, ep.id))
        let finished = (entry?.watched ?? false) && entry?.rewatching != true   // half-way through a rewatch isn't finished
        // Library file: progress is saved above (resume works), but no Continue Watching tile.
        guard detail.addonID != LocalMediaPlayback.scope else { return }

        let itemKey = Self.itemKey(for: detail)

        var target = ep
        var upNext = false
        if finished {
            guard let next = engine.nextEpisode else {   // fully watched: drop it from the rail
                history.removeTitle(detail.itemID, type: detail.type)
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

// MARK: - Continue Watching: one card per show

extension StreamingHub {
    /// Changes when the rail's titles or episodes do; Discover re-runs the matching then.
    var continueSignature: String {
        history.entries.map { "\($0.id)#\($0.season)x\($0.number)" }.joined(separator: ",")
    }

    /// The same show can sit in the rail twice: under an IMDb id ("The Shadow Team") and under an add-on's own id
    /// with an Arabic title ("مسلسل المنظمة"). Finds those pairs and folds them into one card.
    ///
    /// Certain on their own: an IMDb id pinned by the user, or a Linked Source between the two.
    /// A title lookup alone can hit the wrong show, so it only counts when both cards are also on the same episode.
    func matchContinueWatching() async {
        for entry in history.entries where !entry.hasOwnIMDb && entry.imdb == nil && entry.type.lowercased() != "movie" {
            if let sure = TMDBStore.shared.imdbOverride(for: entry.itemID) ?? linkedIMDb(entry) {
                history.confirm(itemID: entry.itemID, isShow: sure)
                continue
            }
            let twins = history.entries.filter {
                $0.hasOwnIMDb && $0.type.lowercased() != "movie" && $0.season == entry.season && $0.number == entry.number
            }
            for twin in twins {
                guard let imdb = OMDBStore.parseIMDbID(twin.itemID) else { continue }
                if await isSameShow(entry, as: imdb) {
                    history.confirm(itemID: entry.itemID, isShow: imdb)
                    break
                }
                if Task.isCancelled { return }
            }
        }
    }

    /// IMDb id of the title this one is joined to with Linked Source, whichever side the link was made from.
    private func linkedIMDb(_ entry: ContinueEntry) -> String? {
        if let target = links.link(for: entry.id), let imdb = OMDBStore.parseIMDbID(target.itemID) { return imdb }
        for r in links.snapshot() where !r.removed && r.itemID == entry.itemID && r.addonID == entry.addonID {
            if let own = r.id.split(separator: "|").last, let imdb = OMDBStore.parseIMDbID(String(own)) { return imdb }
        }
        return nil
    }

    private func isSameShow(_ entry: ContinueEntry, as imdb: String) async -> Bool {
        if await TMDBStore.shared.search(Self.bareTitle(entry.name), finds: imdb) == true { return true }
        let tvmaze = TVMazeStore.shared
        let q = tvmaze.query(showKey: entry.itemID, title: entry.name)
        await tvmaze.load(q, withEpisodes: false)
        return tvmaze.show(for: q)?.imdbID == imdb
    }

    /// "مسلسل المنظمة الموسم السابع" -> "المنظمة": the words add-ons put around a title hide it from a search.
    static func bareTitle(_ name: String) -> String {
        var t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("مسلسل ") { t = String(t.dropFirst("مسلسل ".count)) }
        if let season = t.range(of: " الموسم") { t = String(t[..<season.lowerBound]) }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? name : t
    }
}
