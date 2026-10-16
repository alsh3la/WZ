//
//  MusicTrack.swift
//  Wz
//
//  Created by rs on 11/10/2026.
//


//
//  MusicPlayer.swift
//  Music tab: library of audio files in Documents + full player.
//
//  - Scans Documents (incl. Downloads/, Imported/ …) for audio files
//  - AVPlayer engine that survives tab switches (singleton)
//  - Background audio, lock-screen / Control Center controls, artwork
//  - Shuffle, repeat (off / all / one), seek, Play Next, Add to Queue
//  - Sources (Music Engine) UI — hub, search, tracklists, mini player and a
//    Now Playing clone — merged in at the bottom of this file
//

import SwiftUI
import UIKit
import Combine
import AVFoundation
import MediaPlayer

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

private func musicTime(_ s: Double) -> String {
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

actor MusicArtworkStore {
    static let shared = MusicArtworkStore()
    private var cache: [URL: UIImage] = [:]
    private var misses: Set<URL> = []

    func image(for url: URL) async -> UIImage? {
        if let i = cache[url] { return i }
        if misses.contains(url) { return nil }
        let img = await Self.extract(url)
        if let img {
            if cache.count > 150 { cache.removeAll() }
            cache[url] = img
        } else { misses.insert(url) }
        return img
    }

    private static func extract(_ url: URL) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.commonMetadata),
              let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first,
              let data = try? await item.load(.dataValue),
              let img = UIImage(data: data) else { return nil }
        let target = CGSize(width: 700, height: 700 * img.size.height / max(img.size.width, 1))
        return await img.byPreparingThumbnail(ofSize: target) ?? img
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
    private var nowPlayingArtwork: MPMediaItemArtwork?

    private init() {
        player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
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
                if began { self.isPlaying = false; self.updateNowPlaying() }
                else if shouldResume { self.resume() }
            }
        }

        setupRemoteCommands()
    }

    // MARK: Public API

    func play(_ track: MusicTrack, in list: [MusicTrack]) {
        source = list
        rebuildQueue(startWith: track)
        start(at: queue.firstIndex { $0.id == track.id } ?? 0)
    }

    func playShuffled(_ list: [MusicTrack]) {
        guard let first = list.randomElement() else { return }
        shuffle = true
        source = list
        rebuildQueue(startWith: first)
        start(at: 0)
    }

    func toggle() { isPlaying ? pause() : resume() }

    func pause() {
        player.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func resume() {
        guard current != nil else { return }
        activateSession()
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

        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        let item = AVPlayerItem(url: track.url)
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackEnded() }
        }
        player.replaceCurrentItem(with: item)

        activateSession()
        player.play()
        isPlaying = true
        progress.time = 0
        progress.duration = track.duration

        nowPlayingArtwork = nil
        updateNowPlaying()
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            let img = await MusicArtworkStore.shared.image(for: track.url)
            guard !Task.isCancelled, let self, self.current?.id == track.id, let img else { return }
            self.nowPlayingArtwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            self.updateNowPlaying()
        }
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

    private func activateSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default)
        try? s.setActive(true)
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

// MARK: - Artwork view

struct MusicArtworkView: View {
    let url: URL?
    var side: CGFloat? = nil          // nil = square, fills width
    var corner: CGFloat = 12
    var iconSize: CGFloat = 19

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let side { Color.clear.frame(width: side, height: side) }
            else { Color.clear.aspectRatio(1, contentMode: .fit) }
        }
        .overlay {
            ZStack {
                LibraryTheme.tile
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: iconSize, weight: .medium))
                        .foregroundColor(LibraryTheme.accentSoft)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .task(id: url) {
            guard let url else { image = nil; return }
            image = await MusicArtworkStore.shared.image(for: url)
        }
    }
}

// MARK: - Music tab

struct MusicView: View {
    var bottomInset: CGFloat = 0
    /// Shows the Sources menu (Browse / Add Source). MusicHubViewController
    /// passes `false` because it already provides its own Local | Sources switch.
    var showsSourcesEntry: Bool = true

    @ObservedObject private var library = MusicLibrary.shared
    @ObservedObject private var player = MusicPlayerEngine.shared

    @State private var query = ""
    @State private var showNowPlaying = false
    @State private var sourcesDestination: SourcesDestination?
    @State private var pinned: [EngineTracklist] = EnginePinnedTracklistsStore.shared.pinnedTracklists
    @State private var openTracklist: EngineTracklist?
    @AppStorage("music.pinnedCollapsed") private var pinnedCollapsed = false

    private enum SourcesDestination: String, Identifiable {
        case browse, add
        var id: String { rawValue }
    }

    private var shown: [MusicTrack] {
        guard !query.isEmpty else { return library.tracks }
        return library.tracks.filter {
            $0.title.localizedCaseInsensitiveContains(query)
            || $0.artist.localizedCaseInsensitiveContains(query)
            || $0.album.localizedCaseInsensitiveContains(query)
        }
    }

    /// Pinned albums / playlists from Sources, filtered by the search field.
    private var shownPinned: [EngineTracklist] {
        guard !query.isEmpty else { return pinned }
        return pinned.filter {
            $0.title.localizedCaseInsensitiveContains(query)
            || ($0.subtitle ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            header
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

            if !shownPinned.isEmpty {
                pinnedHeader
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 30, bottom: 4, trailing: 30))

                if !pinnedCollapsed {
                    ForEach(shownPinned) { tracklist in
                        Button { openTracklist = tracklist } label: { pinnedRow(tracklist) }
                            .buttonStyle(.plain)
                            .listRowBackground(LibraryRowBackground())
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                            .contextMenu {
                                Button(role: .destructive) {
                                    EnginePinnedTracklistsStore.shared.unpin(tracklist)
                                } label: { Label("Unpin", systemImage: "pin.slash") }
                            }
                    }
                }

                if !shown.isEmpty {
                    Text("LOCAL")
                        .font(.system(size: 12, weight: .semibold))
                        .tracking(0.6)
                        .foregroundColor(LibraryTheme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 12, leading: 30, bottom: 4, trailing: 30))
                }
            }

            ForEach(shown) { track in
                Button { player.play(track, in: shown) } label: { row(track) }
                    .buttonStyle(.plain)
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                    .contextMenu {
                        Button { player.playNext(track) } label: { Label("Play Next", systemImage: "text.insert") }
                        Button { player.addToQueue(track) } label: { Label("Add to Queue", systemImage: "text.append") }
                        ShareLink(item: track.url)
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .libraryBackground()
        .overlay { if shown.isEmpty { emptyState } }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if player.current != nil { miniPlayer }
                Color.clear.frame(height: bottomInset)
            }
        }
        .task { await library.reload() }
        .refreshable { await library.reload() }
        .onReceive(NotificationCenter.default.publisher(for: .blobStoreDidAddFile)) { _ in
            Task { await library.reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("FileDownloaded"))) { _ in
            Task { await library.reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .enginePinnedTracklistsChanged)) { _ in
            pinned = EnginePinnedTracklistsStore.shared.pinnedTracklists
        }
        .sheet(item: $openTracklist) { tracklist in
            EngineTracklistHost(tracklist: tracklist)
                .ignoresSafeArea()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showNowPlaying) {
            MusicNowPlayingView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(34)
                .presentationBackground(Color.black)
        }
        .fullScreenCover(item: $sourcesDestination) { destination in
            EngineSourcesHost(startAtAdd: destination == .add)
                .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            LibraryHeader(eyebrow: "Listen · Library", title: "Music")

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundColor(LibraryTheme.secondary)
                TextField("", text: $query, prompt: Text("Search songs, artists").foregroundColor(LibraryTheme.secondary))
                    .foregroundColor(.white)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(LibraryTheme.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .libraryCard(corner: 16)

            HStack(spacing: 10) {
                Button {
                    if let f = shown.first { player.setShuffle(false); player.play(f, in: shown) }
                } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 22).padding(.vertical, 11)
                        .background(Capsule().fill(LibraryTheme.accent))
                }
                Button { player.playShuffled(shown) } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 22).padding(.vertical, 11)
                        .background(Capsule().fill(LibraryTheme.card))
                        .overlay(Capsule().stroke(LibraryTheme.stroke, lineWidth: 1))
                }
                Spacer()
                Text("\(shown.count) song\(shown.count == 1 ? "" : "s")")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(0.6)
                    .foregroundColor(LibraryTheme.secondary)
            }
            .buttonStyle(.plain)
            .disabled(shown.isEmpty)

            if showsSourcesEntry { sourcesMenu }
        }
    }

    private var pinnedHeader: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) { pinnedCollapsed.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "pin.fill").font(.system(size: 11, weight: .bold))
                Text("PINNED FROM SOURCES")
                    .font(.system(size: 12, weight: .semibold)).tracking(0.6)
                Text("\(shownPinned.count)")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(pinnedCollapsed ? -90 : 0))
            }
            .foregroundColor(LibraryTheme.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pinnedRow(_ t: EngineTracklist) -> some View {
        let isAlbum = t.tracklistType == .album
        let sourceName = MediaEngineStore.shared.source(id: t.mediaSourceId)?.name
        let detail = [isAlbum ? "Album" : "Playlist", sourceName, t.formattedTrackCount]
            .compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 14) {
            AsyncImage(url: (t.lowResArtworkUrl ?? t.highResArtworkUrl).flatMap(URL.init(string:))) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                LibraryIconTile(symbol: isAlbum ? "square.stack" : "music.note.list", side: 46)
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(t.title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(LibraryTheme.secondary.opacity(0.6))
        }
        .contentShape(Rectangle())
    }

    private var sourcesMenu: some View {
        Menu {
            Button { sourcesDestination = .browse } label: {
                Label("Browse Sources", systemImage: "antenna.radiowaves.left.and.right")
            }
            Button { sourcesDestination = .add } label: {
                Label("Add Source", systemImage: "plus.circle")
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                Text("Sources")
                Spacer()
                Image(systemName: "plus")
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(LibraryTheme.accentSoft)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .libraryCard(corner: 16)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            LibraryIconTile(symbol: library.isLoading ? "hourglass" : "music.note", side: 56)
            Text(library.isLoading ? "Scanning…" : (library.tracks.isEmpty ? "No music yet" : "No matches"))
                .font(.headline).foregroundColor(.white)
            if library.tracks.isEmpty && !library.isLoading {
                Text("Download or import audio into your Library")
                    .font(.subheadline).foregroundColor(LibraryTheme.secondary)
            }
        }
        .padding(.top, 380)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .allowsHitTesting(false)
    }

    // MARK: Row

    private func row(_ t: MusicTrack) -> some View {
        let isCurrent = player.current?.id == t.id
        return HStack(spacing: 14) {
            MusicArtworkView(url: t.url, side: 46, corner: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(isCurrent ? LibraryTheme.accentSoft : .white)
                    .lineLimit(1)
                Text(t.subtitle)
                    .font(.system(size: 13))
                    .foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isCurrent {
                Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(LibraryTheme.accent)
                    .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
            }
        }
        .contentShape(Rectangle())
    }

    // MARK: Mini player

    private var miniPlayer: some View {
        Button { showNowPlaying = true } label: {
            HStack(spacing: 12) {
                MusicArtworkView(url: player.current?.url, side: 44, corner: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.current?.title ?? "")
                        .font(.system(size: 15, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                    Text(player.current.map { $0.artist.isEmpty ? "Unknown Artist" : $0.artist } ?? "")
                        .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20)).foregroundColor(.white).frame(width: 38, height: 38)
                }
                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 17)).foregroundColor(.white).frame(width: 34, height: 38)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(LibraryTheme.bar))
            .overlay(alignment: .bottom) { MiniProgressLine(progress: player.progress) }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(LibraryTheme.stroke, lineWidth: 1))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .buttonStyle(.plain)
    }
}

