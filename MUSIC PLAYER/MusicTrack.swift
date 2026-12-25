//
//  MusicTrack.swift
//  Grim
//
//  Created by rs on 16/10/2026.
//


//
//  MusicCore.swift
//  Music tab: model, scanner, library and AVPlayer engine.
//

import SwiftUI
import UIKit
import Combine
import AVFoundation
import MediaPlayer
import CryptoKit

// MARK: - Model

extension Notification.Name {
    /// userInfo: "url": URL (track to play), "queue": [URL] (optional playlist)
    static let playInMusicTab = Notification.Name("playInMusicTab")
}

struct MusicTrack: Identifiable, Hashable {
    let url: URL
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var loaded: Bool = false

    var id: URL { url }
    var subtitle: String {
        let a = artist.isEmpty ? "Unknown Artist" : artist
        return duration > 0 ? "\(a) · \(musicTime(duration))" : a
    }
}

func musicTime(_ s: Double) -> String {
    guard s.isFinite, s >= 0 else { return "0:00" }
    let t = Int(s)
    return String(format: "%d:%02d", t / 60, t % 60)
}

// MARK: - Scanner + metadata

enum MusicScanner {
    static let exts: Set<String> = ["mp3", "m4a", "aac", "wav", "flac", "aiff", "aif", "caf"]

    static func scan() -> [URL] {
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let en = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [URL] = []
        for case let u as URL in en where exts.contains(u.pathExtension.lowercased()) { out.append(u) }
        return out
    }

    static func loadMetadata(_ url: URL) async -> MusicTrack {
        let asset = AVURLAsset(url: url)
        var title = url.deletingPathExtension().lastPathComponent
        var artist = "", album = ""
        var dur = 0.0
        if let d = try? await asset.load(.duration), d.seconds.isFinite { dur = d.seconds }
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey else { continue }
                let value = try? await item.load(.stringValue)
                guard let v = value, !v.isEmpty else { continue }
                switch key {
                case .commonKeyTitle:     title = v
                case .commonKeyArtist:    artist = v
                case .commonKeyAlbumName: album = v
                default: break
                }
            }
        }
        return MusicTrack(url: url, title: title, artist: artist, album: album, duration: dur, loaded: true)
    }
}

/// On-disk cover cache: `Library/Caches/.MusicArtwork/` (hidden, not scanned as music,
/// excluded from backups, safe for iOS to purge). `<key>.jpg` = cover, `<key>.none` = "file has no cover".
nonisolated enum ArtworkDisk {
    enum Entry { case image(UIImage), noCover, absent }

    /// Total bytes currently cached.
    static func size() -> Int64 {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    static let dir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        var d = base.appendingPathComponent(".MusicArtwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? d.setResourceValues(v)
        return d
    }()

    /// Drive: stable per file id. Local: name + size + modified date (survives container-path changes,
    /// and a replaced file gets a fresh key).
    static func key(for url: URL) -> String {
        var s: String
        if DriveStream.isStream(url) {
            s = "drive|" + url.path
        } else {
            let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = v?.fileSize ?? 0
            let mod = Int(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)
            s = "local|\(url.lastPathComponent)|\(size)|\(mod)"
            // Read again once: older versions missed some FLAC covers and saved that there was none.
            if url.pathExtension.lowercased() == "flac" { s += "|2" }
        }
        return SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func read(_ key: String) -> Entry {
        let jpg = dir.appendingPathComponent(key + ".jpg")
        if let img = UIImage(contentsOfFile: jpg.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: jpg.path) // LRU touch
            return .image(img)
        }
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent(key + ".none").path) { return .noCover }
        return .absent
    }

    static func write(_ key: String, image: UIImage?) {
        if let image, let data = image.jpegData(compressionQuality: 0.85) {
            try? data.write(to: dir.appendingPathComponent(key + ".jpg"), options: .atomic)
        } else if image == nil {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(key + ".none").path, contents: nil)
        }
    }

    /// Keeps the folder under `maxBytes`, deleting least-recently-used files first.
    static func prune(maxBytes: Int = 150_000_000) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
        var items = files.map { u -> (URL, Int, Date) in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return (u, v?.fileSize ?? 0, v?.contentModificationDate ?? .distantPast)
        }
        var total = items.reduce(0) { $0 + $1.1 }
        guard total > maxBytes else { return }
        items.sort { $0.2 < $1.2 }
        for (u, size, _) in items where total > maxBytes * 3 / 4 {
            try? FileManager.default.removeItem(at: u)
            total -= size
        }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}

