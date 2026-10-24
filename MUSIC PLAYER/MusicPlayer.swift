//
//  MusicViews.swift
//  Music tab: artwork view, MusicView, now playing, seek bar.
//

import SwiftUI
import UIKit
import Combine
import AVFoundation
import MediaPlayer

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
    @ObservedObject private var driveLibrary = DriveMusicLibrary.shared
    @ObservedObject private var driveStore = DriveMusicStore.shared
    @ObservedObject private var auth = GoogleAuth.shared
    @ObservedObject private var downloader = DriveMusicDownloader.shared
    @ObservedObject private var player = MusicPlayerEngine.shared
    @AppStorage("music.cloudEnabled") private var cloudEnabled = true

    @State private var query = ""
    @State private var showNowPlaying = false
    @State private var sourcesDestination: SourcesDestination?
    @State private var pinned: [EngineTracklist] = EnginePinnedTracklistsStore.shared.pinnedTracklists
    @State private var openTracklist: EngineTracklist?
    @State private var openDriveFolder: DriveMusicFolder?
    @State private var showDrivePicker = false
    @State private var editingTrack: MusicTrack?
    @State private var miniDrag: CGSize = .zero
    @AppStorage("music.pinnedCollapsed") private var pinnedCollapsed = false

    private enum SourcesDestination: String, Identifiable {
        case browse, add
        var id: String { rawValue }
    }

    /// Local + Google Drive songs in one list, sorted by title.
    private var allTracks: [MusicTrack] {
        guard cloudEnabled, !driveLibrary.tracks.isEmpty else { return library.tracks }
        // A Drive song that was downloaded (same file name exists locally) shows once, as the local copy.
        let localNames = Set(library.tracks.map { $0.url.deletingPathExtension().lastPathComponent.lowercased() })
        let cloud = driveLibrary.tracks.filter { !localNames.contains($0.title.lowercased()) }
        return (library.tracks + cloud)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private var shown: [MusicTrack] {
        guard !query.isEmpty else { return allTracks }
        return allTracks.filter {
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

    private var hasDriveMatches: Bool {
        cloudEnabled && driveStore.folders.contains { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var isScanning: Bool { library.isLoading || driveLibrary.isLoading }

    /// Re-run the Drive crawl whenever the shortcuts or sign-in state change.
    private var driveKey: String {
        "\(auth.isSignedIn)|\(cloudEnabled)|" + driveStore.folders.map(\.id).joined(separator: ",")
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
            }

            // Drive folder shortcuts (browse a folder / remove a shortcut)
            if cloudEnabled {
                DriveMusicSection(query: query) { openDriveFolder = $0 }
            }

            if (!shownPinned.isEmpty || hasDriveMatches) && !shown.isEmpty {
                Text("SONGS")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(0.6)
                    .foregroundColor(LibraryTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 12, leading: 30, bottom: 4, trailing: 30))
            }

            ForEach(shown) { track in
                HStack(spacing: 8) {
                    Button { player.play(track, in: shown) } label: { row(track) }
                        .buttonStyle(.plain)
                    if track.isCloud { downloadButton(track) }
                }
                .listRowBackground(LibraryRowBackground())
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                .contextMenu {
                    Button { player.playNext(track) } label: { Label("Play Next", systemImage: "text.insert") }
                    Button { player.addToQueue(track) } label: { Label("Add to Queue", systemImage: "text.append") }
                    if track.isCloud {
                        Button { downloader.download(track) } label: {
                            Label("Download to Library", systemImage: "arrow.down.circle")
                        }
                    } else {
                        Button { editingTrack = track } label: { Label("Edit Tags", systemImage: "tag") }
                        ShareLink(item: track.url)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .libraryBackground()
        .overlay { if shown.isEmpty && shownPinned.isEmpty && !hasDriveMatches { emptyState } }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if player.current != nil {
                    miniPlayer
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                Color.clear.frame(height: bottomInset)
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: player.current != nil)
        }
        .task { await library.reload() }
        .task(id: driveKey) { await driveLibrary.reload() }
        .refreshable {
            await library.reload()
            await driveLibrary.reload(force: true)
        }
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
        .sheet(item: $openDriveFolder) { folder in
            DriveMusicFolderView(folder: folder)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showDrivePicker) {
            DriveMusicPickerSheet { driveStore.add($0); cloudEnabled = true }
        }
        .sheet(item: $editingTrack) { track in
            MusicTagEditorView(track: track)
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
        .alert("Download failed", isPresented: Binding(get: { downloader.errorText != nil },
                                                      set: { if !$0 { downloader.errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(downloader.errorText ?? "") }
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
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                        Text("Play")
                    }
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundColor(.white)
                        .padding(.horizontal, 22).padding(.vertical, 11)
                        .background(Capsule().fill(LibraryTheme.accent))
                }
                Button { player.playShuffled(shown) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "shuffle")
                        Text("Shuffle")
                    }
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundColor(.white)
                        .padding(.horizontal, 22).padding(.vertical, 11)
                        .background(Capsule().fill(LibraryTheme.card))
                        .overlay(Capsule().stroke(LibraryTheme.stroke, lineWidth: 1))
                }
                if driveLibrary.isLoading { ProgressView().padding(.leading, 4) }
                Spacer()
                Text("\(shown.count) song\(shown.count == 1 ? "" : "s")")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(0.6)
                    .foregroundColor(LibraryTheme.secondary)
            }
            .buttonStyle(.plain)
            .disabled(shown.isEmpty)

            if showsSourcesEntry { sourcesMenu }
            driveAddButton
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

    /// Always visible (independent of `showsSourcesEntry`): add a folder, or switch cloud music on / off.
    private var driveAddButton: some View {
        Menu {
            Button { showDrivePicker = true } label: {
                Label("Add Drive Folder", systemImage: "plus.circle")
            }
            Toggle(isOn: $cloudEnabled) {
                Label("Show Cloud Music", systemImage: "icloud")
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: cloudEnabled ? "icloud.fill" : "icloud.slash")
                Text(cloudEnabled ? "Google Drive" : "Cloud Music Off")
                Spacer()
                Image(systemName: cloudEnabled ? "plus" : "ellipsis")
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(cloudEnabled ? LibraryTheme.accentSoft : LibraryTheme.secondary)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .libraryCard(corner: 16)
        }
    }

    /// Download a streamed Drive song into the Library.
    private func downloadButton(_ t: MusicTrack) -> some View {
        let busy = t.driveFileID.map { downloader.active.contains($0) } ?? false
        return Button { downloader.download(t) } label: {
            Group {
                if busy { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.down.circle").font(.system(size: 20, weight: .regular)) }
            }
            .foregroundColor(LibraryTheme.accent)
            .frame(width: 34, height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel("Download to Library")
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            LibraryIconTile(symbol: isScanning ? "hourglass" : "music.note", side: 56)
            Text(isScanning ? "Scanning…" : (allTracks.isEmpty ? "No music yet" : "No matches"))
                .font(.headline).foregroundColor(.white)
            if allTracks.isEmpty && !isScanning {
                Text("Download or import audio into your Library, or add a Drive folder")
                    .font(.subheadline).foregroundColor(LibraryTheme.secondary)
                    .multilineTextAlignment(.center)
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
                HStack(spacing: 5) {
                    if t.isCloud {
                        Image(systemName: "icloud.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(LibraryTheme.accentSoft)
                    }
                    Text(t.isCloud ? t.album : t.subtitle)
                        .font(.system(size: 13))
                        .foregroundColor(LibraryTheme.secondary)
                        .lineLimit(1)
                }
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

    /// Floating player. Tap = Now Playing · swipe ← / → = next / previous · swipe down = stop & close.
    private var miniPlayer: some View {
        let dx = max(min(miniDrag.width, 80), -80)
        let dy = max(miniDrag.height, 0)
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        return VStack(spacing: 9) {
            HStack(spacing: 12) {
                MusicArtworkView(url: player.current?.url, side: 46, corner: 12)
                    .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                    .scaleEffect(player.isPlaying ? 1 : 0.92)
                    .animation(.spring(response: 0.4, dampingFraction: 0.7), value: player.isPlaying)

                VStack(alignment: .leading, spacing: 2) {
                    Text(player.current?.title ?? "")
                        .font(.system(size: 15, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                    HStack(spacing: 5) {
                        if player.current?.isCloud == true {
                            Image(systemName: "icloud.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(LibraryTheme.accentSoft)
                        }
                        Text(player.current.map { $0.artist.isEmpty ? "Unknown Artist" : $0.artist } ?? "")
                            .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)

                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold)).foregroundColor(.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(LibraryTheme.accent))
                        .contentTransition(.symbolEffect(.replace))
                }
                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 16)).foregroundColor(.white)
                        .frame(width: 32, height: 40)
                }
                Button { player.stop() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold)).foregroundColor(LibraryTheme.secondary)
                        .frame(width: 26, height: 40)
                }
                .accessibilityLabel("Stop and close player")
            }
            .buttonStyle(MusicPressStyle())

            MiniProgressLine(progress: player.progress)
                .padding(.horizontal, 4)
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 11)
        .background(shape.fill(LibraryTheme.bar))
        .overlay(shape.stroke(LibraryTheme.stroke, lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 16, y: 6)
        .contentShape(shape)
        .onTapGesture { showNowPlaying = true }
        .offset(x: dx * 0.5, y: dy)
        .opacity(1 - Double(dy) / 220)
        .gesture(
            DragGesture(minimumDistance: 16)
                .onChanged { miniDrag = $0.translation }
                .onEnded { v in
                    let w = v.translation.width, h = v.translation.height
                    if h > 60, h > abs(w) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        player.stop()
                    } else if abs(w) > 70, abs(w) > abs(h) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if w < 0 { player.next() } else { player.previous() }
                    }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { miniDrag = .zero }
                }
        )
        .contextMenu {
            Button { player.toggle() } label: {
                Label(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause" : "play")
            }
            Button { player.next() } label: { Label("Next", systemImage: "forward") }
            Button(role: .destructive) { player.stop() } label: {
                Label("Stop & Close Player", systemImage: "xmark.circle")
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}

private struct MiniProgressLine: View {
    @ObservedObject var progress: MusicProgress

    var body: some View {
        GeometryReader { geo in
            let f = progress.duration > 0 ? min(max(progress.time / progress.duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(LibraryTheme.accent).frame(width: geo.size.width * f)
            }
        }
        .frame(height: 3)
    }
}

// MARK: - Now playing

struct MusicNowPlayingView: View {
    @ObservedObject private var player = MusicPlayerEngine.shared
    @Environment(\.dismiss) private var dismiss
    @State private var art: UIImage?
    @StateObject private var lyrics = MusicLyricsModel()
    @State private var showLyrics = false
    @State private var showTagEditor = false
    @Namespace private var artNS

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

                    if showLyrics {
                        compactHeader
                            .padding(.top, 14)

                        MusicLyricsView(state: lyrics.state, progress: player.progress,
                                        onSeek: { player.seek(to: $0) },
                                        onEditLyrics: editLyricsAction)
                            .frame(maxHeight: .infinity)
                            .padding(.top, 6)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else {
                        Spacer(minLength: 12)

                        artwork(side: artSide)

                        Spacer(minLength: 22)

                        titleBlock
                    }

                    MusicSeekBar(progress: player.progress) { player.seek(to: $0) }
                        .padding(.top, showLyrics ? 8 : 22)

                    controls
                        .padding(.top, 14)

                    Spacer(minLength: showLyrics ? 12 : 28)
                }
                .padding(.horizontal, 28)
                .animation(.spring(response: 0.5, dampingFraction: 0.85), value: showLyrics)
            }
        }
        .task(id: player.current?.id) {
            guard let url = player.current?.url else { art = nil; return }
            art = await MusicArtworkStore.shared.image(for: url)
        }
        .task(id: player.current?.id) { await lyrics.load(for: player.current?.url) }
        .sheet(isPresented: $showTagEditor, onDismiss: reloadAfterEdit) {
            if let t = player.current {
                MusicTagEditorView(track: t, startOnLyrics: true)
                    .presentationDragIndicator(.visible)
            }
        }
        .preferredColorScheme(.dark)
    }

    /// nil for Drive streams (can't be edited), which hides the button on the empty lyrics screen.
    private var editLyricsAction: (() -> Void)? {
        guard let c = player.current, !c.isCloud else { return nil }
        return { showTagEditor = true }
    }

    private func reloadAfterEdit() {
        guard let url = player.current?.url else { return }
        Task {
            art = await MusicArtworkStore.shared.image(for: url)
            await lyrics.load(for: url)
        }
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

            lyricsButton
        }
    }

    private var lyricsButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { showLyrics.toggle() }
        } label: {
            Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(showLyrics ? LibraryTheme.accent : .white)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.white.opacity(showLyrics ? 0.18 : 0.1)))
                .opacity(lyrics.hasLyrics || showLyrics ? 1 : 0.5)   // dim when this song has none
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showLyrics ? "Hide lyrics" : "Show lyrics")
        .contextMenu {
            if let edit = editLyricsAction {
                Button(action: edit) { Label("Edit Lyrics", systemImage: "pencil") }
            }
        }
    }

    /// Small cover + title row shown above the lyrics.
    private var compactHeader: some View {
        HStack(spacing: 14) {
            MusicArtworkView(url: player.current?.url, side: 56, corner: 12, iconSize: 22)
                .matchedGeometryEffect(id: "art", in: artNS)
            VStack(alignment: .leading, spacing: 3) {
                Text(player.current?.title ?? "")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundColor(.white).lineLimit(1)
                Text(player.current.map { $0.artist.isEmpty ? "Unknown Artist" : $0.artist } ?? "")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(LibraryTheme.accentSoft).lineLimit(1)
            }
            Spacer(minLength: 0)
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
            .matchedGeometryEffect(id: "art", in: artNS)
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

            HStack(spacing: 6) {
                if player.current?.isCloud == true {
                    Image(systemName: "icloud.fill")
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(player.current.map { $0.artist.isEmpty ? "Unknown Artist" : $0.artist } ?? "")
                    .lineLimit(1)
            }
            .font(.system(size: 17, weight: .medium))
            .foregroundColor(LibraryTheme.accentSoft)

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
struct MusicPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// Thin capsule scrubber: grows while dragging, seeks on release.
struct MusicSeekBar: View {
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