private struct MiniProgressLine: View {
    @ObservedObject var progress: MusicProgress

    var body: some View {
        GeometryReader { geo in
            let f = progress.duration > 0 ? min(max(progress.time / progress.duration, 0), 1) : 0
            Rectangle().fill(LibraryTheme.accent).frame(width: geo.size.width * f, height: 2)
        }
        .frame(height: 2)
    }
}

// MARK: - Now playing

struct MusicNowPlayingView: View {
    @ObservedObject private var player = MusicPlayerEngine.shared
    @Environment(\.dismiss) private var dismiss
    @State private var art: UIImage?

    var body: some View {
        GeometryReader { geo in
            // Artwork scales with the screen so small phones never push the
            // controls off the bottom.
            let artSide = max(min(geo.size.width - 56, geo.size.height * 0.42), 160)

            ZStack {
                background(size: geo.size)

                VStack(spacing: 0) {
                    topBar
                        .padding(.top, 18)

                    Spacer(minLength: 12)

                    artwork(side: artSide)

                    Spacer(minLength: 22)

                    titleBlock

                    MusicSeekBar(progress: player.progress) { player.seek(to: $0) }
                        .padding(.top, 22)

                    controls
                        .padding(.top, 14)

                    Spacer(minLength: 28)
                }
                .padding(.horizontal, 28)
            }
        }
        .task(id: player.current?.id) {
            guard let url = player.current?.url else { art = nil; return }
            art = await MusicArtworkStore.shared.image(for: url)
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Background

    /// Dark base + the cover blurred and dimmed + a scrim, so a bright
    /// (white) cover tints the screen without washing it out to grey.
    private func background(size: CGSize) -> some View {
        ZStack {
            LibraryBackground()
            if let art {
                Image(uiImage: art)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .blur(radius: 80)
                    .saturation(1.3)
                    .brightness(-0.25)
                    .opacity(0.55)
                    .clipped()
            }
            LinearGradient(
                colors: [Color.black.opacity(0.15), Color.black.opacity(0.78)],
                startPoint: .top, endPoint: .bottom
            )
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .ignoresSafeArea()
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .buttonStyle(.plain)

            Spacer()
            AppHeaderTheme.eyebrowText("NOW PLAYING")
            Spacer()

            Color.clear.frame(width: 40, height: 40) // balances the close button
        }
    }

    private func artwork(side: CGFloat) -> some View {
        MusicArtworkView(url: player.current?.url, side: side, corner: 28, iconSize: 80)
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(Color.white.opacity(0.1), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.55), radius: 28, y: 16)
            // Cover "breathes": full size while playing, slightly smaller paused.
            .scaleEffect(player.isPlaying ? 1 : 0.9)
            .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)
            .frame(maxWidth: .infinity)
    }

    private var titleBlock: some View {
        VStack(spacing: 6) {
            Text(player.current?.title ?? "")
                .font(.system(size: 26, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center)

            Text(player.current.map { $0.artist.isEmpty ? "Unknown Artist" : $0.artist } ?? "")
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(LibraryTheme.accentSoft)
                .lineLimit(1)

            if let album = player.current?.album, !album.isEmpty {
                Text(album)
                    .font(.system(size: 13))
                    .foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            toggleButton(symbol: "shuffle", active: player.shuffle) {
                player.setShuffle(!player.shuffle)
            }

            Button { player.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 60)
            }

            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 78, height: 78)
                    .background(Circle().fill(LibraryTheme.fab))
                    .shadow(color: LibraryTheme.fab.opacity(0.5), radius: 16, y: 4)
                    .frame(maxWidth: .infinity)
            }

            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 60)
            }

            toggleButton(symbol: player.repeatMode.icon, active: player.repeatMode != .off) {
                player.repeatMode = player.repeatMode.next
            }
        }
        .buttonStyle(MusicPressStyle())
    }

    /// Shuffle / repeat: dim when off, accent + a dot underneath when on.
    private func toggleButton(symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                Circle()
                    .fill(active ? LibraryTheme.accent : Color.clear)
                    .frame(width: 4, height: 4)
            }
            .foregroundColor(active ? LibraryTheme.accent : LibraryTheme.secondary)
            .frame(maxWidth: .infinity, minHeight: 60)
        }
    }
}

/// Tactile scale-down while held.
private struct MusicPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// Thin capsule scrubber: grows while dragging, seeks on release.
private struct MusicSeekBar: View {
    @ObservedObject var progress: MusicProgress
    let onSeek: (Double) -> Void
    @State private var scrub: Double?   // 0...1 while dragging

    private var fraction: Double {
        if let scrub { return scrub }
        return progress.duration > 0 ? min(max(progress.time / progress.duration, 0), 1) : 0
    }

    var body: some View {
        let dragging = scrub != nil
        let shownTime = fraction * progress.duration

        VStack(spacing: 8) {
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule().fill(Color.white)
                        .frame(width: max(w * fraction, 0))
                }
                .frame(height: dragging ? 10 : 6)
                .frame(maxHeight: .infinity)              // centred in a taller hit area
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in scrub = min(max(v.location.x / w, 0), 1) }
                        .onEnded { v in
                            let f = min(max(v.location.x / w, 0), 1)
                            onSeek(f * progress.duration)
                            scrub = nil
                        }
                )
                .animation(.easeOut(duration: 0.15), value: dragging)
            }
            .frame(height: 24)

            HStack {
                Text(musicTime(shownTime))
                Spacer()
                Text("-" + musicTime(max(progress.duration - shownTime, 0)))
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundColor(LibraryTheme.secondary)
        }
    }
}

// =============================================================================
// MARK: - Music Engine UI (merged from MusicEngineViewControllers.swift)
// =============================================================================
//
//  Everything UI-facing for the Engine ("Sources") module:
//
//  MusicHubViewController       — pill switch between "Local" (FileListViewController)
//                                  and "Sources" (the Engine module).
//  EngineSourcesViewController  — header, search, source chips, results, mini player.
//  AddEngineSourceViewController / EngineSourceFileViewController — manifest
//                                  add / view / edit.
//  EngineTracklistViewController / EnginePinnedTracklistsViewController — album /
//                                  playlist detail + pinned list.
//  EngineNowPlayingView         — SwiftUI clone of MusicNowPlayingView for Engine tracks.
//
//  The screens below share the Music tab's look (LibraryTheme colours, the
//  Library background, 46pt artwork rows, accent capsules, progress-line mini
//  player) via the `LibUI` bridge, so Local and Sources read as one app.
//  Push/present MusicHubViewController wherever MyMusic is opened from.

// MARK: Library look → UIKit

/// `LibraryTheme` colours as UIColors, so UIKit views match the SwiftUI Music tab exactly.
private enum LibUI {
    static let accent     = UIColor(LibraryTheme.accent)
    static let accentSoft = UIColor(LibraryTheme.accentSoft)
    static let secondary  = UIColor(LibraryTheme.secondary)
    static let tile       = UIColor(LibraryTheme.tile)
    static let card       = UIColor(LibraryTheme.card)
    static let stroke     = UIColor(LibraryTheme.stroke)
    static let bar        = UIColor(LibraryTheme.bar)
    static let fab        = UIColor(LibraryTheme.fab)
}

private extension UIViewController {
    /// Puts the shared Library background behind this controller's content.
    func installLibraryBackdrop() {
        let host = UIHostingController(rootView: LibraryBackground())
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.insertSubview(host.view, at: 0)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
    }
}

private extension UITextField {
    /// Inset the text from the left edge (used by the Add Source field).
    func setLeftPaddingPoints(_ amount: CGFloat) {
        leftView = UIView(frame: CGRect(x: 0, y: 0, width: amount, height: 1))
        leftViewMode = .always
    }
}

private func libraryRoundedFont(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
    let base = UIFont.systemFont(ofSize: size, weight: weight)
    guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
    return UIFont(descriptor: descriptor, size: size)
}

