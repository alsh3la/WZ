//
//  MusicSourcesModel.swift
//  Grim
//
//  Created by rs on 27/11/2026.
//


//
//  MusicSources.swift
//  Grim
//
//  Sources (Engine add-ons) merged into the Music tab as its own section
//  (For You · Songs · Sources · Playlists · Artists · Albums).
//
//  - MusicSourcesModel        installed sources, on/off, debounced search across enabled sources,
//                             recent searches, and a light mirror of the Engine's now-playing track
//  - MusicRemoteArtwork       remote cover (EngineArtworkLoader)
//  - MusicEngineTracklistCard album / playlist result card (tap = open, long-press = pin)
//  - MusicEngineMiniPlayer    mini player for Engine playback (same design as the local one)
//  - EngineScreenHost         Add Source / Source File (existing UIKit screens) in a sheet
//
//  Playback, search scripts, context gathering and pinning are the existing Engine pieces
//  (EngineAudioSession.swift / EngineSourceConfig.swift); nothing here duplicates them.
//

import SwiftUI
import UIKit
import Combine

// MARK: - Model

@MainActor
final class MusicSourcesModel: ObservableObject {
    static let shared = MusicSourcesModel()

    @Published private(set) var sources: [EngineSourceConfig] = []
    @Published private(set) var enabled: Set<String> = []
    @Published var query = "" {
        didSet { if query != oldValue { scheduleSearch() } }
    }
    @Published private(set) var tracks: [EngineTrack] = []
    @Published private(set) var tracklists: [EngineTracklist] = []
    @Published private(set) var isSearching = false
    @Published private(set) var status: String?
    @Published private(set) var recent: [String] = []

    /// Engine now-playing, without the 4×/s progress ticks (so MusicView doesn't re-render on every tick).
    @Published private(set) var nowTrack: EngineTrack?
    @Published private(set) var nowPlaying = false

    private var searchTask: Task<Void, Never>?
    private var started = false
    private var bag = Set<AnyCancellable>()
    private let recentKey = "music.sources.recentSearches"

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private init() {
        recent = UserDefaults.standard.stringArray(forKey: recentKey) ?? []
        reload()

        for name: Notification.Name in [.engineSourceAdded, .engineSourceRemoved, .engineSourceToggled] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.reload() }
            }
        }

        EnginePlayerState.shared.$currentTrack
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] t in self?.nowTrack = t }
            .store(in: &bag)
        EnginePlayerState.shared.$isPlaying
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] p in self?.nowPlaying = p }
            .store(in: &bag)
    }

    /// Called when the Sources section first shows. Sources with a `context` block need it
    /// gathered before their scripts return anything.
    func start() {
        guard !started else { return }
        started = true
        MediaEngineContextProvider.shared.startMonitoring()
    }

    func reload() {
        sources = MediaEngineStore.shared.allSources
        enabled = Set(sources.filter { MediaEngineStore.shared.isEnabled(id: $0.id) }.map(\.id))
    }

    func toggle(_ s: EngineSourceConfig) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        MediaEngineStore.shared.setEnabled(id: s.id, enabled: !enabled.contains(s.id))
        if !trimmedQuery.isEmpty { scheduleSearch(immediately: true) }
    }

    func remove(_ s: EngineSourceConfig) {
        MediaEngineStore.shared.remove(id: s.id)
    }

    func clearRecent() {
        recent = []
        UserDefaults.standard.set(recent, forKey: recentKey)
    }

    // MARK: Search

    func scheduleSearch(immediately: Bool = false) {
        searchTask?.cancel()
        let q = trimmedQuery
        guard !q.isEmpty else {
            tracks = []
            tracklists = []
            status = nil
            isSearching = false
            return
        }
        searchTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .milliseconds(450)) }   // typing debounce
            guard !Task.isCancelled else { return }
            await self?.run(q)
        }
    }

    private func run(_ query: String) async {
        let enabledSources = MediaEngineStore.shared.enabledSources
        guard !enabledSources.isEmpty else {
            tracks = []
            tracklists = []
            status = "No sources are on — tap a source above to turn it on."
            return
        }
        start()
        isSearching = true
        status = nil
        defer { if !Task.isCancelled { isSearching = false } }

        var foundTracks: [EngineTrack] = []
        var foundLists: [EngineTracklist] = []
        var firstError: Error?

        await withTaskGroup(of: (tracks: [EngineTrack], tracklists: [EngineTracklist], error: Error?).self) { group in
            for source in enabledSources {
                group.addTask {
                    // Same per-source flow as the old Sources screen: wait for context, then run
                    // songs / albums / playlists. `noSearchScript` = category not supported (not an error).
                    var songs: [EngineTrack] = []
                    var albums: [EngineTracklist] = []
                    var playlists: [EngineTracklist] = []
                    var sourceError: Error?
                    do {
                        try await MediaEngineContextProvider.shared.waitForFirstContextGather(sourceId: source.id)
                    } catch {
                        return ([], [], error)
                    }
                    do { songs = try await MediaEngineSearchRunner.shared.search(query: query, in: source) }
                    catch { if MusicSourcesModel.isMeaningful(error) { sourceError = sourceError ?? error } }
                    do { albums = try await MediaEngineSearchRunner.shared.searchAlbums(query: query, in: source) }
                    catch { if MusicSourcesModel.isMeaningful(error) { sourceError = sourceError ?? error } }
                    do { playlists = try await MediaEngineSearchRunner.shared.searchPlaylists(query: query, in: source) }
                    catch { if MusicSourcesModel.isMeaningful(error) { sourceError = sourceError ?? error } }
                    return (songs, albums + playlists, sourceError)
                }
            }
            for await batch in group {
                foundTracks.append(contentsOf: batch.tracks)
                foundLists.append(contentsOf: batch.tracklists)
                if firstError == nil { firstError = batch.error }
            }
        }

        guard !Task.isCancelled, query == trimmedQuery else { return }
        var seenTracks = Set<EngineTrack>()
        var seenLists = Set<EngineTracklist>()
        tracks = foundTracks.filter { seenTracks.insert($0).inserted }
        tracklists = foundLists.filter { seenLists.insert($0).inserted }

        if tracks.isEmpty && tracklists.isEmpty {
            status = firstError.map { "Search failed: \($0.localizedDescription)" }
                ?? "No results across your enabled sources."
        } else {
            status = nil
            remember(query)
        }
    }

    private func remember(_ q: String) {
        guard q.count >= 2 else { return }
        recent.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        recent.insert(q, at: 0)
        if recent.count > 8 { recent.removeLast(recent.count - 8) }
        UserDefaults.standard.set(recent, forKey: recentKey)
    }

    nonisolated static func isMeaningful(_ error: Error) -> Bool {
        if case EngineRuntimeError.noSearchScript = error { return false }
        if error is CancellationError { return false }
        return true
    }
}