actor MusicArtworkStore {
    static let shared = MusicArtworkStore()
    private init() { Task.detached(priority: .utility) { ArtworkDisk.prune() } }

    func clearDiskCache() { cache.removeAll(); misses.removeAll(); ArtworkDisk.clear() }

    /// Called after the tag editor rewrites a file.
    func forget(_ url: URL) { cache[url] = nil; misses.remove(url) }

    private var cache: [URL: UIImage] = [:]
    private var misses: Set<URL> = []
    private var inflight: [URL: Task<UIImage?, Never>] = [:]

    // Drive covers cost a network round-trip each, so only a few run at once.
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let maxStreams = 3

    func image(for url: URL) async -> UIImage? {
        if let i = cache[url] { return i }
        if misses.contains(url) { return nil }
        if let t = inflight[url] { return await t.value }
        let task = Task<UIImage?, Never> { await self.fetch(url) }
        inflight[url] = task
        let img = await task.value
        inflight[url] = nil
        return img
    }

    private func fetch(_ url: URL) async -> UIImage? {
        let key = ArtworkDisk.key(for: url)

        // 1) Disk cache — no network, no tag parsing.
        switch ArtworkDisk.read(key) {
        case .image(let img):
            let ready = await img.byPreparingForDisplay() ?? img
            remember(ready, for: url)
            return ready
        case .noCover:
            misses.insert(url)
            return nil
        case .absent:
            break
        }

        // 2) Extract (Drive streams are throttled), then persist.
        let isStream = DriveStream.isStream(url)
        if isStream { await acquire() }
        defer { if isStream { release() } }

        let (img, definitive) = await Self.extract(url)
        if let img {
            remember(img, for: url)
            ArtworkDisk.write(key, image: img)
        } else if definitive {
            misses.insert(url)      // transient failures (offline / token) are retried later
            ArtworkDisk.write(key, image: nil)
        }
        return img
    }

    private func remember(_ img: UIImage, for url: URL) {
        if cache.count > 150 { cache.removeAll() }
        cache[url] = img
    }

    private func acquire() async {
        if running < maxStreams { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }

    /// Returns the cover (if any) and whether a nil result is final ("this file has no cover").
    private static func extract(_ url: URL) async -> (UIImage?, Bool) {
        let isStream = DriveStream.isStream(url)
        // Local ID3 / FLAC: read the cover straight from the tag (AVFoundation can't see FLAC pictures).
        if !isStream, let data = MusicTagCodec.embeddedArtwork(url), let img = UIImage(data: data) {
            let target = CGSize(width: 700, height: 700 * img.size.height / max(img.size.width, 1))
            return (await img.byPreparingThumbnail(ofSize: target) ?? img, true)
        }
        // Drive streams need the bearer header, so they go through DriveStream.asset.
        let asset = isStream ? await DriveStream.asset(for: url) : AVURLAsset(url: url)
        guard let items = try? await asset.load(.commonMetadata) else { return (nil, !isStream) }
        guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first,
              let data = try? await item.load(.dataValue),
              let img = UIImage(data: data) else { return (nil, true) }
        let target = CGSize(width: 700, height: 700 * img.size.height / max(img.size.width, 1))
        return (await img.byPreparingThumbnail(ofSize: target) ?? img, true)
    }
}

// MARK: - Library

@MainActor
final class MusicLibrary: ObservableObject {
    static let shared = MusicLibrary()

    @Published private(set) var tracks: [MusicTrack] = []
    @Published private(set) var isLoading = false
    private var known: [URL: MusicTrack] = [:]

    func reload() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        let urls = await Task.detached { MusicScanner.scan() }.value
        let urlSet = Set(urls)
        known = known.filter { urlSet.contains($0.key) }

        let basic = urls.map { u in
            known[u] ?? MusicTrack(url: u, title: u.deletingPathExtension().lastPathComponent,
                                   artist: "", album: "", duration: 0)
        }
        tracks = Self.sorted(basic)

        let missing = basic.filter { !$0.loaded }.map(\.url)
        guard !missing.isEmpty else { return }

        await withTaskGroup(of: MusicTrack.self) { group in
            for u in missing { group.addTask { await MusicScanner.loadMetadata(u) } }
            for await t in group {
                known[t.url] = t
                if let i = tracks.firstIndex(where: { $0.url == t.url }) { tracks[i] = t }
            }
        }
        tracks = Self.sorted(tracks)
    }

    /// Drops the cached metadata for one file and rescans (after the tag editor saved it).
    func refresh(_ url: URL) async {
        known[url] = nil
        await reload()
    }

    private static func sorted(_ list: [MusicTrack]) -> [MusicTrack] {
        list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}

// MARK: - Engine

/// Separate object so per-tick time updates don't re-render the song list.
final class MusicProgress: ObservableObject {
    @Published var time: Double = 0
    @Published var duration: Double = 0
}

@MainActor
final class MusicPlayerEngine: ObservableObject {
    static let shared = MusicPlayerEngine()

    enum RepeatMode {
        case off, all, one
        var next: RepeatMode { switch self { case .off: return .all; case .all: return .one; case .one: return .off } }
        var icon: String { self == .one ? "repeat.1" : "repeat" }
    }

    @Published private(set) var current: MusicTrack?
    @Published private(set) var isPlaying = false
    @Published private(set) var queue: [MusicTrack] = []
    @Published private(set) var shuffle = false
    @Published var repeatMode: RepeatMode = .off
    let progress = MusicProgress()

    private let player = AVPlayer()
    private var index = 0
    private var source: [MusicTrack] = []
    private var endObserver: NSObjectProtocol?
    private var artworkTask: Task<Void, Never>?
    private var itemTask: Task<Void, Never>?
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var wasPlayingBeforeInterruption = false
    /// What the person asked for (Play / Pause / Stop), as opposed to what AVPlayer is doing right now.
    /// Lets the player recover when the system pauses it behind our back (screen lock / backgrounding).
    private var wantsPlaying = false
    private var interrupted = false
    private var statusObservation: NSKeyValueObservation?

    private init() {
        player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            let s = t.seconds
            MainActor.assumeIsolated { self?.tick(s) }
        }

        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optRaw = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            let began = raw == AVAudioSession.InterruptionType.began.rawValue
            let shouldResume = optRaw.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            MainActor.assumeIsolated {
                guard let self else { return }
                if began {
                    // An interruption for an app that wasn't playing (e.g. it was suspended) changes nothing.
                    guard self.isPlaying || self.wantsPlaying else { return }
                    self.interrupted = true
                    self.wasPlayingBeforeInterruption = self.wantsPlaying
                    self.isPlaying = false
                    self.updateNowPlaying()
                } else {
                    let was = self.wasPlayingBeforeInterruption
                    self.interrupted = false
                    self.wasPlayingBeforeInterruption = false
                    if shouldResume, was {
                        // Only if this player was the one playing (not paused because a Sources song took over).
                        self.resume()
                    } else if was {
                        self.wantsPlaying = false     // e.g. a call that ended without "resume": stay paused
                    }
                }
            }
        }

        // Headphones / Bluetooth disconnected: AVPlayer pauses itself. Treat it as the person pausing,
        // so nothing below restarts the song through the speaker.
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated { self?.pause() }
        }

        // Screen lock / app switch: if iOS paused the player while the person still wants music, restart it.
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keepPlayingIfWanted() }
            }
        }

        // Keep the play / pause state honest when the system pauses or resumes the player itself.
        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.playerStatusChanged() }
            }
        }

        setupRemoteCommands()
    }

    // MARK: Public API

    /// Position of the playing song inside `queue` (Up Next shows what follows it).
    var currentIndex: Int { index }

    /// Songs on either side of the playing one, following Repeat; nil at the ends.
    var nextIndex: Int? {
        if index + 1 < queue.count { return index + 1 }
        return repeatMode == .all && queue.count > 1 ? 0 : nil
    }
    var previousIndex: Int? {
        if index > 0, index - 1 < queue.count { return index - 1 }
        return repeatMode == .all && queue.count > 1 ? queue.count - 1 : nil
    }

    func play(_ track: MusicTrack, in list: [MusicTrack]) {
        source = list
        rebuildQueue(startWith: track)
        start(at: queue.firstIndex { $0.id == track.id } ?? 0)
    }

    /// Up Next: jump straight to a queued song, keeping the rest of the queue.
    func jump(toQueueIndex i: Int) {
        guard queue.indices.contains(i) else { return }
        start(at: i)
    }

    func playShuffled(_ list: [MusicTrack]) {
        guard let first = list.randomElement() else { return }
        shuffle = true
        source = list
        rebuildQueue(startWith: first)
        start(at: 0)
    }

    func toggle() { isPlaying ? pause() : resume() }

    /// Kills playback: clears the current song, queue and lock-screen info (hides the floating mini player).
    func stop() {
        itemTask?.cancel()
        artworkTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let o = endObserver { NotificationCenter.default.removeObserver(o); endObserver = nil }
        current = nil
        isPlaying = false
        wantsPlaying = false
        queue = []
        source = []
        index = 0
        nowPlayingArtwork = nil
        progress.time = 0
        progress.duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func pause() {
        wantsPlaying = false
        player.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func resume() {
        guard current != nil else { return }
        stopEnginePlayback()
        activateSession()
        wantsPlaying = true
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    func next() { advance(auto: false) }

    func previous() {
        if progress.time > 3 || index == 0 {
            if index == 0, repeatMode == .all, progress.time <= 3, !queue.isEmpty { start(at: queue.count - 1) }
            else { seek(to: 0) }
        } else {
            start(at: index - 1)
        }
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        progress.time = seconds
        updateNowPlaying()
    }

    func setShuffle(_ on: Bool) {
        shuffle = on
        let cur = current
        rebuildQueue(startWith: cur)
        index = cur.flatMap { c in queue.firstIndex { $0.id == c.id } } ?? 0
    }

    func playNext(_ track: MusicTrack) {
        guard current != nil else { play(track, in: [track]); return }
        queue.insert(track, at: min(index + 1, queue.count))
        if let ci = source.firstIndex(where: { $0.id == current?.id }) {
            source.insert(track, at: min(ci + 1, source.count))
        } else { source.append(track) }
    }

    func addToQueue(_ track: MusicTrack) {
        guard current != nil else { play(track, in: [track]); return }
        queue.append(track)
        source.append(track)
    }

    /// Pushes edited tags (title / artist / album) into the playing track, queue and lock screen.
    func replace(_ track: MusicTrack) {
        if current?.id == track.id { current = track; updateNowPlaying() }
        for i in queue.indices where queue[i].id == track.id { queue[i] = track }
        for i in source.indices where source[i].id == track.id { source[i] = track }
    }

    // MARK: Internals

    private func rebuildQueue(startWith track: MusicTrack?) {
        if shuffle {
            var rest = source.filter { $0.id != track?.id }
            rest.shuffle()
            queue = (track.map { [$0] } ?? []) + rest
        } else {
            queue = source
        }
    }

    private func start(at i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        let track = queue[i]
        current = track
        MusicHistoryStore.shared.record(track)   // Recently Played / Daily Mix (MusicHome.swift)
        stopEnginePlayback()

        activateSession()
        wantsPlaying = true
        isPlaying = true
        progress.time = 0
        progress.duration = track.duration

        // Local files play straight away; Drive streams need a bearer-authenticated
        // asset, which is built asynchronously (token may need refreshing).
        itemTask?.cancel()
        if DriveStream.isStream(track.url) {
            player.pause()
            player.replaceCurrentItem(with: nil)
            itemTask = Task { [weak self] in
                let asset = await DriveStream.asset(for: track.url)
                guard !Task.isCancelled, let self, self.current?.id == track.id else { return }
                self.attach(AVPlayerItem(asset: asset))
            }
        } else {
            attach(AVPlayerItem(url: track.url))
        }

        nowPlayingArtwork = nil
        updateNowPlaying()
        CarLink.shared.playing(.track(track))
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            let img = await MusicArtworkStore.shared.image(for: track.url)
            guard !Task.isCancelled, let self, self.current?.id == track.id, let img else { return }
            self.nowPlayingArtwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            self.updateNowPlaying()
        }
    }

    /// A Sources (Engine) song stops when a library song starts, so the two never play together
    /// (the Engine already pauses this player when it starts).
    private func stopEnginePlayback() {
        if EnginePlayerState.shared.currentTrack != nil { MediaEnginePlaybackRegistry.shared.stop() }
    }

    private func attach(_ item: AVPlayerItem) {
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackEnded() }
        }
        player.replaceCurrentItem(with: item)
        player.play()
    }

    private func trackEnded() {
        if repeatMode == .one {
            seek(to: 0)
            player.play()
            isPlaying = true
        } else {
            advance(auto: true)
        }
    }

    private func advance(auto: Bool) {
        if index + 1 < queue.count {
            start(at: index + 1)
        } else if repeatMode == .all, !queue.isEmpty {
            start(at: 0)
        } else {
            player.pause()
            seek(to: 0)
            wantsPlaying = false
            isPlaying = false
            updateNowPlaying()
        }
    }

    private func tick(_ seconds: Double) {
        if seconds.isFinite { progress.time = seconds }
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0, abs(d - progress.duration) > 0.5 {
            progress.duration = d
        }
    }

    /// The app's ONE audio-session setup (EngineAudioSession.swift: `.playback` + `.moviePlayback`).
    /// This used to set `.playback` + `.default` here, while the browser / Sources set `.moviePlayback`
    /// when the app went to the background (screen lock). Each switch reconfigured the live session
    /// under AVPlayer, which is the stop → play stutter on lock. Same mode everywhere = nothing to switch.
    private func activateSession() {
        AppAudioSession.activate(force: true)
    }

    /// Reflects pauses / resumes the system made itself (not ones we asked for).
    private func playerStatusChanged() {
        guard current != nil, player.currentItem != nil else { return }   // Drive stream still attaching
        switch player.timeControlStatus {
        case .playing:
            if !isPlaying { isPlaying = true; updateNowPlaying() }
        case .paused:
            if isPlaying, !wantsPlaying || interrupted { isPlaying = false; updateNowPlaying() }
        default:
            break   // buffering: keep showing the person's intent
        }
    }

    /// iOS can pause AVPlayer while the screen locks / the app backgrounds (another part of the app
    /// grabbing the audio session for a moment). If the person still wants music and nothing is
    /// interrupting (call, alarm, Siri), start it again — a few times, as the pause can land late.
    private func keepPlayingIfWanted() {
        for delay in [0.3, 1.0, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.wantsPlaying, !self.interrupted,
                      self.current != nil, self.player.currentItem != nil,
                      self.player.timeControlStatus == .paused,
                      EnginePlayerState.shared.currentTrack == nil else { return }
                self.activateSession()
                self.player.play()
                self.isPlaying = true
                self.updateNowPlaying()
            }
        }
    }

    // MARK: Lock screen / Control Center

    private func updateNowPlaying() {
        guard let c = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: c.title,
            MPMediaItemPropertyArtist: c.artist,
            MPMediaItemPropertyAlbumTitle: c.album,
            MPMediaItemPropertyPlaybackDuration: progress.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: progress.time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let a = nowPlayingArtwork { info[MPMediaItemPropertyArtwork] = a }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.previous() }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let pos = e.positionTime
            Task { @MainActor in self?.seek(to: pos) }
            return .success
        }
    }
}