/// Eyebrow + heavy rounded title, same rhythm as `LibraryHeader`.
private final class EngineHeaderView: UIView {
    init(eyebrow: String, title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let eyebrowLabel = UILabel()
        eyebrowLabel.attributedText = NSAttributedString(string: eyebrow.uppercased(), attributes: [
            .font: UIFont.systemFont(ofSize: 12, weight: .bold),
            .kern: 2.4,
            .foregroundColor: LibUI.accentSoft,
        ])
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = libraryRoundedFont(34, .heavy)
        titleLabel.textColor = .white

        let stack = UIStackView(arrangedSubviews: [eyebrowLabel, titleLabel])
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Loads a remote cover into an image view, ignoring stale results on reuse.
@MainActor
private final class EngineArtworkBinder {
    private weak var imageView: UIImageView?
    private var urlString: String?
    private var task: Task<Void, Never>?

    init(_ imageView: UIImageView) { self.imageView = imageView }

    func cancel() {
        task?.cancel()
        task = nil
        urlString = nil
    }

    func set(urlString: String?, placeholder: UIImage?) {
        task?.cancel()
        self.urlString = urlString
        guard let urlString else {
            imageView?.image = placeholder
            return
        }
        if let cached = EngineArtworkLoader.shared.cachedImage(for: urlString) {
            imageView?.image = cached
            return
        }
        imageView?.image = placeholder
        task = Task { [weak self] in
            guard let image = await EngineArtworkLoader.shared.load(urlString) else { return }
            guard let self, self.urlString == urlString else { return }
            self.imageView?.image = image
        }
    }
}

// MARK: - Hub (Local | Sources switch)

final class MusicHubViewController: UIViewController {

    private let modeControl: UISegmentedControl = {
        let sc = UISegmentedControl(items: ["Local", "Sources"])
        sc.selectedSegmentTintColor = LibUI.accent
        sc.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 13, weight: .semibold)], for: .selected)
        sc.setTitleTextAttributes([.foregroundColor: DS.textSecond, .font: UIFont.systemFont(ofSize: 13, weight: .medium)], for: .normal)
        sc.backgroundColor = LibUI.card
        sc.translatesAutoresizingMaskIntoConstraints = false
        return sc
    }()

    private let containerView: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    /// "Local" is now the SwiftUI Music tab above (the old UIKit FileListViewController
    /// no longer exists in the project).
    private lazy var localVC: UIViewController = UIHostingController(rootView: MusicView(showsSourcesEntry: false))
    private lazy var sourcesVC = EngineSourcesViewController()

    private lazy var pinnedButton = UIBarButtonItem(
        image: UIImage(systemName: "pin.fill"),
        primaryAction: UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(EnginePinnedTracklistsViewController(), animated: true)
        }
    )

    private static let lastModeKey = "MusicHub.lastMode"

    enum Mode: Int { case local = 0, sources = 1 }

    private let forcedInitialMode: Mode?

    /// - Parameter initialMode: pass `.sources` to open straight into the
    ///   Sources tab (e.g. from the "Media Sources" side-menu item). Leave
    ///   `nil` to restore whichever tab the person had open last.
    init(initialMode: Mode? = nil) {
        self.forcedInitialMode = initialMode
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DS.bgPrimary
        title = "Music"

        navigationItem.titleView = self.modeControl
        self.modeControl.addTarget(self, action: #selector(self.modeChanged), for: .valueChanged)

        view.addSubview(self.containerView)
        NSLayoutConstraint.activate([
            self.containerView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            self.containerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.containerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.containerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let startIndex = self.forcedInitialMode?.rawValue ?? UserDefaults.standard.integer(forKey: Self.lastModeKey)
        self.modeControl.selectedSegmentIndex = startIndex
        self.show(index: startIndex, animated: false)
    }

    @objc private func modeChanged() {
        UserDefaults.standard.set(self.modeControl.selectedSegmentIndex, forKey: Self.lastModeKey)
        self.show(index: self.modeControl.selectedSegmentIndex, animated: true)
    }

    private func show(index: Int, animated: Bool) {
        let incoming: UIViewController = index == 0 ? self.localVC : self.sourcesVC
        let outgoing = self.children.first { $0 !== incoming }
        self.navigationItem.rightBarButtonItem = index == 1 ? self.pinnedButton : nil

        guard incoming.parent == nil else { return }

        self.addChild(incoming)
        incoming.view.translatesAutoresizingMaskIntoConstraints = false
        self.containerView.addSubview(incoming.view)
        NSLayoutConstraint.activate([
            incoming.view.topAnchor.constraint(equalTo: self.containerView.topAnchor),
            incoming.view.leadingAnchor.constraint(equalTo: self.containerView.leadingAnchor),
            incoming.view.trailingAnchor.constraint(equalTo: self.containerView.trailingAnchor),
            incoming.view.bottomAnchor.constraint(equalTo: self.containerView.bottomAnchor),
        ])
        incoming.view.alpha = animated ? 0 : 1
        incoming.didMove(toParent: self)

        let cleanup = {
            outgoing?.willMove(toParent: nil)
            outgoing?.view.removeFromSuperview()
            outgoing?.removeFromParent()
        }

        if animated {
            UIView.animate(withDuration: 0.2, animations: { incoming.view.alpha = 1 }, completion: { _ in cleanup() })
        } else {
            cleanup()
        }
    }
}

// MARK: - Tracklist host (opens a pinned album/playlist from MusicView)

private struct EngineTracklistHost: UIViewControllerRepresentable {
    let tracklist: EngineTracklist
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UINavigationController {
        let vc = EngineTracklistViewController(tracklist: tracklist)
        vc.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { _ in dismiss() }
        )
        let nav = UINavigationController(rootViewController: vc)
        nav.overrideUserInterfaceStyle = .dark
        nav.navigationBar.tintColor = LibUI.accent
        return nav
    }

    func updateUIViewController(_ vc: UINavigationController, context: Context) {}
}

// MARK: - Sources host (SwiftUI → UIKit bridge, used by MusicView)

private struct EngineSourcesHost: UIViewControllerRepresentable {
    let startAtAdd: Bool
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UINavigationController {
        let hub = MusicHubViewController(initialMode: .sources)
        hub.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { _ in dismiss() }
        )
        let nav = UINavigationController(rootViewController: hub)
        nav.overrideUserInterfaceStyle = .dark
        nav.navigationBar.tintColor = LibUI.accent
        if startAtAdd {
            nav.pushViewController(AddEngineSourceViewController(), animated: false)
        }
        return nav
    }

    func updateUIViewController(_ vc: UINavigationController, context: Context) {}
}

// MARK: - Sources screen