// MARK: - Remote artwork

struct MusicRemoteArtwork: View {
    let urlString: String?
    let side: CGFloat
    var corner: CGFloat = 12
    var symbol: String = "music.note"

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
                        Image(systemName: symbol)
                            .font(.system(size: max(side * 0.28, 14), weight: .medium))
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

// MARK: - Album / playlist card

struct MusicEngineTracklistCard: View {
    let tracklist: EngineTracklist
    var side: CGFloat = 150
    let action: () -> Void

    var body: some View {
        let isAlbum = tracklist.tracklistType == .album
        let pinned = EnginePinnedTracklistsStore.shared.isPinned(tracklist)
        let sourceName = MediaEngineStore.shared.source(id: tracklist.mediaSourceId)?.name
        let detail = [isAlbum ? "Album" : "Playlist", tracklist.subtitle, sourceName]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")

        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                MusicRemoteArtwork(urlString: tracklist.highResArtworkUrl ?? tracklist.lowResArtworkUrl,
                                   side: side, corner: 18,
                                   symbol: isAlbum ? "square.stack" : "music.note.list")
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1))
                    .overlay(alignment: .topLeading) {
                        if pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 24, height: 24)
                                .background(Circle().fill(Color.black.opacity(0.55)))
                                .padding(8)
                        }
                    }
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 6)

                VStack(alignment: .leading, spacing: 2) {
                    Text(tracklist.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                    Text(detail)
                        .font(.system(size: 13))
                        .foregroundColor(LibraryTheme.secondary)
                }
                .lineLimit(1)
            }
            .frame(width: side, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MusicPressStyle())
        .contextMenu {
            Button { action() } label: { Label("Open", systemImage: isAlbum ? "square.stack" : "music.note.list") }
            Button { EnginePinnedTracklistsStore.shared.togglePin(tracklist) } label: {
                Label(pinned ? "Unpin" : "Pin for Fast Access", systemImage: pinned ? "pin.slash" : "pin")
            }
        }
    }
}

