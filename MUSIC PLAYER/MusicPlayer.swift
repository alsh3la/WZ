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
    @State private var route: Route = .library
    @State private var detailID: UUID?
    @State private var addToPlaylistTrack: MusicTrack?
    @ObservedObject private var playlistStore = MusicPlaylistStore.shared
    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""
    @AppStorage("music.shelfCollapsed") private var shelfCollapsed = false
    @AppStorage("music.songSort") private var songSort: SongSort = .title

    /// Library -> Playlists -> one playlist. Pages slide inside this view (no sheet).
    private enum Route: Equatable {
        case library, playlists, playlist(UUID)
        var depth: Int {
            switch self { case .library: return 0; case .playlists: return 1; case .playlist: return 2 }
        }
    }

    private func go(_ r: Route) {
        if case .playlist(let id) = r { detailID = id }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.88)) { route = r }
    }

    private enum SourcesDestination: String, Identifiable {
        case browse, add
        var id: String { rawValue }
    }

    enum SongSort: String, CaseIterable {
        case title, artist
        var label: String { self == .title ? "Title" : "Artist" }
        var icon: String { self == .title ? "textformat" : "person" }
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
        let base = query.isEmpty ? allTracks : allTracks.filter {
            $0.title.localizedCaseInsensitiveContains(query)
            || $0.artist.localizedCaseInsensitiveContains(query)
            || $0.album.localizedCaseInsensitiveContains(query)
        }
        guard songSort == .artist else { return base }
        // Artist A–Z (unknown artists last), then title.
        return base.sorted { a, b in
            if a.artist.isEmpty != b.artist.isEmpty { return !a.artist.isEmpty }
            let c = a.artist.localizedCaseInsensitiveCompare(b.artist)
            if c != .orderedSame { return c == .orderedAscending }
            return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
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

    /// Your playlists, filtered by the search field.
    private var shownPlaylists: [MusicPlaylist] {
        guard !query.isEmpty else { return playlistStore.playlists }
        return playlistStore.playlists.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var shelfHasContent: Bool { !shownPlaylists.isEmpty || !shownPinned.isEmpty }

    /// The playlist shelf is always there (with its "New" card) until a search hides it.
    private var showsShelf: Bool { query.isEmpty || shelfHasContent }

    private var hasDriveMatches: Bool {
        cloudEnabled && driveStore.folders.contains { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var isScanning: Bool { library.isLoading || driveLibrary.isLoading }

    /// Re-run the Drive crawl whenever the shortcuts or sign-in state change.
    private var driveKey: String {
        "\(auth.isSignedIn)|\(cloudEnabled)|" + driveStore.folders.map(\.id).joined(separator: ",")
    }

    private var libraryList: some View {
        let songs = shown
        return List {
            header
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

            // My playlists + pinned Source albums / playlists in one horizontal slider
            if showsShelf {
                shelfHeader
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 30, bottom: 8, trailing: 30))

                if !shelfCollapsed {
                    MusicPlaylistShelf(
                        playlists: shownPlaylists,
                        pinned: shownPinned,
                        allTracks: allTracks,
                        showsNew: query.isEmpty,
                        onNew: { newPlaylistName = ""; showNewPlaylist = true },
                        onOpenPlaylist: { go(.playlist($0)) },
                        onOpenPinned: { openTracklist = $0 }
                    )
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 14, trailing: 0))
                }
            }

            // Drive folder shortcuts (browse a folder / remove a shortcut)
            if cloudEnabled {
                DriveMusicSection(query: query) { openDriveFolder = $0 }
            }

            if !songs.isEmpty {
                songsHeader(count: songs.count)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 14, leading: 30, bottom: 8, trailing: 26))
            }

            // Songs: one grouped card (rounded top / bottom), hairline dividers between rows.
            ForEach(Array(songs.enumerated()), id: \.element.id) { i, track in
                let isLast = i == songs.count - 1
                HStack(spacing: 6) {
                    Button { player.play(track, in: songs) } label: { row(track) }
                        .buttonStyle(.plain)
                    if track.isCloud { downloadButton(track) }
                }
                .padding(.vertical, 8)
                .overlay(alignment: .bottom) {
                    if !isLast {
                        Rectangle().fill(LibraryTheme.stroke)
                            .frame(height: 0.5)
                            .padding(.leading, 62)
                    }
                }
                .listRowBackground(SongRowBackground(isFirst: i == 0, isLast: isLast,
                                                     isCurrent: player.current?.id == track.id))
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 34, bottom: 0, trailing: 30))
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button { player.playNext(track) } label: { Label("Play Next", systemImage: "text.insert") }
                        .tint(LibraryTheme.accent)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button { player.addToQueue(track) } label: { Label("Queue", systemImage: "text.append") }
                        .tint(.indigo)
                    Button { addToPlaylistTrack = track } label: { Label("Playlist", systemImage: "music.note.list") }
                        .tint(.gray)
                }
                .contextMenu {
                    Button { player.playNext(track) } label: { Label("Play Next", systemImage: "text.insert") }
                    Button { addToPlaylistTrack = track } label: {
                        Label("Add to Playlist", systemImage: "music.note.list")
                    }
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
        .overlay { if songs.isEmpty && !shelfHasContent && !hasDriveMatches { emptyState } }
        .refreshable {
            await library.reload()
            await driveLibrary.reload(force: true)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            // The GeometryReader stops at the bottom safe area (tab bar / mini player). Pages run down through it
            // (their lists still keep the inset) so rows scroll under the bars instead of ending in a black band.
            let h = geo.size.height + geo.safeAreaInsets.bottom
            let depth = route.depth
            ZStack(alignment: .topLeading) {
                // Page 0: songs. Parallax-slides left and dims while a page covers it.
                libraryList
                    .frame(width: w, height: h)
                    .offset(x: depth > 0 ? -w * 0.28 : 0)
                    .opacity(depth > 0 ? 0.35 : 1)
                    .allowsHitTesting(depth == 0)
                    .accessibilityHidden(depth != 0)

                // Page 1: all playlists
                MusicPlaylistsPage(allTracks: allTracks,
                                   onBack: { go(.library) },
                                   onOpen: { go(.playlist($0)) })
                    .frame(width: w, height: h)
                    .offset(x: depth == 0 ? w : (depth == 1 ? 0 : -w * 0.28))
                    .opacity(depth == 2 ? 0.35 : 1)
                    .allowsHitTesting(depth == 1)
                    .accessibilityHidden(depth != 1)
                    .musicEdgeSwipeBack(enabled: depth == 1) { go(.library) }

                // Page 2: one playlist
                if let id = detailID {
                    MusicPlaylistDetailView(id: id, allTracks: allTracks,
                                            onBack: { go(.playlists) })
                        .frame(width: w, height: h)
                        .offset(x: depth == 2 ? 0 : w)
                        .allowsHitTesting(depth == 2)
                        .accessibilityHidden(depth != 2)
                        .musicEdgeSwipeBack(enabled: depth == 2) { go(.playlists) }
                }
            }
            .frame(width: w, height: h, alignment: .topLeading)
            // The pages now run under the bars, so give every list that space back as scroll margin
            // (otherwise the last song stays hidden behind the tab bar / mini player).
            .contentMargins(.bottom, geo.safeAreaInsets.bottom, for: .scrollContent)
            .contentMargins(.bottom, geo.safeAreaInsets.bottom, for: .scrollIndicators)
            .clipped()
        }
        // Pages stay inside the safe area (so the title clears the status bar); only the backdrop runs under it.
        .background { LibraryBackground().ignoresSafeArea() }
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
        .sheet(item: $addToPlaylistTrack) { track in
            MusicAddToPlaylistSheet(track: track)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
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
        .alert("New Playlist", isPresented: $showNewPlaylist) {
            TextField("Name", text: $newPlaylistName)
            Button("Create") { go(.playlist(playlistStore.create(newPlaylistName).id)) }
            Button("Cancel", role: .cancel) {}
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 10) {
                LibraryHeader(eyebrow: "Listen · Library", title: "Music")
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    if showsSourcesEntry { sourcesMenu }
                    driveAddButton
                }
                .padding(.top, 4)
            }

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

            // Play / Shuffle share the width equally; Playlists is a round shortcut.
            HStack(spacing: 10) {
                pillButton("Play", symbol: "play.fill", filled: true) {
                    let list = shown
                    if let f = list.first { player.setShuffle(false); player.play(f, in: list) }
                }
                .disabled(shown.isEmpty)

                pillButton("Shuffle", symbol: "shuffle", filled: false) { player.playShuffled(shown) }
                    .disabled(shown.isEmpty)

                Button { go(.playlists) } label: {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(LibraryTheme.accentSoft)
                        .frame(width: 46, height: 46)
                        .background(Circle().fill(LibraryTheme.card))
                        .overlay(Circle().stroke(LibraryTheme.stroke, lineWidth: 1))
                        .contentShape(Circle())
                }
                .accessibilityLabel("Playlists")
            }
            .buttonStyle(MusicPressStyle())
            .opacity(shown.isEmpty ? 0.5 : 1)
        }
    }

    private func pillButton(_ title: String, symbol: String, filled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                Text(title)
            }
            .font(.system(size: 15, weight: .bold))
            .lineLimit(1)
            .foregroundColor(filled ? .white : LibraryTheme.accentSoft)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background {
                if filled {
                    Capsule().fill(LinearGradient(colors: [LibraryTheme.accent, LibraryTheme.accent.opacity(0.78)],
                                                  startPoint: .top, endPoint: .bottom))
                } else {
                    Capsule().fill(LibraryTheme.card)
                }
            }
            .overlay(Capsule().stroke(filled ? Color.white.opacity(0.14) : LibraryTheme.stroke, lineWidth: 1))
            .shadow(color: filled ? LibraryTheme.accent.opacity(0.35) : .clear, radius: 12, y: 5)
            .contentShape(Capsule())
        }
    }

    /// "SONGS 58 ·  ⇅ Title" — count, scan spinner and the sort menu.
    private func songsHeader(count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "music.note").font(.system(size: 11, weight: .bold))
            Text("SONGS").font(.system(size: 12, weight: .semibold)).tracking(0.6)
            Text("\(count)").font(.system(size: 12, weight: .semibold))
            if isScanning { ProgressView().controlSize(.mini).padding(.leading, 2) }
            Spacer()
            Menu {
                Picker("Sort By", selection: $songSort) {
                    ForEach(SongSort.allCases, id: \.self) { s in
                        Label(s.label, systemImage: s.icon).tag(s)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down").font(.system(size: 10, weight: .bold))
                    Text(songSort.label).font(.system(size: 12, weight: .semibold))
                }
                .foregroundColor(LibraryTheme.accentSoft)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(LibraryTheme.card))
                .overlay(Capsule().stroke(LibraryTheme.stroke, lineWidth: 1))
                .contentShape(Capsule())
            }
            .accessibilityLabel("Sort songs")
        }
        .foregroundColor(LibraryTheme.secondary)
    }

    private var shelfHeader: some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) { shelfCollapsed.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "music.note.list").font(.system(size: 11, weight: .bold))
                    Text("PLAYLISTS")
                        .font(.system(size: 12, weight: .semibold)).tracking(0.6)
                    Text("\(shownPlaylists.count + shownPinned.count)")
                        .font(.system(size: 12, weight: .semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(shelfCollapsed ? -90 : 0))
                }
                .foregroundColor(LibraryTheme.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Button { go(.playlists) } label: {
                Text("See All")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(LibraryTheme.accentSoft)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// Compact round icon used for the top-right Sources / Drive menus.
    private func cornerIcon(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(tint)
            .frame(width: 34, height: 34)
            .background(Circle().fill(LibraryTheme.card))
            .overlay(Circle().stroke(LibraryTheme.stroke, lineWidth: 1))
            .contentShape(Circle())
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
            cornerIcon("antenna.radiowaves.left.and.right", tint: LibraryTheme.accentSoft)
        }
        .accessibilityLabel("Sources")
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
            cornerIcon(cloudEnabled ? "icloud.fill" : "icloud.slash",
                       tint: cloudEnabled ? LibraryTheme.accentSoft : LibraryTheme.secondary)
        }
        .accessibilityLabel("Google Drive")
    }

    /// Download a streamed Drive song into the Library.
    private func downloadButton(_ t: MusicTrack) -> some View {
        let busy = t.driveFileID.map { downloader.active.contains($0) } ?? false
        return Button { downloader.download(t) } label: {
            Group {
                if busy { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.down.circle").font(.system(size: 18, weight: .regular)) }
            }
            .foregroundColor(LibraryTheme.accentSoft)
            .frame(width: 32, height: 32)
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
        .padding(.top, showsShelf ? 600 : 380)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .allowsHitTesting(false)
    }

    // MARK: Row

    /// Cloud songs show the artist when tagged, else their Drive folder; local songs keep their subtitle.
    private func subtitle(_ t: MusicTrack) -> String {
        guard t.isCloud else { return t.subtitle }
        return t.artist.isEmpty ? t.album : t.artist
    }

    private func row(_ t: MusicTrack) -> some View {
        let isCurrent = player.current?.id == t.id
        return HStack(spacing: 14) {
            MusicArtworkView(url: t.url, side: 48, corner: 10)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.06), lineWidth: 1)
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(isCurrent ? LibraryTheme.accentSoft : .white)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if t.isCloud {
                        Image(systemName: "icloud.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(LibraryTheme.accentSoft.opacity(0.85))
                    }
                    Text(subtitle(t))
                        .font(.system(size: 12.5))
                        .foregroundColor(LibraryTheme.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if isCurrent {
                MusicEqualizerBars(playing: player.isPlaying)
                    .padding(.trailing, 2)
            }
        }
        .contentShape(Rectangle())
    }

    // MARK: Mini player

    /// Floating player: solid theme-colour card, play button wrapped in a progress ring.
    /// Tap = Now Playing · swipe ← / → = next / previous · swipe down (or long-press → Stop) = close.
    private var miniPlayer: some View {
        let dx = max(min(miniDrag.width, 80), -80)
        let dy = max(miniDrag.height, 0)
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        return HStack(spacing: 12) {
            MusicArtworkView(url: player.current?.url, side: 50, corner: 14)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.5), radius: 8, y: 4)
                .scaleEffect(player.isPlaying ? 1 : 0.9)
                .animation(.spring(response: 0.4, dampingFraction: 0.7), value: player.isPlaying)

            VStack(alignment: .leading, spacing: 4) {
                Text(player.current?.title ?? "")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    MusicEqualizerBars(playing: player.isPlaying)
                        .scaleEffect(0.8, anchor: .leading)
                        .frame(width: 12)
                    if player.current?.isCloud == true {
                        Image(systemName: "icloud.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(0.7))
                    }
                    Text(player.current.map { $0.artist.isEmpty ? "Unknown Artist" : $0.artist } ?? "")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.65))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)

            Button { player.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 15))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(width: 30, height: 44)
            }
            .accessibilityLabel("Previous")

            Button { player.toggle() } label: {
                MiniRingPlayButton(progress: player.progress, isPlaying: player.isPlaying)
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 15))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(width: 30, height: 44)
            }
            .accessibilityLabel("Next")
        }
        .buttonStyle(MusicPressStyle())
        .padding(.leading, 10).padding(.trailing, 10).padding(.vertical, 10)
        .background { MiniPlayerBackdrop() }
        .overlay(shape.strokeBorder(LibraryTheme.stroke, lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 20, y: 10)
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
            Button { player.previous() } label: { Label("Previous", systemImage: "backward") }
            Button(role: .destructive) { player.stop() } label: {
                Label("Stop & Close Player", systemImage: "xmark.circle")
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }
}