final class EngineSourcesViewController: UIViewController,
                                          UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDelegateFlowLayout,
                                          UITableViewDataSource, UITableViewDelegate,
                                          UISearchBarDelegate {

    // Source chips
    private let chipsLayout: UICollectionViewFlowLayout = {
        let l = UICollectionViewFlowLayout()
        l.scrollDirection = .horizontal
        l.minimumInteritemSpacing = 8
        l.sectionInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        return l
    }()
    private lazy var chipsCollection: UICollectionView = {
        let cv = UICollectionView(frame: .zero, collectionViewLayout: self.chipsLayout)
        cv.backgroundColor = .clear
        cv.showsHorizontalScrollIndicator = false
        cv.register(SourceChipCell.self, forCellWithReuseIdentifier: SourceChipCell.id)
        cv.register(AddSourceChipCell.self, forCellWithReuseIdentifier: AddSourceChipCell.id)
        cv.translatesAutoresizingMaskIntoConstraints = false
        return cv
    }()

    private let searchBar: UISearchBar = {
        let sb = UISearchBar()
        sb.searchBarStyle = .minimal
        sb.tintColor = LibUI.accent
        sb.overrideUserInterfaceStyle = .dark
        // Same card-style field as the Music tab's search row.
        let field = sb.searchTextField
        field.backgroundColor = LibUI.card
        field.textColor = .white
        field.layer.cornerRadius = 16
        field.layer.cornerCurve = .continuous
        field.layer.borderWidth = 1
        field.layer.borderColor = LibUI.stroke.cgColor
        field.clipsToBounds = true
        field.leftView?.tintColor = LibUI.secondary
        field.attributedPlaceholder = NSAttributedString(
            string: "Search sources, songs, albums",
            attributes: [.foregroundColor: LibUI.secondary]
        )
        sb.translatesAutoresizingMaskIntoConstraints = false
        return sb
    }()

    private let resultsTable: UITableView = {
        let tv = UITableView(frame: .zero, style: .plain)
        tv.register(EngineTrackCell.self, forCellReuseIdentifier: EngineTrackCell.id)
        tv.register(EngineTracklistCell.self, forCellReuseIdentifier: EngineTracklistCell.id)
        tv.backgroundColor = .clear
        tv.separatorStyle = .none
        tv.contentInset.bottom = 16
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.keyboardDismissMode = .onDrag
        return tv
    }()

    private let emptyStateLabel: UILabel = {
        let l = UILabel()
        l.text = "Add a source, then search to play from it."
        l.font = .systemFont(ofSize: 14, weight: .medium)
        l.textColor = LibUI.secondary
        l.textAlignment = .center
        l.numberOfLines = 0
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let headerView = EngineHeaderView(eyebrow: "Listen · Sources", title: "Sources")
    private let miniPlayerBar = EngineMiniPlayerBar()
    private var miniPlayerBottomConstraint: NSLayoutConstraint!

    private var sources: [EngineSourceConfig] = []
    private var results: [EngineSearchResultItem] = []
    private var searchTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DS.bgPrimary
        self.installLibraryBackdrop()
        self.searchBar.delegate = self
        self.chipsCollection.dataSource = self
        self.chipsCollection.delegate = self
        self.resultsTable.dataSource = self
        self.resultsTable.delegate = self

        [self.headerView, self.searchBar, self.chipsCollection, self.resultsTable, self.emptyStateLabel, self.miniPlayerBar].forEach { view.addSubview($0) }

        self.miniPlayerBar.translatesAutoresizingMaskIntoConstraints = false
        self.miniPlayerBottomConstraint = self.miniPlayerBar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: 72)

        NSLayoutConstraint.activate([
            self.headerView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            self.headerView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            self.headerView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            self.searchBar.topAnchor.constraint(equalTo: self.headerView.bottomAnchor, constant: 8),
            self.searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            self.searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            self.chipsCollection.topAnchor.constraint(equalTo: self.searchBar.bottomAnchor, constant: 6),
            self.chipsCollection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.chipsCollection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.chipsCollection.heightAnchor.constraint(equalToConstant: 46),

            self.resultsTable.topAnchor.constraint(equalTo: self.chipsCollection.bottomAnchor, constant: 4),
            self.resultsTable.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.resultsTable.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.resultsTable.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            self.emptyStateLabel.centerXAnchor.constraint(equalTo: self.resultsTable.centerXAnchor),
            self.emptyStateLabel.topAnchor.constraint(equalTo: self.resultsTable.topAnchor, constant: 48),
            self.emptyStateLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 40),
            self.emptyStateLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -40),

            self.miniPlayerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            self.miniPlayerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            self.miniPlayerBar.heightAnchor.constraint(equalToConstant: 64),
            self.miniPlayerBottomConstraint,
        ])

        self.reloadSources()
        self.observeSourceChanges()
        self.observePlayerState()
        // Without this, sources that declare a `context` block (auth token /
        // session id scraping) never populate `params.context` — their
        // scripts typically just return an empty item list rather than
        // erroring, which looks identical to "no results".
        MediaEngineContextProvider.shared.startMonitoring()

        self.miniPlayerBar.onTap = { [weak self] in self?.presentNowPlayingIfNeeded() }
    }

    private func observeSourceChanges() {
        for name: Notification.Name in [.engineSourceAdded, .engineSourceRemoved, .engineSourceToggled] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.reloadSources()
            }
        }
    }

    private func observePlayerState() {
        EnginePlayerState.shared.$currentTrack
            .receive(on: DispatchQueue.main)
            .sink { [weak self] track in self?.updateMiniPlayer() }
            .store(in: &self.cancellables)
        EnginePlayerState.shared.$isPlaying
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateMiniPlayer() }
            .store(in: &self.cancellables)
    }

    private func updateMiniPlayer() {
        let state = EnginePlayerState.shared
        let hasTrack = state.currentTrack != nil
        self.miniPlayerBottomConstraint.constant = hasTrack ? -12 : 72
        self.miniPlayerBar.configure(track: state.currentTrack, isPlaying: state.isPlaying)
        self.resultsTable.contentInset.bottom = hasTrack ? 92 : 16
        UIView.animate(withDuration: 0.25) { self.view.layoutIfNeeded() }
    }

    private func presentNowPlayingIfNeeded() {
        guard EnginePlayerState.shared.currentTrack != nil else { return }
        // SwiftUI clone of the Music tab's Now Playing sheet, driven by the
        // Engine's player state (the track is already loading/playing via the
        // playback registry — presenting this never touches the queue).
        let host = UIHostingController(rootView: EngineNowPlayingView())
        host.view.backgroundColor = .black
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 34
        }
        present(host, animated: true)
    }

    private func reloadSources() {
        self.sources = MediaEngineStore.shared.allSources
        self.chipsCollection.reloadData()
    }

    // MARK: Search

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        self.searchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            self.results = []
            self.resultsTable.reloadData()
            self.emptyStateLabel.isHidden = false
            return
        }

        let enabledSources = MediaEngineStore.shared.enabledSources
        guard !enabledSources.isEmpty else {
            self.emptyStateLabel.text = "No sources enabled yet — tap + above to add one."
            self.emptyStateLabel.isHidden = false
            return
        }

        // Clear stale results and show feedback immediately — a source
        // that's still gathering context (see waitForFirstContextGather
        // below) can take a few seconds on first search, and a blank
        // screen with no results yet looks identical to "found nothing".
        self.results = []
        self.resultsTable.reloadData()
        self.emptyStateLabel.text = "Searching…"
        self.emptyStateLabel.isHidden = false

        self.searchTask = Task { [weak self] in
            guard let self else { return }
            var tracks: [EngineTrack] = []
            var tracklists: [EngineTracklist] = []
            var firstError: Error?

            await withTaskGroup(of: (tracks: [EngineTrack], tracklists: [EngineTracklist], error: Error?).self) { group in
                for source in enabledSources {
                    group.addTask {
                        // Run all three categories a source might support in
                        // parallel. `noSearchScript` just means this source
                        // doesn't implement that category — expected, not an
                        // error worth surfacing. Anything else (timeout,
                        // script exception, blocked fetch, network failure)
                        // is real and gets reported back.
                        var songs: [EngineTrack] = []
                        var albums: [EngineTracklist] = []
                        var playlists: [EngineTracklist] = []
                        var sourceError: Error?

                        do {
                            // Sources with a `context` block (auth token,
                            // session id, etc.) need it gathered at least
                            // once before their scripts can read
                            // `params.context` — search before that finishes
                            // and their scripts throw on the missing field.
                            // No-op if this source has no context block or
                            // has already gathered once.
                            try await MediaEngineContextProvider.shared.waitForFirstContextGather(sourceId: source.id)
                        } catch {
                            return ([], [], error)
                        }

                        do {
                            songs = try await MediaEngineSearchRunner.shared.search(query: query, in: source)
                        } catch {
                            if Self.isMeaningfulSearchError(error) { sourceError = sourceError ?? error }
                        }
                        do {
                            albums = try await MediaEngineSearchRunner.shared.searchAlbums(query: query, in: source)
                        } catch {
                            if Self.isMeaningfulSearchError(error) { sourceError = sourceError ?? error }
                        }
                        do {
                            playlists = try await MediaEngineSearchRunner.shared.searchPlaylists(query: query, in: source)
                        } catch {
                            if Self.isMeaningfulSearchError(error) { sourceError = sourceError ?? error }
                        }

                        return (songs, albums + playlists, sourceError)
                    }
                }
                for await batch in group {
                    tracks.append(contentsOf: batch.tracks)
                    tracklists.append(contentsOf: batch.tracklists)
                    if firstError == nil { firstError = batch.error }
                }
            }

            guard !Task.isCancelled else { return }
            await MainActor.run {
                // Albums/playlists surface first (mirrors Boppa's grouped
                // results ordering), then songs.
                self.results = tracklists.map { .tracklist($0) } + tracks.map { .track($0) }
                self.resultsTable.reloadData()
                self.emptyStateLabel.isHidden = !self.results.isEmpty
                guard self.results.isEmpty else {
                    self.emptyStateLabel.text = nil
                    return
                }
                if let firstError {
                    // Real failure (timeout / script exception / blocked
                    // fetch / network error) — show what actually happened
                    // instead of a generic "no results" that hides it.
                    self.emptyStateLabel.text = "Search failed: \(firstError.localizedDescription)"
                } else {
                    self.emptyStateLabel.text = "No results across your enabled sources."
                }
            }
        }
    }

    /// `noSearchScript` just means this source doesn't implement that search
    /// category — normal, not worth surfacing as a failure.
    private static func isMeaningfulSearchError(_ error: Error) -> Bool {
        if case EngineRuntimeError.noSearchScript = error { return false }
        return true
    }

    // MARK: Chips

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int { self.sources.count + 1 }

    func collectionView(_ cv: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if indexPath.item == self.sources.count {
            return cv.dequeueReusableCell(withReuseIdentifier: AddSourceChipCell.id, for: indexPath)
        }
        let source = self.sources[indexPath.item]
        let cell = cv.dequeueReusableCell(withReuseIdentifier: SourceChipCell.id, for: indexPath) as! SourceChipCell
        cell.configure(name: source.name, isEnabled: MediaEngineStore.shared.isEnabled(id: source.id))
        return cell
    }

    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let title = indexPath.item == self.sources.count ? "+ Add" : self.sources[indexPath.item].name
        let width = (title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold)]).width + 36
        return CGSize(width: max(width, 64), height: 38)
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        cv.deselectItem(at: indexPath, animated: true)
        if indexPath.item == self.sources.count {
            let addVC = AddEngineSourceViewController()
            navigationController?.pushViewController(addVC, animated: true)
            return
        }
        let source = self.sources[indexPath.item]
        MediaEngineStore.shared.setEnabled(id: source.id, enabled: !MediaEngineStore.shared.isEnabled(id: source.id))
    }

    func collectionView(_ cv: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPath.item < self.sources.count else { return nil }
        let source = self.sources[indexPath.item]
        return UIContextMenuConfiguration(actionProvider: { _ in
            UIMenu(children: [
                UIAction(title: "View Source File", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                    let fileVC = EngineSourceFileViewController(sourceId: source.id, sourceName: source.name)
                    self?.navigationController?.pushViewController(fileVC, animated: true)
                },
                UIAction(title: "Remove", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    MediaEngineStore.shared.remove(id: source.id)
                },
            ])
        })
    }

    // MARK: Results table

    func tableView(_ tv: UITableView, numberOfRowsInSection section: Int) -> Int { self.results.count }

    func tableView(_ tv: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch self.results[indexPath.row] {
        case .track(let track):
            let cell = tv.dequeueReusableCell(withIdentifier: EngineTrackCell.id, for: indexPath) as! EngineTrackCell
            cell.configure(track: track, isNowPlaying: EnginePlayerState.shared.currentTrack == track)
            return cell
        case .tracklist(let tracklist):
            let cell = tv.dequeueReusableCell(withIdentifier: EngineTracklistCell.id, for: indexPath) as! EngineTracklistCell
            cell.configure(tracklist: tracklist)
            return cell
        }
    }

    func tableView(_ tv: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { 72 }

    func tableView(_ tv: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard case .tracklist(let tracklist) = self.results[indexPath.row] else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in
            let isPinned = EnginePinnedTracklistsStore.shared.isPinned(tracklist)
            return UIMenu(children: [
                UIAction(
                    title: isPinned ? "Unpin" : "Pin for Fast Access",
                    image: UIImage(systemName: isPinned ? "pin.slash" : "pin")
                ) { _ in
                    EnginePinnedTracklistsStore.shared.togglePin(tracklist)
                },
            ])
        })
    }

    func tableView(_ tv: UITableView, didSelectRowAt indexPath: IndexPath) {
        tv.deselectRow(at: indexPath, animated: true)
        switch self.results[indexPath.row] {
        case .track(let track):
            // Queue = every .track row in these results, in order — .tracklist
            // rows aren't playable directly so they're skipped, same as
            // EngineTracklistViewController's Play All only queues real tracks.
            let trackQueue = self.results.compactMap { result -> EngineTrack? in
                if case .track(let t) = result { return t } else { return nil }
            }
            MediaEnginePlaybackRegistry.shared.play(track: track, queue: trackQueue)
        case .tracklist(let tracklist):
            self.searchBar.resignFirstResponder()
            let detailVC = EngineTracklistViewController(tracklist: tracklist)
            navigationController?.pushViewController(detailVC, animated: true)
        }
    }
}

