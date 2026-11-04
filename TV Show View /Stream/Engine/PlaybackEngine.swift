import AVFoundation
import MobileVLCKit
import Observation
import UIKit

/// One selectable audio track of the current stream (language / channel variants).
public struct StreamAudioTrack: Identifiable, Hashable, Sendable {
    /// VLC's audio track index (what `currentAudioTrackIndex` takes).
    public let id: Int
    public let title: String
}

/// One subtitle track inside the stream itself (VLC draws it; there is no external file).
public struct StreamEmbeddedSubtitle: Identifiable, Hashable, Sendable {
    /// VLC's subtitle track index (what `currentVideoSubTitleIndex` takes).
    public let id: Int
    public let title: String
}

/// How the picture is fitted to the screen.
public enum VideoAspect: String, CaseIterable, Identifiable, Sendable {
    case fit, fill, wide, standard
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .fit: return "Fit"
        case .fill: return "Fill"
        case .wide: return "16:9"
        case .standard: return "4:3"
        }
    }
}

/// Owns the one `VLCMediaPlayer` used for streams. Hand `engine.player` to `PlayerSurface`;
/// drive everything else from here. (Local files use the separate `VLCPlayerViewController`.)
///
/// - Resolves streams, ranks them, and starts the first server that actually produces video.
/// - Fails over to the next server (resuming at the same position) when playback dies.
/// - Remembers positions, marks episodes watched, auto-advances, prefetches the next episode.
@MainActor
@Observable
public final class PlaybackEngine {

    public enum State: Equatable, Sendable {
        case idle
        case resolving
        case starting(server: String)
        case playing
        case paused
        case failed(String)
    }

    // Observable state for your UI.
    public private(set) var state: State = .idle
    public private(set) var episode: Episode?
    public private(set) var source: StreamSource?
    /// Ranked candidates for the current episode (use with `switchSource`).
    public private(set) var sources: [StreamSource] = []
    public private(set) var position: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public var autoPlayNext = true
    /// External subtitle tracks (stream-embedded + subtitle add-ons) for the current episode.
    public private(set) var subtitleTracks: [Subtitle] = []
    public private(set) var selectedSubtitle: Subtitle?
    /// The cue to draw right now, nil between cues.
    public private(set) var subtitleText: String?
    /// Subtitle timing offset in seconds (+ = later, - = earlier). Resets with each new subtitle / episode.
    public private(set) var subtitleDelay: TimeInterval = 0
    /// True while subtitle add-ons are still being asked.
    public private(set) var subtitlesLoading = false
    /// Audio tracks of the playing stream (empty until it is ready, or when it has a single track).
    public private(set) var audioTracks: [StreamAudioTrack] = []
    public private(set) var selectedAudioID: Int?
    /// Subtitle tracks inside the stream itself (empty until it is ready, or when it has none).
    public private(set) var embeddedSubtitles: [StreamEmbeddedSubtitle] = []
    public private(set) var selectedEmbeddedID: Int?
    /// Fit / Fill / 16:9 / 4:3. Remembered across launches.
    public private(set) var aspect: VideoAspect = .fit
    /// `StreamSource.healthKey` of the server the user last picked by hand; tried first on later plays.
    public private(set) var preferredSourceKey: String?
    /// Playback speed (1 normally, 2 while the player is long-pressed).
    public private(set) var rate: Float = 1
    /// True while add-ons are still being asked for streams (the list keeps growing; playback may already run).
    public private(set) var sourcesLoading = false
    /// Plugin streams for the current episode. Separate from `sources`: loaded on demand, never auto-played or used for failover.
    public private(set) var pluginSources: [StreamSource] = []
    public private(set) var pluginsLoading = false
    public private(set) var pluginsLoaded = false
    /// True while the app is backgrounded: VLC's video output is detached (audio keeps playing).
    /// PlayerSurface reads this so it doesn't re-attach the drawable behind our back.
    public private(set) var videoSuspended = false

    /// Every timeline segment found for the current episode, merged from the three sources
    /// (SkipDB wins the intro, IntroDB and TheIntroDB back it up; TheIntroDB also supplies
    /// recap / credits / preview). Drives the Skip Intro button, the scrubber markers and
    /// the Up Next card. Empty: none / not found yet / lookup off.
    public private(set) var skipMarks = SkipMarks.empty
    /// The intro of the current episode (nil: none / not found yet / lookup off). Backed by `skipMarks`.
    public var introSegment: SkipSegment? { skipMarks.intro }
    /// True once the SkipDB lookup has finished (or was skipped). The manual Skip Intro waits for this.
    public private(set) var skipLookupDone = false
    /// Show title, used only to find the IMDb id through TVMaze when the add-on's id isn't one.
    public var titleHint = ""
    /// Fraction (0...1) to resume at when there is no local resume point (e.g. progress synced from Trakt).
    /// Local resume positions always win; this is only consulted when `startAt` is nil and nothing is saved.
    @ObservationIgnored public var remoteResumeFraction: (@MainActor (Episode) -> Double?)?
    @ObservationIgnored private var pendingFraction: Double?
    /// Linked Source (beta): maps the current episode to the same episode of a linked title in another add-on,
    /// so that title's streams are listed too. Set by the hub per title; nil when the title has no link.
    @ObservationIgnored public var linkedEpisode: (@MainActor (Episode) async -> Episode?)?
    /// Non-nil: only this add-on (manifest URL) is asked for streams of the title (add-on mixing off).
    @ObservationIgnored public var ownAddonID: String?
    /// The Linked Source's add-on; used instead of everything when `ownAddonID` is set.
    @ObservationIgnored public var linkedAddonID: String?