// MARK: - Engine mini player (same design as the local mini player)

/// Tap = Now Playing · swipe ← / → = next / previous · swipe down (or long-press → Stop) = close.
struct MusicEngineMiniPlayer: View {
    let onOpen: () -> Void

    @ObservedObject private var state = EnginePlayerState.shared
    @State private var drag: CGSize = .zero

    var body: some View {
        let registry = MediaEnginePlaybackRegistry.shared
        let track = state.currentTrack
        let dx = max(min(drag.width, 80), -80)
        let dy = max(drag.height, 0)
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

        HStack(spacing: 12) {
            MusicRemoteArtwork(urlString: track?.lowResArtworkUrl ?? track?.highResArtworkUrl, side: 50, corner: 14)
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 8, y: 4)
                .scaleEffect(state.isPlaying ? 1 : 0.9)
                .animation(.spring(response: 0.4, dampingFraction: 0.7), value: state.isPlaying)

            VStack(alignment: .leading, spacing: 4) {
                Text(track?.title ?? "")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    MusicEqualizerBars(playing: state.isPlaying)
                        .scaleEffect(0.8, anchor: .leading)
                        .frame(width: 12)
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.white.opacity(0.7))
                    if let error = state.errorMessage {
                        Text(error)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.red.opacity(0.9))
                            .lineLimit(1)
                    } else {
                        Text(track?.subtitle ?? track?.formattedDuration ?? "")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)

            Button { registry.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 15))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(width: 30, height: 44)
            }
            .accessibilityLabel("Previous")

            Button { registry.togglePlayPause() } label: {
                EngineRingPlayButton(fraction: state.progressFraction, isPlaying: state.isPlaying)
            }
            .accessibilityLabel(state.isPlaying ? "Pause" : "Play")

            Button { registry.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 15))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(width: 30, height: 44)
            }
            .accessibilityLabel("Next")
        }
        .buttonStyle(MusicPressStyle())
        .padding(.leading, 10).padding(.trailing, 10).padding(.vertical, 10)
        .background(shape.fill(LibraryTheme.bar))
        .overlay(shape.strokeBorder(LibraryTheme.stroke, lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 20, y: 10)
        .contentShape(shape)
        .onTapGesture { onOpen() }
        .offset(x: dx * 0.5, y: dy)
        .opacity(1 - Double(dy) / 220)
        .gesture(
            DragGesture(minimumDistance: 16)
                .onChanged { drag = $0.translation }
                .onEnded { v in
                    let w = v.translation.width, h = v.translation.height
                    if h > 60, h > abs(w) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        registry.stop()
                    } else if abs(w) > 70, abs(w) > abs(h) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if w < 0 { registry.next() } else { registry.previous() }
                    }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { drag = .zero }
                }
        )
        .contextMenu {
            Button { registry.togglePlayPause() } label: {
                Label(state.isPlaying ? "Pause" : "Play", systemImage: state.isPlaying ? "pause" : "play")
            }
            Button { registry.next() } label: { Label("Next", systemImage: "forward") }
            Button { registry.previous() } label: { Label("Previous", systemImage: "backward") }
            Button(role: .destructive) { registry.stop() } label: {
                Label("Stop & Close Player", systemImage: "xmark.circle")
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }
}

private struct EngineRingPlayButton: View {
    let fraction: Double
    let isPlaying: Bool

    var body: some View {
        let f = min(max(fraction, 0), 1)
        ZStack {
            Circle().stroke(Color.white.opacity(0.16), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: f)
                .stroke(LibraryTheme.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.25), value: f)
            Circle().fill(Color.white).padding(5)
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.black)
                .offset(x: isPlaying ? 0 : 1)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: 46, height: 46)
    }
}

// MARK: - Add Source / Source File (existing UIKit screens)

struct EngineScreenHost: UIViewControllerRepresentable {
    enum Screen: Identifiable {
        case add
        case file(id: String, name: String)

        var id: String {
            switch self {
            case .add:              return "add"
            case .file(let id, _):  return "file-" + id
            }
        }
    }

    let screen: Screen
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UINavigationController {
        let vc: UIViewController
        switch screen {
        case .add:                    vc = AddEngineSourceViewController()
        case .file(let id, let name): vc = EngineSourceFileViewController(sourceId: id, sourceName: name)
        }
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