// MARK: - Add Source

final class AddEngineSourceViewController: UIViewController, UITextFieldDelegate {

    private let scrollView = UIScrollView()
    private let stack: UIStackView = {
        let s = UIStackView()
        s.axis = .vertical
        s.spacing = 16
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }()

    private let inputField: UITextField = {
        let tf = UITextField()
        tf.placeholder = "Manifest URL or paste JSON"
        tf.font = .systemFont(ofSize: 15)
        tf.textColor = DS.textPrimary
        tf.backgroundColor = DS.bgCard
        tf.layer.cornerRadius = 12
        tf.layer.cornerCurve = .continuous
        tf.layer.borderWidth = 1
        tf.layer.borderColor = DS.border.cgColor
        tf.setLeftPaddingPoints(14)
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.clearButtonMode = .whileEditing
        tf.heightAnchor.constraint(equalToConstant: 46).isActive = true
        return tf
    }()

    private let previewCard: UIView = {
        let v = UIView()
        v.backgroundColor = DS.bgCard
        v.layer.cornerRadius = 16
        v.layer.cornerCurve = .continuous
        v.layer.borderWidth = 1
        v.layer.borderColor = DS.border.cgColor
        v.isHidden = true
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()
    private let previewTitle: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 16, weight: .semibold)
        l.textColor = DS.textPrimary
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()
    private let previewSubtitle: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 13, weight: .regular)
        l.textColor = DS.textSecond
        l.numberOfLines = 0
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let errorLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 13, weight: .medium)
        l.textColor = .systemRed
        l.numberOfLines = 0
        l.isHidden = true
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private lazy var saveButton: UIButton = {
        var cfg = UIButton.Configuration.filled()
        cfg.title = "Add Source"
        cfg.baseBackgroundColor = DS.accent
        cfg.baseForegroundColor = .white
        cfg.cornerStyle = .large
        let b = UIButton(configuration: cfg)
        b.addTarget(self, action: #selector(self.save), for: .touchUpInside)
        b.isEnabled = false
        b.heightAnchor.constraint(equalToConstant: 50).isActive = true
        return b
    }()

    private var resolvedConfig: EngineSourceConfig?
    private var resolvedRawManifest: String?
    private var resolveTask: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DS.bgPrimary
        title = "Add Source"
        self.inputField.delegate = self
        self.inputField.addTarget(self, action: #selector(self.inputChanged), for: .editingChanged)

        self.previewCard.addSubview(self.previewTitle)
        self.previewCard.addSubview(self.previewSubtitle)
        NSLayoutConstraint.activate([
            self.previewTitle.topAnchor.constraint(equalTo: self.previewCard.topAnchor, constant: 14),
            self.previewTitle.leadingAnchor.constraint(equalTo: self.previewCard.leadingAnchor, constant: 14),
            self.previewTitle.trailingAnchor.constraint(equalTo: self.previewCard.trailingAnchor, constant: -14),
            self.previewSubtitle.topAnchor.constraint(equalTo: self.previewTitle.bottomAnchor, constant: 4),
            self.previewSubtitle.leadingAnchor.constraint(equalTo: self.previewTitle.leadingAnchor),
            self.previewSubtitle.trailingAnchor.constraint(equalTo: self.previewTitle.trailingAnchor),
            self.previewSubtitle.bottomAnchor.constraint(equalTo: self.previewCard.bottomAnchor, constant: -14),
        ])

        [self.inputField, self.errorLabel, self.previewCard, self.saveButton].forEach { self.stack.addArrangedSubview($0) }
        self.scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self.scrollView)
        self.scrollView.addSubview(self.stack)
        NSLayoutConstraint.activate([
            self.scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            self.scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            self.stack.topAnchor.constraint(equalTo: self.scrollView.topAnchor, constant: 20),
            self.stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            self.stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            self.stack.bottomAnchor.constraint(equalTo: self.scrollView.bottomAnchor, constant: -20),
            self.stack.widthAnchor.constraint(equalTo: self.scrollView.widthAnchor, constant: -32),
        ])
    }

    @objc private func inputChanged() {
        self.resolveTask?.cancel()
        self.errorLabel.isHidden = true
        self.previewCard.isHidden = true
        self.saveButton.isEnabled = false
        self.resolvedConfig = nil
        self.resolvedRawManifest = nil

        let text = self.inputField.text ?? ""
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).count > 4 else { return }

        self.resolveTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(400)) // debounce
            guard !Task.isCancelled else { return }
            do {
                let resolved = try await MediaSourceImporter.resolve(input: text)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.resolvedConfig = resolved.config
                    self.resolvedRawManifest = resolved.rawManifest
                    self.previewTitle.text = resolved.config.name
                    self.previewSubtitle.text = "v\(resolved.config.version) · \(resolved.config.url)"
                    self.previewCard.isHidden = false
                    self.saveButton.isEnabled = true
                }
            } catch {
                await MainActor.run {
                    self.errorLabel.text = error.localizedDescription
                    self.errorLabel.isHidden = false
                }
            }
        }
    }

    @objc private func save() {
        guard let config = self.resolvedConfig else { return }
        do {
            try MediaEngineStore.shared.add(config, rawManifest: self.resolvedRawManifest)
            self.navigationController?.popViewController(animated: true)
        } catch {
            self.errorLabel.text = error.localizedDescription
            self.errorLabel.isHidden = false
        }
    }
}

// MARK: - Source file (view / edit raw manifest, export)

/// Basic plain-text editor over a source's raw YAML manifest — no syntax
/// highlighting, just a UITextView. Save re-decodes and validates before
/// persisting; Export hands the text to the share sheet as a .yaml file.
final class EngineSourceFileViewController: UIViewController, UITextViewDelegate {
    private let sourceId: String
    private let sourceName: String

    private let textView = UITextView()
    private lazy var saveButton = UIBarButtonItem(title: "Save", style: .done, target: self, action: #selector(saveManifest))
    private lazy var exportButton = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), primaryAction: UIAction { [weak self] _ in self?.exportManifest() })
    private let errorLabel = UILabel()

    init(sourceId: String, sourceName: String) {
        self.sourceId = sourceId
        self.sourceName = sourceName
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.title = self.sourceName
        self.view.backgroundColor = .systemBackground

        self.textView.delegate = self
        self.textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        self.textView.autocapitalizationType = .none
        self.textView.autocorrectionType = .no
        self.textView.smartQuotesType = .no
        self.textView.smartDashesType = .no
        self.textView.smartInsertDeleteType = .no
        self.textView.keyboardDismissMode = .interactive
        self.textView.text = MediaEngineStore.shared.rawManifest(id: self.sourceId) ?? "# Couldn't load this source's manifest."
        self.textView.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(self.textView)

        self.errorLabel.font = .systemFont(ofSize: 12)
        self.errorLabel.textColor = .systemRed
        self.errorLabel.numberOfLines = 0
        self.errorLabel.isHidden = true
        self.errorLabel.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(self.errorLabel)

        NSLayoutConstraint.activate([
            self.textView.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor),
            self.textView.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            self.textView.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
            self.textView.bottomAnchor.constraint(equalTo: self.errorLabel.topAnchor, constant: -4),

            self.errorLabel.leadingAnchor.constraint(equalTo: self.view.leadingAnchor, constant: 16),
            self.errorLabel.trailingAnchor.constraint(equalTo: self.view.trailingAnchor, constant: -16),
            self.errorLabel.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])

        self.navigationItem.rightBarButtonItems = [self.saveButton, self.exportButton]
        self.saveButton.isEnabled = false
    }

    func textViewDidChange(_ textView: UITextView) {
        self.saveButton.isEnabled = true
        self.errorLabel.isHidden = true
    }

    @objc private func saveManifest() {
        do {
            try MediaEngineStore.shared.updateManifest(id: self.sourceId, rawManifest: self.textView.text)
            self.textView.resignFirstResponder()
            self.saveButton.isEnabled = false
            self.errorLabel.isHidden = true
        } catch {
            self.errorLabel.text = error.localizedDescription
            self.errorLabel.isHidden = false
        }
    }

    private func exportManifest() {
        let safeName = self.sourceName.isEmpty ? self.sourceId : self.sourceName
        let fileName = safeName.replacingOccurrences(of: "/", with: "-") + ".yaml"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do {
            try self.textView.text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            self.errorLabel.text = "Couldn't prepare the file to export: \(error.localizedDescription)"
            self.errorLabel.isHidden = false
            return
        }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.barButtonItem = self.exportButton
        }
        present(activity, animated: true)
    }
}