    /// Add-on (manifest URL) of the title being played; scopes watch progress so add-ons don't share it.
    @ObservationIgnored public private(set) var progressScope = ""
    private func pkey(_ id: String) -> String { ProgressStore.key(progressScope, id) }

    public let player = VLCMediaPlayer()
    public let progress: ProgressStore

    /// Every episode of the title being played (empty for a single movie).
    public var episodes: [Episode] { queue }

    /// The episode after the current one. Specials (season 0, sorted last) are never reached by auto-advance
    /// from a regular episode; they only chain among themselves once you are already in one.
    public var nextEpisode: Episode? {
        guard let episode, let i = queue.firstIndex(where: { $0.id == episode.id }) else { return nil }
        let rest = queue[(i + 1)...]
        return episode.season == 0 ? rest.first : rest.first { $0.season != 0 }
    }

    private let client: QrmziClient
    private let health = SourceHealth()
    @ObservationIgnored private var queue: [Episode] = []
    @ObservationIgnored private var playTask: Task<Void, Never>?
    @ObservationIgnored private var collectTask: Task<Void, Never>?
    @ObservationIgnored private var collectGeneration = 0
    @ObservationIgnored private var pluginTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var lastSavedPosition: TimeInterval = 0
    @ObservationIgnored private var prefetchedFor: String?
    @ObservationIgnored private var seekHoldUntil = Date.distantPast
    @ObservationIgnored private var endHandled = false
    @ObservationIgnored private var cues: [SSubtitleCue] = []
    @ObservationIgnored private var subtitleFetchTask: Task<Void, Never>?
    @ObservationIgnored private var subtitleLoadTask: Task<Void, Never>?
    @ObservationIgnored private var audioPrefApplied = false
    @ObservationIgnored private var embeddedPrefApplied = false
    @ObservationIgnored private var isBackgrounded = false
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var resyncTask: Task<Void, Never>?
    @ObservationIgnored private var skipTask: Task<Void, Never>?
    @ObservationIgnored private var skipLookupFor: String?
    private static let subtitleLanguageKey = "qrmzi.subtitle.language"
    private static let preferredSourceDefaultsKey = "qrmzi.source.preferred"
    private static let audioLanguageKey = "qrmzi.audio.language"
    private static let aspectKey = "qrmzi.player.aspect"
    /// Subtitle language used until the user picks a track themselves (Arabic if never set).
    static let defaultSubtitleLanguageKey = "qrmzi.subtitle.defaultLanguage"

    public init(client: QrmziClient = .shared, progress: ProgressStore = ProgressStore()) {
        self.client = client
        self.progress = progress
        preferredSourceKey = UserDefaults.standard.string(forKey: Self.preferredSourceDefaultsKey)
        aspect = UserDefaults.standard.string(forKey: Self.aspectKey).flatMap(VideoAspect.init(rawValue:)) ?? .fit
        startTicker()
        observeLifecycle()
    }

    /// Call once at app start (or before first playback).
    public static func configureAudioSession() { activateAudioSession() }