/// Grouped-card background for a song row: only the first / last rows get rounded corners,
/// so the whole song list reads as one card. The playing row gets a soft accent wash.
private struct SongRowBackground: View {
    let isFirst: Bool
    let isLast: Bool
    let isCurrent: Bool

    var body: some View {
        let r: CGFloat = 20
        let shape = UnevenRoundedRectangle(topLeadingRadius: isFirst ? r : 0,
                                           bottomLeadingRadius: isLast ? r : 0,
                                           bottomTrailingRadius: isLast ? r : 0,
                                           topTrailingRadius: isFirst ? r : 0,
                                           style: .continuous)
        ZStack {
            shape.fill(Color.black)
            if isCurrent { shape.fill(LibraryTheme.accent.opacity(0.14)) }
        }
        .padding(.horizontal, 20)
    }
}

/// Three bouncing bars for the playing row; frozen low while paused.
struct MusicEqualizerBars: View {
    let playing: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    let d = Double(i)
                    let level = playing ? 0.3 + 0.7 * abs(sin(t * (4.2 + d * 1.6) + d * 1.3)) : 0.3
                    Capsule()
                        .fill(LibraryTheme.accent)
                        .frame(width: 3, height: max(14 * level, 3))
                }
            }
            .frame(width: 15, height: 14, alignment: .bottom)
        }
        .accessibilityLabel(playing ? "Playing" : "Paused")
    }
}

/// Mini player backdrop: one solid colour from the app theme.
private struct MiniPlayerBackdrop: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 26, style: .continuous)
            .fill(LibraryTheme.bar)
    }
}

/// White play / pause disc wrapped in an accent progress ring (replaces the old progress line).
private struct MiniRingPlayButton: View {
    @ObservedObject var progress: MusicProgress
    let isPlaying: Bool

    var body: some View {
        let f = progress.duration > 0 ? min(max(progress.time / progress.duration, 0), 1) : 0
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