// MARK: - Cells

/// Source chip — same capsule language as the Play / Shuffle buttons in the
/// Music tab: accent fill when the source is on, card + hairline when off.
final class SourceChipCell: UICollectionViewCell {
    static let id = "SourceChipCell"
    private let label: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 14, weight: .semibold)
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerCurve = .continuous
        contentView.layer.borderWidth = 1
        contentView.addSubview(self.label)
        NSLayoutConstraint.activate([
            self.label.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            self.label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.layer.cornerRadius = contentView.bounds.height / 2
    }

    func configure(name: String, isEnabled: Bool) {
        self.label.text = name
        self.label.textColor = isEnabled ? .white : LibUI.secondary
        contentView.backgroundColor = isEnabled ? LibUI.accent : LibUI.card
        contentView.layer.borderColor = isEnabled ? UIColor.clear.cgColor : LibUI.stroke.cgColor
    }
}

final class AddSourceChipCell: UICollectionViewCell {
    static let id = "AddSourceChipCell"
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerCurve = .continuous
        contentView.backgroundColor = LibUI.card
        contentView.layer.borderWidth = 1
        contentView.layer.borderColor = LibUI.stroke.cgColor
        let label = UILabel()
        label.text = "+ Add"
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = LibUI.accentSoft
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.layer.cornerRadius = contentView.bounds.height / 2
    }
}

/// Shared row: rounded library card, 46pt artwork tile, 16/13pt text, trailing accessory.
class EngineRowCell: UITableViewCell {
    let cardView = UIView()
    let artworkView = UIImageView()
    let titleLabel = UILabel()
    let subtitleLabel = UILabel()
    let accessoryIcon = UIImageView()
    private lazy var artworkBinder = EngineArtworkBinder(artworkView)

    static func symbol(_ name: String, size: CGFloat = 17) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium))
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        cardView.backgroundColor = LibUI.card
        cardView.layer.cornerRadius = 16
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = 1
        cardView.layer.borderColor = LibUI.stroke.cgColor
        cardView.translatesAutoresizingMaskIntoConstraints = false

        artworkView.backgroundColor = LibUI.tile
        artworkView.contentMode = .scaleAspectFill
        artworkView.layer.cornerRadius = 12
        artworkView.layer.cornerCurve = .continuous
        artworkView.clipsToBounds = true
        artworkView.tintColor = LibUI.accentSoft
        artworkView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 16, weight: .medium)
        titleLabel.textColor = .white
        subtitleLabel.font = .systemFont(ofSize: 13)
        subtitleLabel.textColor = LibUI.secondary
        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 3
        textStack.translatesAutoresizingMaskIntoConstraints = false

        accessoryIcon.contentMode = .scaleAspectFit
        accessoryIcon.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(cardView)
        [artworkView, textStack, accessoryIcon].forEach { cardView.addSubview($0) }
        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            artworkView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
            artworkView.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            artworkView.widthAnchor.constraint(equalToConstant: 46),
            artworkView.heightAnchor.constraint(equalToConstant: 46),

            textStack.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 14),
            textStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            textStack.trailingAnchor.constraint(equalTo: accessoryIcon.leadingAnchor, constant: -8),

            accessoryIcon.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -14),
            accessoryIcon.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            accessoryIcon.widthAnchor.constraint(equalToConstant: 20),
            accessoryIcon.heightAnchor.constraint(equalToConstant: 20),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        UIView.animate(withDuration: 0.12) { self.cardView.alpha = highlighted ? 0.7 : 1 }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkBinder.cancel()
        cardView.alpha = 1
    }

    func setArtwork(urlString: String?, placeholder: UIImage?) {
        artworkBinder.set(urlString: urlString, placeholder: placeholder)
    }
}

/// Result row for a song — mirrors the Music tab's track row (current track =
/// accent-soft title + animated waveform).
final class EngineTrackCell: EngineRowCell {
    static let id = "EngineTrackCell"

    func configure(track: EngineTrack, isNowPlaying: Bool) {
        titleLabel.text = track.title
        titleLabel.textColor = isNowPlaying ? LibUI.accentSoft : .white
        subtitleLabel.text = track.subtitle ?? track.formattedDuration ?? " "
        accessoryIcon.isHidden = !isNowPlaying
        accessoryIcon.image = Self.symbol("waveform", size: 14)
        accessoryIcon.tintColor = LibUI.accent
        if #available(iOS 17.0, *) {
            accessoryIcon.removeAllSymbolEffects()
            if isNowPlaying && EnginePlayerState.shared.isPlaying {
                accessoryIcon.addSymbolEffect(.variableColor.iterative)
            }
        }
        setArtwork(urlString: track.lowResArtworkUrl ?? track.highResArtworkUrl, placeholder: Self.symbol("music.note"))
    }
}

/// Result row for an album/playlist — same card, with a chevron since it pushes a detail screen.
final class EngineTracklistCell: EngineRowCell {
    static let id = "EngineTracklistCell"

    func configure(tracklist: EngineTracklist) {
        titleLabel.text = tracklist.title
        titleLabel.textColor = .white
        let typeLabel = tracklist.tracklistType == .album ? "Album" : "Playlist"
        let detail = [tracklist.subtitle, tracklist.formattedTrackCount].compactMap { $0 }.joined(separator: " · ")
        subtitleLabel.text = detail.isEmpty ? typeLabel : "\(typeLabel) · \(detail)"
        accessoryIcon.isHidden = false
        accessoryIcon.image = Self.symbol("chevron.right", size: 12)
        accessoryIcon.tintColor = LibUI.secondary.withAlphaComponent(0.6)
        let symbol = tracklist.tracklistType == .album ? "square.stack" : "music.note.list"
        setArtwork(urlString: tracklist.lowResArtworkUrl ?? tracklist.highResArtworkUrl, placeholder: Self.symbol(symbol))
    }
}

// MARK: - Tracklist detail (album/playlist) — mirrors Boppa's album/playlist
// detail screens: header (artwork/title/subtitle) + paginated track list
// driven by list.album/list.playlist, refined once get.album/get.playlist
// resolves with fuller metadata.