    /// Sets the playback category and (re)activates the session. Safe to call repeatedly:
    /// iOS deactivates the session on interruptions (calls, Siri, other apps), and it must be re-armed.
    public static func activateAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
        #endif
    }

    // MARK: App lifecycle / audio session

    /// Why this exists: when the app leaves the foreground iOS stops drawing VLC's video surface,
    /// but VLC keeps decoding and queueing frames for it. On return it rushes through the backlog
    /// (jitter) while the audio clock has moved on (delayed / out-of-sync audio). So: detach the
    /// video output while backgrounded (audio keeps playing), re-attach on return, then flush
    /// buffers with a seek to the current time so audio and video restart on the same clock.
    private func observeLifecycle() {
        let nc = NotificationCenter.default
        _ = nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appDidEnterBackground() }
        }
        _ = nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { Self.activateAudioSession(); self?.isBackgrounded = false }
        }
        _ = nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appDidBecomeActive() }
        }
        _ = nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            MainActor.assumeIsolated { self?.handleInterruption(type, options: options) }
        }
        _ = nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            MainActor.assumeIsolated { self?.handleRouteChange(reason) }
        }
        _ = nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { Self.configureAudioSession(); self?.scheduleResync() }
        }
    }

    private func appDidEnterBackground() {
        isBackgrounded = true
        resyncTask?.cancel()
        guard episode != nil else { return }
        saveProgress(force: true)
        if !videoSuspended {
            videoSuspended = true
            player.drawable = nil   // stop rendering to a surface iOS is no longer drawing
        }
    }

    private func appDidBecomeActive() {
        isBackgrounded = false
        Self.activateAudioSession()
        guard videoSuspended else { return }
        videoSuspended = false      // PlayerSurface re-attaches the drawable on its next update
        scheduleResync()
    }

    private func handleInterruption(_ type: AVAudioSession.InterruptionType?, options: AVAudioSession.InterruptionOptions) {
        switch type {
        case .began:
            resumeAfterInterruption = (state == .playing)
            if player.isPlaying { player.pause() }
        case .ended:
            Self.activateAudioSession()
            if resumeAfterInterruption, options.contains(.shouldResume) {
                player.play()
                scheduleResync()
            }
            resumeAfterInterruption = false
        default: break
        }
    }

    private func handleRouteChange(_ reason: AVAudioSession.RouteChangeReason?) {
        switch reason {
        case .oldDeviceUnavailable:          // headphones unplugged / Bluetooth lost
            if player.isPlaying { player.pause() }
        case .newDeviceAvailable:            // new output has its own latency: re-sync to it
            scheduleResync()
        default: break
        }
    }

    /// Seeks to the current time shortly after a disruption. Flushes VLC's audio / video buffers
    /// so both restart together; also redraws the frame when paused.
    private func scheduleResync() {
        resyncTask?.cancel()
        resyncTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled, !self.isBackgrounded, self.episode != nil,
                  self.state == .playing || self.state == .paused else { return }
            let now = self.currentSeconds()
            guard now.isFinite, now > 0.5 else { return }
            self.seek(to: now)
        }
    }

    // MARK: Controls

    /// `queue` is the episode list used for next/auto-advance (pass `SeriesDetail.episodes`).
    /// `startAt` overrides the saved resume position.
    public func play(_ episode: Episode, queue: [Episode]? = nil, startAt: TimeInterval? = nil, scope: String? = nil) {
        if let queue { self.queue = queue }
        saveProgress(force: true)   // still under the previous scope
        if let scope { progressScope = scope }
        playTask?.cancel()
        cancelCollecting()
        player.stop()   // don't keep the old episode playing while the new one resolves
        setRate(1)

        self.episode = episode
        source = nil
        sources = []
        resetPlugins()
        resetSkipLookup()
        position = 0
        duration = 0
        lastSavedPosition = 0
        prefetchedFor = nil
        resetSubtitles()
        clearAudio()
        state = .resolving

        playTask = Task { [weak self] in
            await self?.run(episode, startAt: startAt)
        }
    }

    public func playNext() {
        guard let next = nextEpisode else { return }
        play(next)
    }

    /// Manual server switch (keeps the current position).
    public func switchSource(_ candidate: StreamSource, remember: Bool = true) {
        guard episode != nil else { return }
        let resume = position
        let previous = source
        playTask?.cancel()
        playTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.startFirstWorking([candidate], resume: resume)
                if remember { self.rememberSource(candidate) }   // only a pick that actually played is remembered
            }
            catch is CancellationError {}
            catch {
                // The chosen server failed: go back to the one that was working.
                if let previous, previous.id != candidate.id {
                    do { try await self.startFirstWorking([previous], resume: resume); return }
                    catch is CancellationError { return }
                    catch {}
                }
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    /// Restarts the stream that is playing now (same server, same position). Doesn't change the pinned server.
    public func reconnect() {
        guard episode != nil, let current = source else { return }
        let resume = position
        playTask?.cancel()
        playTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.startFirstWorking([current], resume: resume) }
            catch is CancellationError {}
            catch { self.state = .failed(error.localizedDescription) }
        }
    }

    /// Plays a direct video link (mp4 / mkv / m3u8...) in place of the current stream, keeping the position.
    /// The link is added to `sources` so it shows in the Sources list. It is never pinned as the preferred server.
    public func playCustomURL(_ url: URL, headers: [String: String] = [:]) {
        guard episode != nil else { return }
        let isHLS = url.pathExtension.lowercased() == "m3u8" || url.absoluteString.lowercased().contains(".m3u8")
        let candidate = StreamSource(
            addonID: "custom", addonName: "Custom URL",
            server: "Custom · \(url.host ?? "link")",
            detail: url.absoluteString, kind: isHLS ? .hls : .direct, url: url,
            headers: headers, subtitles: [],
            quality: StreamSource.parseQuality(url.absoluteString),
            avFriendly: true, audio: nil
        )
        sources.removeAll { $0.id == candidate.id }
        sources.insert(candidate, at: 0)
        switchSource(candidate, remember: false)
    }

    // MARK: Online segment lookup (SkipDB, IntroDB, TheIntroDB)

    private func resetSkipLookup() {
        skipTask?.cancel()
        skipTask = nil
        skipLookupFor = nil
        skipMarks = .empty
        skipLookupDone = false
    }

    /// The show's IMDb id: pinned id, else the add-on's own, else TVMaze's.
    private func skipIMDbID(for ep: Episode) -> String? {
        if let pinned = TMDBStore.shared.imdbOverride(for: ep.mediaID) { return pinned }
        if let own = OMDBStore.parseIMDbID(ep.mediaID) { return own }
        let tvmaze = TVMazeStore.shared
        return tvmaze.show(for: tvmaze.query(showKey: ep.mediaID, title: titleHint))?.imdbID
    }

    /// Once per episode, as soon as the stream length is known. No result means the manual button takes over.
    private func beginSkipLookup(for ep: Episode) {
        skipLookupFor = ep.id
        let useDB = (UserDefaults.standard.object(forKey: IntroSkip.dbKey) as? Bool) ?? true
        guard useDB, ep.id != ep.mediaID, ep.season > 0, let imdb = skipIMDbID(for: ep) else {
            skipLookupDone = true
            return
        }
        let id = ep.id, season = ep.season, number = ep.number, length = duration
        skipTask = Task { [weak self] in
            // All three are asked at once. SkipDB (matched to this stream's length) wins the intro,
            // IntroDB is the second backup, TheIntroDB the third — and TheIntroDB also returns the
            // recap / credits / preview the scrubber markers and the Up Next card use.
            async let primary = SkipDBClient.shared.intro(imdbID: imdb, season: season, episode: number, duration: length)
            async let backup = IntroDBClient.shared.intro(imdbID: imdb, season: season, episode: number)
            async let extra = TheIntroDBClient.shared.marks(imdbID: imdb, season: season, episode: number, duration: length)
            var merged = await extra
            if let p = await primary { merged.intro = p }
            else if let b = await backup { merged.intro = b }
            guard let self, !Task.isCancelled, self.episode?.id == id else { return }
            self.skipMarks = merged
            self.skipLookupDone = true
        }
    }

    // MARK: Plugin sources

    private func resetPlugins() {
        pluginTask?.cancel()
        pluginTask = nil
        pluginSources = []
        pluginsLoading = false
        pluginsLoaded = false
    }

    /// Asks the installed plugins for streams of the current episode (once per episode). Each provider's
    /// answer is merged into `pluginSources` as it arrives; pick one with `switchSource`.
    public func loadPluginSources() {
        guard let episode, !pluginsLoading, !pluginsLoaded else { return }
        pluginsLoading = true
        let id = episode.id
        pluginTask = Task { [weak self] in
            guard let self else { return }
            let batches = await self.client.pluginStreamBatches(for: episode)
            for await batch in batches {
                guard !Task.isCancelled, self.episode?.id == id else { return }
                var seen = Set(self.pluginSources.map(\.id))
                let fresh = batch.filter { seen.insert($0.id).inserted }
                guard !fresh.isEmpty else { continue }
                let ranked = await StreamRanker.rank(self.pluginSources + fresh, health: self.health)
                guard !Task.isCancelled, self.episode?.id == id else { return }
                self.pluginSources = ranked
                self.addTracks(fresh.flatMap(\.subtitles))
            }
            guard !Task.isCancelled, self.episode?.id == id else { return }
            self.pluginsLoading = false
            self.pluginsLoaded = true
        }
    }

    // MARK: Preferred source

    private func rememberSource(_ s: StreamSource) {
        preferredSourceKey = s.healthKey
        UserDefaults.standard.set(s.healthKey, forKey: Self.preferredSourceDefaultsKey)
    }

    public func clearPreferredSource() {
        preferredSourceKey = nil
        UserDefaults.standard.removeObject(forKey: Self.preferredSourceDefaultsKey)
    }

    /// Moves the remembered server's best stream to the front, unless that server is failing.
    private func applyPreference(to ranked: [StreamSource]) async -> [StreamSource] {
        guard let key = preferredSourceKey,
              let i = ranked.firstIndex(where: { $0.healthKey == key }), i > 0,
              await health.penalty(ranked[i].server) < 2 else { return ranked }
        var out = ranked
        out.insert(out.remove(at: i), at: 0)
        return out
    }

    public func setRate(_ value: Float) {
        rate = value
        player.rate = value
    }

    // MARK: Aspect ratio

    public func setAspect(_ mode: VideoAspect) {
        aspect = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.aspectKey)
        applyAspect()
    }

    public func cycleAspect() {
        let all = VideoAspect.allCases
        setAspect(all[((all.firstIndex(of: aspect) ?? 0) + 1) % all.count])
    }

    /// Fit: the video as is. Fill: cropped to the screen's own shape. 16:9 / 4:3: stretched to that shape.
    /// Re-applied whenever a stream starts playing (VLC forgets it with the old video output).
    private func applyAspect() {
        let size = UIScreen.main.bounds.size
        let screen = "\(Int(size.width.rounded())):\(Int(size.height.rounded()))"
        switch aspect {
        case .fit:      setVLCAspect(nil);    setVLCCrop(nil)
        case .fill:     setVLCAspect(nil);    setVLCCrop(screen)
        case .wide:     setVLCCrop(nil);      setVLCAspect("16:9")
        case .standard: setVLCCrop(nil);      setVLCAspect("4:3")
        }
    }

    // If MobileVLCKit types these differently, these two helpers are the only place to adjust.
    private func setVLCAspect(_ value: String?) {
        if let value { value.withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) } }
        else { player.videoAspectRatio = nil }
    }

    private func setVLCCrop(_ value: String?) {
        if let value { value.withCString { player.videoCropGeometry = UnsafeMutablePointer(mutating: $0) } }
        else { player.videoCropGeometry = nil }
    }

    public func togglePlayPause() {
        if player.isPlaying { player.pause() } else { player.play() }
    }

    public func seek(to seconds: TimeInterval) {
        var t = max(0, seconds)
        if duration > 0 { t = min(t, duration) }
        position = t   // show it immediately; ticks are ignored briefly so the scrubber doesn't snap back
        seekHoldUntil = Date().addingTimeInterval(0.8)
        player.time = VLCTime(int: Int32(min(t * 1000, Double(Int32.max))))
    }

    public func skip(by seconds: TimeInterval) {
        seek(to: currentSeconds() + seconds)
    }

    public func stop() {
        playTask?.cancel()
        resyncTask?.cancel()
        saveProgress(force: true)
        cancelCollecting()
        player.stop()
        setRate(1)
        episode = nil
        source = nil
        sources = []
        resetPlugins()
        resetSkipLookup()
        resetSubtitles()
        clearAudio()
        state = .idle
    }

    private func currentSeconds() -> TimeInterval {
        let ms = Double(player.time.intValue)
        return ms >= 0 ? ms / 1000 : position
    }

    private func mediaLength() -> TimeInterval {
        Double(player.media?.length.intValue ?? 0) / 1000
    }

    // MARK: Pipeline

    private func run(_ episode: Episode, startAt: TimeInterval?) async {
        offerSubtitles(embedded: [], for: episode)   // subtitle search runs alongside the stream search
        startCollecting(for: episode)
        do {
            let resume = startAt ?? progress.resumePosition(for: pkey(episode.id))
            pendingFraction = (startAt == nil && resume == 0) ? remoteResumeFraction?(episode) : nil
            try await startProgressive(resume: resume, tried: [], grace: true)
        } catch is CancellationError {
            // superseded by a newer play()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: Progressive source search

    private func cancelCollecting() {
        collectTask?.cancel()
        collectTask = nil
        collectGeneration += 1
        sourcesLoading = false
    }

    /// Asks every add-on in parallel and feeds each answer into `sources` as it arrives.
    private func startCollecting(for episode: Episode) {
        cancelCollecting()
        let gen = collectGeneration
        sourcesLoading = true
        let client = self.client
        let linked = linkedEpisode
        let own = ownAddonID, linkedID = linkedAddonID
        collectTask = Task { [weak self] in
            guard let self else { return }
            // The episode's own add-ons, and (Linked Source) the linked title's, in parallel.
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.drain(await client.streamBatches(for: episode, onlyAddonID: own), generation: gen) }
                if let linked {
                    group.addTask {
                        guard let mapped = await linked(episode), mapped.id != episode.id else { return }
                        await self.drain(await client.streamBatches(for: mapped, onlyAddonID: own == nil ? nil : linkedID), generation: gen)
                    }
                }
            }
            guard gen == self.collectGeneration else { return }
            self.sourcesLoading = false
        }
    }

    private func drain(_ batches: AsyncStream<[StreamSource]>, generation gen: Int) async {
        for await batch in batches {
            guard !Task.isCancelled, gen == collectGeneration else { return }
            await merge(batch, generation: gen)
        }
    }

    private func merge(_ batch: [StreamSource], generation gen: Int) async {
        var seen = Set(sources.map(\.id))
        let fresh = batch.filter { seen.insert($0.id).inserted }
        guard !fresh.isEmpty else { return }
        let current = sources
        let ranked: [StreamSource]
        if source == nil {   // not playing yet: new streams compete on rank
            let all = await StreamRanker.rank(current + fresh, health: health)
            ranked = await applyPreference(to: all)
        } else {             // already playing: keep the order stable, new ones go last
            let tail = await StreamRanker.rank(fresh, health: health)
            ranked = current + tail
        }
        guard gen == collectGeneration else { return }
        sources = ranked
        addTracks(fresh.flatMap(\.subtitles))
    }

    /// Starts the best source available RIGHT NOW and keeps going down the list as it grows.
    /// Waits for more add-ons only when every known source has been tried (or, with `grace`,
    /// up to 2.5s for the pinned server). Throws once the search is over and nothing played.
    private func startProgressive(resume: TimeInterval, tried initial: Set<String>, grace: Bool) async throws {
        var tried = initial
        var graceUntil: Date?
        while true {
            try Task.checkCancellation()

            if grace, let key = preferredSourceKey, sourcesLoading, !sources.isEmpty,
               !sources.contains(where: { $0.healthKey == key }) {
                let until = graceUntil ?? Date().addingTimeInterval(2.5)
                graceUntil = until
                if Date() < until {
                    try await Task.sleep(for: .milliseconds(100))
                    continue
                }
            }

            if let next = sources.first(where: { !tried.contains($0.id) }) {
                tried.insert(next.id)
                state = .starting(server: next.server)
                let ok = await attempt(next, resume: resume)
                try Task.checkCancellation()   // a cancelled attempt is not the server's fault
                if ok {
                    await health.success(next.server)
                    source = next
                    state = .playing
                    applyAspect()
                    return
                }
                await health.failure(next.server)
            } else if sourcesLoading {
                try await Task.sleep(for: .milliseconds(100))
            } else {
                break
            }
        }
        if sources.isEmpty { throw AddonError.noStreams }
        if let episode { await client.invalidateStreams(for: episode) }   // tokens may have expired
        throw QrmziError.allSourcesFailed
    }

    private func startFirstWorking(_ candidates: [StreamSource], resume: TimeInterval) async throws {
        guard !candidates.isEmpty else { throw QrmziError.allSourcesFailed }
        for candidate in candidates {
            try Task.checkCancellation()
            state = .starting(server: candidate.server)
            let ok = await attempt(candidate, resume: resume)
            try Task.checkCancellation() // a cancelled attempt is not the server's fault
            if ok {
                await health.success(candidate.server)
                source = candidate
                state = .playing
                applyAspect()
                return
            }
            await health.failure(candidate.server)
        }
        if let episode { await client.invalidateStreams(for: episode) } // tokens may have expired
        throw QrmziError.allSourcesFailed
    }

    /// True once VLC is playing, time is advancing and a video picture exists (not just audio).
    private func attempt(_ candidate: StreamSource, resume: TimeInterval) async -> Bool {
        endHandled = false
        clearAudio()
        player.stop()

        let media = VLCMedia(url: candidate.url)
        for (key, value) in candidate.headers {   // VLC only understands these three
            switch key.lowercased() {
            case "user-agent":          media.addOption(":http-user-agent=\(value)")
            case "referer", "referrer": media.addOption(":http-referrer=\(value)")
            case "cookie":              media.addOption(":http-cookie=\(value)")
            default: break
            }
        }
        media.addOption(":network-caching=1500")
        player.media = media
        player.play()

        let deadline = Date().addingTimeInterval(25)
        var sought = resume <= 5 && pendingFraction == nil
        while Date() < deadline {
            if Task.isCancelled { return false }
            if player.state == .error { return false }
            if player.isPlaying, currentSeconds() > 0.3 {
                if !sought, mediaLength() > 0 {
                    // A saved position wins; otherwise a synced fraction (Trakt) once the length is known.
                    let target = resume > 5 ? resume : (pendingFraction.map { $0 * mediaLength() } ?? resume)
                    player.time = VLCTime(int: Int32(min(target * 1000, Double(Int32.max))))
                    pendingFraction = nil
                    sought = true
                } else if videoSuspended || (player.videoSize.width > 0 && player.videoSize.height > 0) {
                    return true   // backgrounded: no video surface, audio-only is a success
                }
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    // MARK: Audio tracks

    /// Switches audio; the language is remembered for later streams and episodes.
    public func selectAudio(_ track: StreamAudioTrack) {
        guard audioTracks.contains(track) else { return }
        player.currentAudioTrackIndex = Int32(track.id)
        selectedAudioID = track.id
        UserDefaults.standard.set(track.title.lowercased(), forKey: Self.audioLanguageKey)
        if let id = episode?.mediaID { TrackPreferenceStore.shared.setAudio(track.title.lowercased(), for: id) }
    }

    /// Also resets the embedded subtitle tracks: both belong to the stream that is going away.
    private func clearAudio() {
        audioTracks = []
        selectedAudioID = nil
        audioPrefApplied = false
        embeddedSubtitles = []
        selectedEmbeddedID = nil
        embeddedPrefApplied = false
    }

    /// "Track 1 - [English]" -> "English".
    private static func cleanTrackName(_ raw: String) -> String {
        if let open = raw.firstIndex(of: "["), let close = raw.lastIndex(of: "]"), open < close {
            let inner = raw[raw.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            if !inner.isEmpty { return inner }
        }
        return raw
    }

    /// This title's own audio pick, else the last pick on any title.
    private var preferredAudioLanguage: String? {
        if let id = episode?.mediaID, let own = TrackPreferenceStore.shared.audio(for: id) { return own }
        return UserDefaults.standard.string(forKey: Self.audioLanguageKey)
    }

    private func refreshAudioTracks() {
        let names = (player.audioTrackNames as? [String]) ?? []
        let indexes = (player.audioTrackIndexes as? [NSNumber]) ?? []
        guard names.count == indexes.count else { return }

        var pairs: [(index: Int, name: String)] = []
        for (n, i) in zip(names, indexes) where i.intValue >= 0 {   // -1 is VLC's "Disable"
            pairs.append((i.intValue, Self.cleanTrackName(n)))
        }
        var totals: [String: Int] = [:]
        for p in pairs { totals[p.name, default: 0] += 1 }
        var seen: [String: Int] = [:]
        let tracks: [StreamAudioTrack] = pairs.map { p in
            seen[p.name, default: 0] += 1
            let title = (totals[p.name] ?? 0) > 1 ? "\(p.name) \(seen[p.name] ?? 1)" : p.name
            return StreamAudioTrack(id: p.index, title: title)
        }
        if tracks != audioTracks { audioTracks = tracks }

        if !audioPrefApplied, !tracks.isEmpty {
            audioPrefApplied = true
            if let pref = preferredAudioLanguage, !pref.isEmpty,
               let match = tracks.first(where: { $0.title.lowercased() == pref })
                    ?? tracks.first(where: { $0.title.lowercased().contains(pref) }) {
                player.currentAudioTrackIndex = Int32(match.id)
            }
        }
        let current = Int(player.currentAudioTrackIndex)
        let selected = tracks.contains { $0.id == current } ? current : nil
        if selected != selectedAudioID { selectedAudioID = selected }
    }

    // MARK: Subtitles

    /// `nil` turns subtitles off. The language is remembered and auto-selected on later episodes.
    public func selectSubtitle(_ sub: Subtitle?) {
        rememberSubtitleLanguage(sub?.language.lowercased() ?? "")
        activateSubtitle(sub, auto: false)
        if selectedEmbeddedID != nil || sub == nil { setEmbeddedIndex(-1); selectedEmbeddedID = nil }
    }

    /// Picks a subtitle track that is inside the stream. Turns the external one off (never two at once).
    public func selectEmbeddedSubtitle(_ track: StreamEmbeddedSubtitle) {
        rememberSubtitleLanguage(Self.languageCode(Self.baseName(track.title)))
        activateSubtitle(nil, auto: false)
        setEmbeddedIndex(track.id)
        selectedEmbeddedID = track.id
    }

    /// Global last pick (used by titles without their own) plus this title's own.
    private func rememberSubtitleLanguage(_ lang: String) {
        UserDefaults.standard.set(lang, forKey: Self.subtitleLanguageKey)
        if let id = episode?.mediaID { TrackPreferenceStore.shared.setSubtitle(lang, for: id) }
    }

    private func setEmbeddedIndex(_ index: Int) { player.currentVideoSubTitleIndex = .init(index) }

    /// "English 2" -> "English".
    private static func baseName(_ title: String) -> String {
        title.replacingOccurrences(of: #"\s+\d+$"#, with: "", options: .regularExpression)
    }

    /// Mirrors `refreshAudioTracks`: lists VLC's own subtitle tracks, applies the language preference once,
    /// and makes sure an embedded and an external subtitle are never drawn together.
    private func refreshEmbeddedSubtitles() {
        let names = (player.videoSubTitlesNames as? [String]) ?? []
        let indexes = (player.videoSubTitlesIndexes as? [NSNumber]) ?? []
        guard names.count == indexes.count else { return }

        var pairs: [(index: Int, name: String)] = []
        for (n, i) in zip(names, indexes) where i.intValue >= 0 {   // -1 is VLC's "Disable"
            pairs.append((i.intValue, Self.cleanTrackName(n)))
        }
        var totals: [String: Int] = [:]
        for p in pairs { totals[p.name, default: 0] += 1 }
        var seen: [String: Int] = [:]
        let tracks: [StreamEmbeddedSubtitle] = pairs.map { p in
            seen[p.name, default: 0] += 1
            let title = (totals[p.name] ?? 0) > 1 ? "\(p.name) \(seen[p.name] ?? 1)" : p.name
            return StreamEmbeddedSubtitle(id: p.index, title: title)
        }
        if tracks != embeddedSubtitles { embeddedSubtitles = tracks }
        guard !tracks.isEmpty else { return }

        var current = Int(player.currentVideoSubTitleIndex)
        if !embeddedPrefApplied {
            embeddedPrefApplied = true
            let pref = preferredSubtitleLanguage
            if selectedSubtitle != nil || pref.isEmpty {
                // An external one is showing, or subtitles are off for this title: silence VLC's default track.
                if current >= 0 { setEmbeddedIndex(-1); current = -1 }
            } else if let match = tracks.first(where: { Self.sameLanguage(Self.baseName($0.title), pref) }) {
                setEmbeddedIndex(match.id)
                current = match.id
            }
        } else if selectedSubtitle != nil, current >= 0 {
            setEmbeddedIndex(-1)
            current = -1
        }
        let selected = tracks.contains { $0.id == current } ? current : nil
        if selected != selectedEmbeddedID { selectedEmbeddedID = selected }
    }

    public func adjustSubtitleDelay(by seconds: TimeInterval) {
        subtitleDelay = min(max(((subtitleDelay + seconds) * 10).rounded() / 10, -30), 30)
        updateSubtitle(at: currentSeconds())
    }

    public func resetSubtitleDelay() {
        subtitleDelay = 0
        updateSubtitle(at: currentSeconds())
    }

    /// 0 = healthy ... 3 = repeatedly failing (this session).
    public func healthPenalty(_ server: String) async -> Int { await health.penalty(server) }

    private func resetSubtitles() {
        subtitleFetchTask?.cancel()
        subtitleLoadTask?.cancel()
        subtitleDelay = 0
        subtitleTracks = []
        subtitlesLoading = false
        selectedSubtitle = nil
        subtitleText = nil
        cues = []
    }

    private func offerSubtitles(embedded: [Subtitle], for episode: Episode) {
        addTracks(embedded)
        subtitleFetchTask?.cancel()
        subtitlesLoading = true
        let client = self.client
        subtitleFetchTask = Task { [weak self] in
            let list = await client.subtitles(for: episode)
            guard let self, !Task.isCancelled, self.episode?.id == episode.id else { return }
            self.subtitlesLoading = false
            self.addTracks(list)
        }
    }

    // MARK: Subtitle language (Arabic by default)

    /// "ar", "ara", "ar-SA", "arabic".
    static func isArabic(_ lang: String) -> Bool {
        let l = lang.lowercased().trimmingCharacters(in: .whitespaces)
        return l == "ar" || l == "ara" || l == "arabic" || l.hasPrefix("ar-") || l.hasPrefix("ar_")
    }

    private static let iso3to2: [String: String] = [
        "ara": "ar", "arabic": "ar", "eng": "en", "english": "en", "fra": "fr", "fre": "fr", "french": "fr",
        "spa": "es", "spanish": "es", "deu": "de", "ger": "de", "german": "de", "ita": "it", "italian": "it",
        "tur": "tr", "turkish": "tr", "hin": "hi", "hindi": "hi", "fas": "fa", "per": "fa", "persian": "fa",
        "urd": "ur", "urdu": "ur", "por": "pt", "portuguese": "pt", "rus": "ru", "russian": "ru",
        "jpn": "ja", "japanese": "ja", "kor": "ko", "korean": "ko", "zho": "zh", "chi": "zh", "chinese": "zh",
        "nld": "nl", "dut": "nl", "dutch": "nl", "pol": "pl", "polish": "pl",
    ]

    /// "eng" / "en-US" / "english" -> "en".
    static func languageCode(_ raw: String) -> String {
        let l = raw.lowercased().trimmingCharacters(in: .whitespaces)
        let base = l.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? l
        return iso3to2[base] ?? base
    }

    static func sameLanguage(_ a: String, _ b: String) -> Bool { languageCode(a) == languageCode(b) }

    /// Changes the default subtitle language and drops the remembered pick so it takes effect right away.
    public func setDefaultSubtitleLanguage(_ code: String) {
        UserDefaults.standard.set(code, forKey: Self.defaultSubtitleLanguageKey)
        UserDefaults.standard.removeObject(forKey: Self.subtitleLanguageKey)
    }

    /// Saved choice; Arabic until the user picks something else. "" means they turned subtitles off.
    private var preferredSubtitleLanguage: String {
        if let id = episode?.mediaID, let own = TrackPreferenceStore.shared.subtitle(for: id) { return own }
        return UserDefaults.standard.string(forKey: Self.subtitleLanguageKey)
            ?? UserDefaults.standard.string(forKey: Self.defaultSubtitleLanguageKey)
            ?? "ar"
    }

    /// Preferred language first, then Arabic, then the rest (original order kept inside each group).
    private static func prioritized(_ list: [Subtitle], preferred pref: String) -> [Subtitle] {
        func rank(_ s: Subtitle) -> Int {
            if !pref.isEmpty, sameLanguage(s.language, pref) { return 0 }
            return sameLanguage(s.language, UserDefaults.standard.string(forKey: defaultSubtitleLanguageKey) ?? "ar") ? 1 : 2
        }
        return list.enumerated()
            .sorted { a, b in
                let ra = rank(a.element), rb = rank(b.element)
                return ra != rb ? ra < rb : a.offset < b.offset
            }
            .map(\.element)
    }

    private func addTracks(_ new: [Subtitle]) {
        var seen = Set(subtitleTracks.map(\.id))
        let fresh = new.filter { seen.insert($0.id).inserted }
        guard !fresh.isEmpty else { return }
        let pref = preferredSubtitleLanguage
        subtitleTracks = Self.prioritized(subtitleTracks + fresh, preferred: pref)
        guard selectedSubtitle == nil, selectedEmbeddedID == nil, !pref.isEmpty,
              let match = subtitleTracks.first(where: { Self.sameLanguage($0.language, pref) }) else { return }
        activateSubtitle(match, auto: true)
    }

    private func activateSubtitle(_ sub: Subtitle?, auto: Bool) {
        subtitleLoadTask?.cancel()
        if sub != nil, selectedEmbeddedID != nil { setEmbeddedIndex(-1); selectedEmbeddedID = nil }
        selectedSubtitle = sub
        subtitleDelay = 0
        cues = []
        subtitleText = nil
        guard let sub else { return }
        subtitleLoadTask = Task { [weak self] in
            let loaded = await SubtitleLoader.shared.cues(for: sub)
            guard let self, !Task.isCancelled, self.selectedSubtitle?.id == sub.id else { return }
            // Unusable file (zip, bad link): an auto-pick moves on to the next track in that language.
            if loaded.isEmpty, auto,
               let i = self.subtitleTracks.firstIndex(where: { $0.id == sub.id }),
               let next = self.subtitleTracks[(i + 1)...].first(where: { Self.sameLanguage($0.language, sub.language) }) {
                self.activateSubtitle(next, auto: true)
                return
            }
            self.cues = loaded
            self.updateSubtitle(at: self.currentSeconds())
        }
    }

    private func updateSubtitle(at time: TimeInterval) {
        let t = time - subtitleDelay
        let text = (cues.isEmpty || !time.isFinite) ? nil : cues.first { t >= $0.start && t < $0.end }?.text
        if text != subtitleText { subtitleText = text }
    }

    // MARK: Failover and end of item

    /// Mid-playback failure: mark the server bad and continue on the next one at the same position.
    private func failover() {
        guard let current = source, episode != nil, !endHandled else { return }
        endHandled = true
        let resume = position
        let upTo = sources.firstIndex(where: { $0.id == current.id }).map { $0 + 1 } ?? 0
        let tried = Set(sources.prefix(upTo).map(\.id)).union([current.id])
        playTask?.cancel()
        state = .resolving
        playTask = Task { [weak self] in
            guard let self else { return }
            await self.health.failure(current.server)
            do { try await self.startProgressive(resume: resume, tried: tried, grace: false) }
            catch is CancellationError {}
            catch { self.state = .failed("Playback failed on every server.") }
        }
    }

    private func didFinish() {
        guard !endHandled else { return }
        endHandled = true
        if let episode { progress.markWatched(pkey(episode.id)) }
        if autoPlayNext, let next = nextEpisode {
            play(next)
        } else {
            state = .paused
        }
    }

    // MARK: Time, progress, state sync

    private func startTicker() {
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func tick() {
        guard state == .playing || state == .paused else { return }

        switch player.state {
        case .ended: didFinish(); return
        case .error: failover(); return
        case .playing: if state != .playing { state = .playing }
        case .paused: if state != .paused { state = .paused }
        default: break   // buffering / opening: keep the current state
        }

        let now = currentSeconds()
        if Date() >= seekHoldUntil, now.isFinite, abs(now - position) >= 0.5 { position = now }
        let length = mediaLength()
        if length > 0, abs(length - duration) >= 0.5 { duration = length }
        if duration > 0, let ep = episode, skipLookupFor != ep.id { beginSkipLookup(for: ep) }

        if !isBackgrounded {   // nothing is drawn in the background; skip the UI-only work
            updateSubtitle(at: now)
            refreshAudioTracks()
            refreshEmbeddedSubtitles()
        }
        saveProgress(force: false)

        // Warm the next episode's stream list so auto-advance starts instantly.
        if duration > 0, duration - position < 90, let next = nextEpisode, prefetchedFor != next.id {
            prefetchedFor = next.id
            let client = self.client
            Task.detached { _ = try? await client.streams(for: next) }
        }
    }

    private func saveProgress(force: Bool) {
        guard let episode, duration > 0 else { return }
        if force || abs(position - lastSavedPosition) >= 5 {
            progress.save(id: pkey(episode.id), position: position, duration: duration)
            lastSavedPosition = position
        }
    }
}


/// Audio / subtitle language picks per title, keyed by the show's meta id. Local to this device.
/// A title's own pick wins; titles without one fall back to the global last pick.
final class TrackPreferenceStore: @unchecked Sendable {
    static let shared = TrackPreferenceStore()

    struct Entry: Codable {
        var audio: String?
        var subtitle: String?   // "" means subtitles off
        var updated: Date
    }

    private static let maxEntries = 300
    private let defaults = UserDefaults.standard
    private let key = "qrmzi.trackPrefs.v1"
    private let lock = NSLock()
    private var entries: [String: Entry]

    private init() {
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        } else {
            entries = [:]
        }
    }

    func audio(for id: String) -> String? { lock.lock(); defer { lock.unlock() }; return entries[id]?.audio }
    func subtitle(for id: String) -> String? { lock.lock(); defer { lock.unlock() }; return entries[id]?.subtitle }
    func has(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return entries[id] != nil }

    func setAudio(_ value: String, for id: String) { update(id) { $0.audio = value } }
    func setSubtitle(_ value: String, for id: String) { update(id) { $0.subtitle = value } }

    func clear(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        entries[id] = nil
        persistLocked()
    }

    private func update(_ id: String, _ change: (inout Entry) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var e = entries[id] ?? Entry(audio: nil, subtitle: nil, updated: Date())
        change(&e)
        e.updated = Date()
        entries[id] = e
        persistLocked()
    }

    private func persistLocked() {
        if entries.count > Self.maxEntries {
            let oldest = entries.sorted { $0.value.updated < $1.value.updated }.prefix(entries.count - Self.maxEntries)
            for (k, _) in oldest { entries[k] = nil }
        }
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
}
