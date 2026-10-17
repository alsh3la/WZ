import AVFoundation
import MobileVLCKit
import Observation

/// One selectable audio track of the current stream (language / channel variants).
public struct StreamAudioTrack: Identifiable, Hashable, Sendable {
    /// VLC's audio track index (what `currentAudioTrackIndex` takes).
    public let id: Int
    public let title: String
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
    /// True while subtitle add-ons are still being asked.
    public private(set) var subtitlesLoading = false
    /// Audio tracks of the playing stream (empty until it is ready, or when it has a single track).
    public private(set) var audioTracks: [StreamAudioTrack] = []
    public private(set) var selectedAudioID: Int?

    public let player = VLCMediaPlayer()
    public let progress: ProgressStore

    /// Every episode of the title being played (empty for a single movie).
    public var episodes: [Episode] { queue }

    public var nextEpisode: Episode? {
        guard let episode, let i = queue.firstIndex(where: { $0.id == episode.id }), i + 1 < queue.count else { return nil }
        return queue[i + 1]
    }

    private let client: QrmziClient
    private let health = SourceHealth()
    @ObservationIgnored private var queue: [Episode] = []
    @ObservationIgnored private var playTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var lastSavedPosition: TimeInterval = 0
    @ObservationIgnored private var prefetchedFor: String?
    @ObservationIgnored private var seekHoldUntil = Date.distantPast
    @ObservationIgnored private var endHandled = false
    @ObservationIgnored private var cues: [SSubtitleCue] = []
    @ObservationIgnored private var subtitleFetchTask: Task<Void, Never>?
    @ObservationIgnored private var subtitleLoadTask: Task<Void, Never>?
    @ObservationIgnored private var audioPrefApplied = false
    private static let subtitleLanguageKey = "qrmzi.subtitle.language"
    private static let audioLanguageKey = "qrmzi.audio.language"

    public init(client: QrmziClient = .shared, progress: ProgressStore = ProgressStore()) {
        self.client = client
        self.progress = progress
        startTicker()
    }

    /// Call once at app start (or before first playback).
    public static func configureAudioSession() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    // MARK: Controls

    /// `queue` is the episode list used for next/auto-advance (pass `SeriesDetail.episodes`).
    /// `startAt` overrides the saved resume position.
    public func play(_ episode: Episode, queue: [Episode]? = nil, startAt: TimeInterval? = nil) {
        if let queue { self.queue = queue }
        saveProgress(force: true)
        playTask?.cancel()
        player.stop()   // don't keep the old episode playing while the new one resolves

        self.episode = episode
        source = nil
        sources = []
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
    public func switchSource(_ candidate: StreamSource) {
        guard episode != nil else { return }
        let resume = position
        let previous = source
        playTask?.cancel()
        playTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.startFirstWorking([candidate], resume: resume) }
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
        saveProgress(force: true)
        player.stop()
        episode = nil
        source = nil
        sources = []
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
        do {
            let found = try await client.streams(for: episode)
            try Task.checkCancellation()
            let ranked = await StreamRanker.rank(found, health: health)
            sources = ranked
            offerSubtitles(embedded: found.flatMap(\.subtitles), for: episode)
            let resume = startAt ?? progress.resumePosition(for: episode.id)
            try await startFirstWorking(ranked, resume: resume)
        } catch is CancellationError {
            // superseded by a newer play()
        } catch {
            state = .failed(error.localizedDescription)
        }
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
        var sought = resume <= 5
        while Date() < deadline {
            if Task.isCancelled { return false }
            if player.state == .error { return false }
            if player.isPlaying, currentSeconds() > 0.3 {
                if !sought, mediaLength() > 0 {
                    player.time = VLCTime(int: Int32(min(resume * 1000, Double(Int32.max))))
                    sought = true
                } else if player.videoSize.width > 0, player.videoSize.height > 0 {
                    return true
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
    }

    private func clearAudio() {
        audioTracks = []
        selectedAudioID = nil
        audioPrefApplied = false
    }

    /// "Track 1 - [English]" -> "English".
    private static func cleanTrackName(_ raw: String) -> String {
        if let open = raw.firstIndex(of: "["), let close = raw.lastIndex(of: "]"), open < close {
            let inner = raw[raw.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            if !inner.isEmpty { return inner }
        }
        return raw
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
            if let pref = UserDefaults.standard.string(forKey: Self.audioLanguageKey), !pref.isEmpty,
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
        UserDefaults.standard.set(sub?.language.lowercased() ?? "", forKey: Self.subtitleLanguageKey)
        activateSubtitle(sub, auto: false)
    }

    private func resetSubtitles() {
        subtitleFetchTask?.cancel()
        subtitleLoadTask?.cancel()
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

    private func addTracks(_ new: [Subtitle]) {
        var seen = Set(subtitleTracks.map(\.id))
        let fresh = new.filter { seen.insert($0.id).inserted }
        guard !fresh.isEmpty else { return }
        subtitleTracks += fresh
        guard selectedSubtitle == nil,
              let pref = UserDefaults.standard.string(forKey: Self.subtitleLanguageKey), !pref.isEmpty,
              let match = subtitleTracks.first(where: { $0.language.lowercased() == pref }) else { return }
        activateSubtitle(match, auto: true)
    }

    private func activateSubtitle(_ sub: Subtitle?, auto: Bool) {
        subtitleLoadTask?.cancel()
        selectedSubtitle = sub
        cues = []
        subtitleText = nil
        guard let sub else { return }
        subtitleLoadTask = Task { [weak self] in
            let loaded = await SubtitleLoader.shared.cues(for: sub)
            guard let self, !Task.isCancelled, self.selectedSubtitle?.id == sub.id else { return }
            // Unusable file (zip, bad link): an auto-pick moves on to the next track in that language.
            if loaded.isEmpty, auto,
               let i = self.subtitleTracks.firstIndex(where: { $0.id == sub.id }),
               let next = self.subtitleTracks[(i + 1)...].first(where: { $0.language.lowercased() == sub.language.lowercased() }) {
                self.activateSubtitle(next, auto: true)
                return
            }
            self.cues = loaded
            self.updateSubtitle(at: self.currentSeconds())
        }
    }

    private func updateSubtitle(at time: TimeInterval) {
        let text = (cues.isEmpty || !time.isFinite) ? nil : cues.first { time >= $0.start && time < $0.end }?.text
        if text != subtitleText { subtitleText = text }
    }

    // MARK: Failover and end of item

    /// Mid-playback failure: mark the server bad and continue on the next one at the same position.
    private func failover() {
        guard let current = source, episode != nil, !endHandled else { return }
        endHandled = true
        let resume = position
        let rest = Array(sources.drop(while: { $0.id != current.id }).dropFirst())
        playTask?.cancel()
        state = .resolving
        playTask = Task { [weak self] in
            guard let self else { return }
            await self.health.failure(current.server)
            do { try await self.startFirstWorking(rest, resume: resume) }
            catch is CancellationError {}
            catch { self.state = .failed("Playback failed on every server.") }
        }
    }

    private func didFinish() {
        guard !endHandled else { return }
        endHandled = true
        if let episode { progress.markWatched(episode.id) }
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

        updateSubtitle(at: now)
        refreshAudioTracks()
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
            progress.save(id: episode.id, position: position, duration: duration)
            lastSavedPosition = position
        }
    }
}