final class EngineTracklistViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private var tracklist: EngineTracklist
    private var tracks: [EngineTrack] = []
    private var continuation: [String: Any]?
    private var isLoadingPage = false
    private var loadError: String?
    private var cancellables = Set<AnyCancellable>()

    private let headerView = EngineTracklistHeaderView()
    private lazy var pinButton = UIBarButtonItem(image: pinImage(), style: .plain, target: self, action: #selector(self.togglePin))

    private func pinImage() -> UIImage {
        let name = EnginePinnedTracklistsStore.shared.isPinned(self.tracklist) ? "pin.fill" : "pin"
        return UIImage(systemName: name) ?? UIImage()
    }

    @objc private func togglePin() {
        EnginePinnedTracklistsStore.shared.togglePin(self.tracklist)
        self.pinButton.image = self.pinImage()
    }

    private lazy var tableView: UITableView = {
        let tv = UITableView(frame: .zero, style: .plain)
        tv.register(EngineTrackCell.self, forCellReuseIdentifier: EngineTrackCell.id)
        tv.backgroundColor = .clear
        tv.separatorStyle = .none
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }()

    private let loadingFooter: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .medium)
        s.color = DS.textMuted
        s.hidesWhenStopped = true
        s.frame = CGRect(x: 0, y: 0, width: 0, height: 44)
        return s
    }()

    init(tracklist: EngineTracklist) {
        self.tracklist = tracklist
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DS.bgPrimary
        self.installLibraryBackdrop()
        title = self.tracklist.title
        self.navigationItem.rightBarButtonItem = self.pinButton
        self.tableView.dataSource = self
        self.tableView.delegate = self

        view.addSubview(self.tableView)
        NSLayoutConstraint.activate([
            self.tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            self.tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        self.headerView.configure(tracklist: self.tracklist)
        self.headerView.onPlayAll = { [weak self] in self?.playAll() }
        self.headerView.onShuffle = { [weak self] in self?.playShuffled() }
        self.layoutHeader()
        self.observePlayerState()

        self.loadMetadata()
        self.loadNextPage()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        self.layoutHeader()
    }

    private func observePlayerState() {
        EnginePlayerState.shared.$currentTrack
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.tableView.reloadData() }
            .store(in: &self.cancellables)
    }

    private func layoutHeader() {
        let width = self.tableView.bounds.width > 0 ? self.tableView.bounds.width : view.bounds.width
        guard width > 0 else { return }
        let target = CGSize(width: width, height: 0)
        let height = self.headerView.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        if self.headerView.frame.height != height {
            self.headerView.frame = CGRect(x: 0, y: 0, width: width, height: height)
            self.tableView.tableHeaderView = self.headerView
        }
    }

    private func loadMetadata() {
        Task { [weak self] in
            guard let self else { return }
            guard let fetched = try? await MediaEngineListRunner.shared.fetchMetadata(tracklist: self.tracklist) else { return }
            await MainActor.run {
                self.tracklist = self.tracklist.merging(fetched: fetched)
                self.title = self.tracklist.title
                self.headerView.configure(tracklist: self.tracklist)
                self.layoutHeader()
                EnginePinnedTracklistsStore.shared.refreshIfPinned(self.tracklist)
            }
        }
    }

    private func loadNextPage() {
        guard !self.isLoadingPage else { return }
        self.isLoadingPage = true
        self.tableView.tableFooterView = self.loadingFooter
        self.loadingFooter.startAnimating()

        Task { [weak self] in
            guard let self else { return }
            do {
                let page = try await MediaEngineListRunner.shared.fetchPage(tracklist: self.tracklist, previousResult: self.continuation)
                await MainActor.run {
                    let startIndex = self.tracks.count
                    self.tracks.append(contentsOf: page.tracks)
                    self.continuation = page.continuation
                    self.isLoadingPage = false
                    self.loadingFooter.stopAnimating()
                    self.tableView.tableFooterView = self.continuation == nil ? nil : self.loadingFooter
                    if startIndex == 0 {
                        self.tableView.reloadData()
                    } else {
                        self.tableView.insertRows(at: (startIndex..<self.tracks.count).map { IndexPath(row: $0, section: 0) }, with: .none)
                    }
                }
            } catch {
                await MainActor.run {
                    self.isLoadingPage = false
                    self.loadingFooter.stopAnimating()
                    self.tableView.tableFooterView = nil
                    self.loadError = error.localizedDescription
                    if self.tracks.isEmpty { self.tableView.reloadData() }
                }
            }
        }
    }

    private func playAll() {
        guard let first = self.tracks.first else { return }
        MediaEnginePlaybackRegistry.shared.play(track: first, queue: self.tracks)
    }

    private func playShuffled() {
        let shuffled = self.tracks.shuffled()
        guard let first = shuffled.first else { return }
        MediaEnginePlaybackRegistry.shared.play(track: first, queue: shuffled)
    }

    // MARK: Table

    func tableView(_ tv: UITableView, numberOfRowsInSection section: Int) -> Int {
        self.tracks.isEmpty && self.loadError != nil ? 1 : self.tracks.count
    }

    func tableView(_ tv: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard !self.tracks.isEmpty else {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = .clear
            cell.textLabel?.text = self.loadError ?? "No tracks."
            cell.textLabel?.textColor = LibUI.secondary
            cell.textLabel?.font = .systemFont(ofSize: 13, weight: .medium)
            cell.textLabel?.textAlignment = .center
            cell.selectionStyle = .none
            return cell
        }
        let cell = tv.dequeueReusableCell(withIdentifier: EngineTrackCell.id, for: indexPath) as! EngineTrackCell
        let track = self.tracks[indexPath.row]
        cell.configure(track: track, isNowPlaying: EnginePlayerState.shared.currentTrack == track)
        return cell
    }

    func tableView(_ tv: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { 72 }

    func tableView(_ tv: UITableView, didSelectRowAt indexPath: IndexPath) {
        tv.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < self.tracks.count else { return }
        MediaEnginePlaybackRegistry.shared.play(track: self.tracks[indexPath.row], queue: self.tracks)
    }

    func tableView(_ tv: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard self.continuation != nil, !self.isLoadingPage, indexPath.row >= self.tracks.count - 4 else { return }
        self.loadNextPage()
    }
}

// MARK: - Pinned tracklists (fast access)

/// Dedicated screen listing pinned Source albums/playlists, reachable from
/// the pin icon on the Sources tab. Swipe to unpin, tap to open like any
/// other tracklist result.
final class EnginePinnedTracklistsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private var pinned: [EngineTracklist] = []
    private var cancellables = Set<AnyCancellable>()

    private lazy var tableView: UITableView = {
        let tv = UITableView(frame: .zero, style: .plain)
        tv.register(EngineTracklistCell.self, forCellReuseIdentifier: EngineTracklistCell.id)
        tv.backgroundColor = .clear
        tv.separatorStyle = .none
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }()

    private let emptyStateLabel: UILabel = {
        let l = UILabel()
        l.text = "Pin an album or playlist from a source to find it here fast."
        l.font = .systemFont(ofSize: 14, weight: .medium)
        l.textColor = LibUI.secondary
        l.textAlignment = .center
        l.numberOfLines = 0
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Pinned"
        view.backgroundColor = DS.bgPrimary
        self.installLibraryBackdrop()
        self.tableView.dataSource = self
        self.tableView.delegate = self

        [self.tableView, self.emptyStateLabel].forEach { view.addSubview($0) }
        NSLayoutConstraint.activate([
            self.tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            self.tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            self.tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            self.emptyStateLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            self.emptyStateLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 64),
            self.emptyStateLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 40),
            self.emptyStateLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -40),
        ])

        self.reload()
        NotificationCenter.default.addObserver(forName: .enginePinnedTracklistsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        }
    }

    private func reload() {
        self.pinned = EnginePinnedTracklistsStore.shared.pinnedTracklists
        self.emptyStateLabel.isHidden = !self.pinned.isEmpty
        self.tableView.reloadData()
    }

    func tableView(_ tv: UITableView, numberOfRowsInSection section: Int) -> Int { self.pinned.count }

    func tableView(_ tv: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { 72 }

    func tableView(_ tv: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tv.dequeueReusableCell(withIdentifier: EngineTracklistCell.id, for: indexPath) as! EngineTracklistCell
        cell.configure(tracklist: self.pinned[indexPath.row])
        return cell
    }

    func tableView(_ tv: UITableView, didSelectRowAt indexPath: IndexPath) {
        tv.deselectRow(at: indexPath, animated: true)
        let detailVC = EngineTracklistViewController(tracklist: self.pinned[indexPath.row])
        navigationController?.pushViewController(detailVC, animated: true)
    }

    func tableView(_ tv: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else { return }
        EnginePinnedTracklistsStore.shared.unpin(self.pinned[indexPath.row])
    }
}

// MARK: - Tracklist header (artwork + title/subtitle + Play / Shuffle)

final class EngineTracklistHeaderView: UIView {
    var onPlayAll: (() -> Void)?
    var onShuffle: (() -> Void)?

    private let artworkShadow = UIView()
    private let artworkView: UIImageView = {
        let iv = UIImageView()
        iv.backgroundColor = LibUI.tile
        iv.contentMode = .scaleAspectFill
        iv.layer.cornerRadius = 26
        iv.layer.cornerCurve = .continuous
        iv.layer.borderWidth = 1
        iv.layer.borderColor = UIColor.white.withAlphaComponent(0.1).cgColor
        iv.clipsToBounds = true
        iv.tintColor = LibUI.accentSoft
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()
    private let titleLabel: UILabel = {
        let l = UILabel()
        l.font = libraryRoundedFont(26, .heavy)
        l.textColor = .white
        l.textAlignment = .center
        l.numberOfLines = 2
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()
    private let subtitleLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 14, weight: .medium)
        l.textColor = LibUI.accentSoft
        l.textAlignment = .center
        l.numberOfLines = 2
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()
    private lazy var playButton: UIButton = {
        var cfg = UIButton.Configuration.filled()
        cfg.title = "Play"
        cfg.image = UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        cfg.imagePadding = 6
        cfg.baseBackgroundColor = LibUI.accent
        cfg.baseForegroundColor = .white
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 22, bottom: 11, trailing: 22)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { c in
            var c = c; c.font = .systemFont(ofSize: 15, weight: .semibold); return c
        }
        let b = UIButton(configuration: cfg)
        b.addTarget(self, action: #selector(self.playAllTapped), for: .touchUpInside)
        return b
    }()
    private lazy var shuffleButton: UIButton = {
        var cfg = UIButton.Configuration.filled()
        cfg.title = "Shuffle"
        cfg.image = UIImage(systemName: "shuffle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        cfg.imagePadding = 6
        cfg.baseBackgroundColor = LibUI.card
        cfg.baseForegroundColor = .white
        cfg.cornerStyle = .capsule
        cfg.background.strokeColor = LibUI.stroke
        cfg.background.strokeWidth = 1
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 22, bottom: 11, trailing: 22)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { c in
            var c = c; c.font = .systemFont(ofSize: 15, weight: .semibold); return c
        }
        let b = UIButton(configuration: cfg)
        b.addTarget(self, action: #selector(self.shuffleTapped), for: .touchUpInside)
        return b
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        artworkShadow.translatesAutoresizingMaskIntoConstraints = false
        artworkShadow.layer.shadowColor = UIColor.black.cgColor
        artworkShadow.layer.shadowOpacity = 0.5
        artworkShadow.layer.shadowRadius = 22
        artworkShadow.layer.shadowOffset = CGSize(width: 0, height: 14)
        artworkShadow.addSubview(self.artworkView)

        let buttons = UIStackView(arrangedSubviews: [self.playButton, self.shuffleButton])
        buttons.axis = .horizontal
        buttons.spacing = 10
        buttons.translatesAutoresizingMaskIntoConstraints = false

        [self.artworkShadow, self.titleLabel, self.subtitleLabel, buttons].forEach { addSubview($0) }
        NSLayoutConstraint.activate([
            self.artworkShadow.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            self.artworkShadow.centerXAnchor.constraint(equalTo: centerXAnchor),
            self.artworkShadow.widthAnchor.constraint(equalToConstant: 184),
            self.artworkShadow.heightAnchor.constraint(equalToConstant: 184),

            self.artworkView.topAnchor.constraint(equalTo: self.artworkShadow.topAnchor),
            self.artworkView.leadingAnchor.constraint(equalTo: self.artworkShadow.leadingAnchor),
            self.artworkView.trailingAnchor.constraint(equalTo: self.artworkShadow.trailingAnchor),
            self.artworkView.bottomAnchor.constraint(equalTo: self.artworkShadow.bottomAnchor),

            self.titleLabel.topAnchor.constraint(equalTo: self.artworkShadow.bottomAnchor, constant: 22),
            self.titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            self.titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),

            self.subtitleLabel.topAnchor.constraint(equalTo: self.titleLabel.bottomAnchor, constant: 6),
            self.subtitleLabel.leadingAnchor.constraint(equalTo: self.titleLabel.leadingAnchor),
            self.subtitleLabel.trailingAnchor.constraint(equalTo: self.titleLabel.trailingAnchor),

            buttons.topAnchor.constraint(equalTo: self.subtitleLabel.bottomAnchor, constant: 18),
            buttons.centerXAnchor.constraint(equalTo: centerXAnchor),
            buttons.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func playAllTapped() { self.onPlayAll?() }
    @objc private func shuffleTapped() { self.onShuffle?() }

    private lazy var artworkBinder = EngineArtworkBinder(artworkView)

    func configure(tracklist: EngineTracklist) {
        self.titleLabel.text = tracklist.title
        let type = tracklist.tracklistType == .album ? "Album" : "Playlist"
        var parts = [type]
        if let year = tracklist.year { parts.append(String(year)) }
        if let subtitle = tracklist.subtitle, !subtitle.isEmpty { parts.append(subtitle) }
        if let count = tracklist.formattedTrackCount { parts.append(count) }
        self.subtitleLabel.text = parts.joined(separator: " · ")

        let symbol = tracklist.tracklistType == .album ? "square.stack" : "music.note.list"
        let placeholder = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 56, weight: .light))
        self.artworkBinder.set(urlString: tracklist.highResArtworkUrl ?? tracklist.lowResArtworkUrl, placeholder: placeholder)
    }
}

// MARK: - Mini player bar (clone of MusicView.miniPlayer)

final class EngineMiniPlayerBar: UIView {
    var onTap: (() -> Void)?

    private let artworkView: UIImageView = {
        let iv = UIImageView()
        iv.backgroundColor = LibUI.tile
        iv.contentMode = .scaleAspectFill
        iv.layer.cornerRadius = 10
        iv.layer.cornerCurve = .continuous
        iv.clipsToBounds = true
        iv.tintColor = LibUI.accentSoft
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()
    private lazy var artworkBinder = EngineArtworkBinder(artworkView)
    private let titleLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 15, weight: .semibold)
        l.textColor = .white
        return l
    }()
    private let subtitleLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 12)
        l.textColor = LibUI.secondary
        return l
    }()
    private let playPauseButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let progressFill = UIView()
    private var fraction: CGFloat = 0
    private var cancellable: AnyCancellable?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = LibUI.bar
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = LibUI.stroke.cgColor
        clipsToBounds = true

        let textStack = UIStackView(arrangedSubviews: [self.titleLabel, self.subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        for b in [self.playPauseButton, self.nextButton] {
            b.tintColor = .white
            b.translatesAutoresizingMaskIntoConstraints = false
        }
        self.nextButton.setImage(UIImage(systemName: "forward.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)), for: .normal)
        self.playPauseButton.addTarget(self, action: #selector(self.playPauseTapped), for: .touchUpInside)
        self.nextButton.addTarget(self, action: #selector(self.nextTapped), for: .touchUpInside)

        self.progressFill.backgroundColor = LibUI.accent

        [self.artworkView, textStack, self.playPauseButton, self.nextButton, self.progressFill].forEach { addSubview($0) }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.barTapped)))

        NSLayoutConstraint.activate([
            self.artworkView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            self.artworkView.centerYAnchor.constraint(equalTo: centerYAnchor),
            self.artworkView.widthAnchor.constraint(equalToConstant: 44),
            self.artworkView.heightAnchor.constraint(equalToConstant: 44),

            textStack.leadingAnchor.constraint(equalTo: self.artworkView.trailingAnchor, constant: 12),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(equalTo: self.playPauseButton.leadingAnchor, constant: -8),

            self.nextButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            self.nextButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            self.nextButton.widthAnchor.constraint(equalToConstant: 34),
            self.nextButton.heightAnchor.constraint(equalToConstant: 38),

            self.playPauseButton.trailingAnchor.constraint(equalTo: self.nextButton.leadingAnchor),
            self.playPauseButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            self.playPauseButton.widthAnchor.constraint(equalToConstant: 38),
            self.playPauseButton.heightAnchor.constraint(equalToConstant: 38),
        ])

        self.cancellable = EnginePlayerState.shared.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshProgress() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.progressFill.frame = CGRect(x: 0, y: bounds.height - 2, width: bounds.width * self.fraction, height: 2)
    }

    private func refreshProgress() {
        self.fraction = CGFloat(min(max(EnginePlayerState.shared.progressFraction, 0), 1))
        self.setNeedsLayout()
    }

    @objc private func playPauseTapped() { MediaEnginePlaybackRegistry.shared.togglePlayPause() }
    @objc private func nextTapped() { MediaEnginePlaybackRegistry.shared.next() }
    @objc private func barTapped() { self.onTap?() }

    func configure(track: EngineTrack?, isPlaying: Bool) {
        self.titleLabel.text = track?.title ?? "Not Playing"
        self.subtitleLabel.text = track?.subtitle ?? track?.formattedDuration ?? "—"
        let symbol = isPlaying ? "pause.fill" : "play.fill"
        self.playPauseButton.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)), for: .normal)
        self.artworkBinder.set(
            urlString: track?.lowResArtworkUrl ?? track?.highResArtworkUrl,
            placeholder: UIImage(systemName: "music.note", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        )
        self.refreshProgress()
    }
}

// MARK: - Now playing for Engine tracks (clone of MusicNowPlayingView)

private struct EngineArtworkView: View {
    let urlString: String?
    var side: CGFloat
    var corner: CGFloat = 12
    var iconSize: CGFloat = 19

    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .frame(width: side, height: side)
            .overlay {
                ZStack {
                    LibraryTheme.tile
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: "music.note")
                            .font(.system(size: iconSize, weight: .medium))
                            .foregroundColor(LibraryTheme.accentSoft)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .task(id: urlString) {
                guard let urlString else { image = nil; return }
                if let cached = EngineArtworkLoader.shared.cachedImage(for: urlString) {
                    image = cached
                    return
                }
                image = await EngineArtworkLoader.shared.load(urlString)
            }
    }
}

struct EngineNowPlayingView: View {
    @ObservedObject private var state = EnginePlayerState.shared
    @Environment(\.dismiss) private var dismiss
    @State private var art: UIImage?

    private var artworkURL: String? {
        state.currentTrack?.highResArtworkUrl ?? state.currentTrack?.lowResArtworkUrl
    }

    var body: some View {
        GeometryReader { geo in
            let artSide = max(min(geo.size.width - 56, geo.size.height * 0.42), 160)

            ZStack {
                background(size: geo.size)

                VStack(spacing: 0) {
                    topBar.padding(.top, 18)
                    Spacer(minLength: 12)
                    artwork(side: artSide)
                    Spacer(minLength: 22)
                    titleBlock

                    EngineSeekBar(state: state) { MediaEnginePlaybackRegistry.shared.seek(to: $0) }
                        .padding(.top, 22)

                    if let error = state.errorMessage {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundColor(.red.opacity(0.9))
                            .multilineTextAlignment(.center)
                            .padding(.top, 6)
                    }

                    controls.padding(.top, 14)
                    Spacer(minLength: 28)
                }
                .padding(.horizontal, 28)
            }
        }
        .task(id: artworkURL) {
            guard let artworkURL else { art = nil; return }
            if let cached = EngineArtworkLoader.shared.cachedImage(for: artworkURL) {
                art = cached
                return
            }
            art = await EngineArtworkLoader.shared.load(artworkURL)
        }
        .preferredColorScheme(.dark)
    }

    private func background(size: CGSize) -> some View {
        ZStack {
            LibraryBackground()
            if let art {
                Image(uiImage: art)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .blur(radius: 80)
                    .saturation(1.3)
                    .brightness(-0.25)
                    .opacity(0.55)
                    .clipped()
            }
            LinearGradient(
                colors: [Color.black.opacity(0.15), Color.black.opacity(0.78)],
                startPoint: .top, endPoint: .bottom
            )
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .buttonStyle(.plain)

            Spacer()
            AppHeaderTheme.eyebrowText("NOW PLAYING")
            Spacer()

            Color.clear.frame(width: 40, height: 40)
        }
    }

    private func artwork(side: CGFloat) -> some View {
        EngineArtworkView(urlString: artworkURL, side: side, corner: 28, iconSize: 80)
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(Color.white.opacity(0.1), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.55), radius: 28, y: 16)
            .scaleEffect(state.isPlaying ? 1 : 0.9)
            .animation(.spring(response: 0.45, dampingFraction: 0.75), value: state.isPlaying)
            .frame(maxWidth: .infinity)
    }

    private var titleBlock: some View {
        VStack(spacing: 6) {
            Text(state.currentTrack?.title ?? "")
                .font(.system(size: 26, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(.center)

            if let subtitle = state.currentTrack?.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(LibraryTheme.accentSoft)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Button { MediaEnginePlaybackRegistry.shared.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 60)
            }

            Button { MediaEnginePlaybackRegistry.shared.togglePlayPause() } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 78, height: 78)
                    .background(Circle().fill(LibraryTheme.fab))
                    .shadow(color: LibraryTheme.fab.opacity(0.5), radius: 16, y: 4)
                    .frame(maxWidth: .infinity)
            }

            Button { MediaEnginePlaybackRegistry.shared.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
        }
        .padding(.horizontal, 12)
        .buttonStyle(MusicPressStyle())
    }
}

/// Same capsule scrubber as `MusicSeekBar`, driven by `EnginePlayerState`.
private struct EngineSeekBar: View {
    @ObservedObject var state: EnginePlayerState
    let onSeek: (Double) -> Void
    @State private var scrub: Double?

    private var fraction: Double {
        if let scrub { return scrub }
        return state.duration > 0 ? min(max(state.currentTime / state.duration, 0), 1) : 0
    }

    var body: some View {
        let dragging = scrub != nil
        let shownTime = fraction * state.duration

        VStack(spacing: 8) {
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule().fill(Color.white)
                        .frame(width: max(w * fraction, 0))
                }
                .frame(height: dragging ? 10 : 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in scrub = min(max(v.location.x / w, 0), 1) }
                        .onEnded { v in
                            let f = min(max(v.location.x / w, 0), 1)
                            onSeek(f * state.duration)
                            scrub = nil
                        }
                )
                .animation(.easeOut(duration: 0.15), value: dragging)
            }
            .frame(height: 24)

            HStack {
                Text(musicTime(shownTime))
                Spacer()
                Text("-" + musicTime(max(state.duration - shownTime, 0)))
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundColor(LibraryTheme.secondary)
        }
    }
}
