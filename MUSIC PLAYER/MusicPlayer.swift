//
//  MusicViews.swift
//  Music tab: artwork view, MusicView (cinematic home), mini player, now playing, seek bar.
//
//  Home layout (page 0):
//   hero      cover of what's playing / last played, big "Music" title, search + ••• menu
//   chips     For You · Songs · Playlists · Artists · Albums
//   For You   Recently Played, Daily Mix, Playlists, Artists, Albums, Loved Songs, Browse
//   Songs     Play / Shuffle / sort, filter chips (All · Loved · On iPhone · Google Drive), list
//  Pages that slide in: Playlists, one playlist, one album / artist (MusicHome.swift).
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

// MARK: - Home sections

enum MusicHomeTab: String, CaseIterable {
    case forYou, songs, sources, playlists, artists, albums

    var title: String {
        switch self {
        case .forYou:    return "For You"
        case .songs:     return "Songs"
        case .sources:   return "Sources"
        case .playlists: return "Playlists"
        case .artists:   return "Artists"
        case .albums:    return "Albums"
        }
    }

    var icon: String {
        switch self {
        case .forYou:    return "waveform"
        case .songs:     return "music.note"
        case .sources:   return "antenna.radiowaves.left.and.right"
        case .playlists: return "music.note.list"
        case .artists:   return "person.fill"
        case .albums:    return "square.stack.fill"
        }
    }
}

enum MusicSongFilter: String, CaseIterable {
    case all, loved, local, cloud

    var title: String {
        switch self {
        case .all:   return "All"
        case .loved: return "Loved"
        case .local: return "On iPhone"
        case .cloud: return "Google Drive"
        }
    }

    var icon: String {
        switch self {
        case .all:   return "music.note"
        case .loved: return "heart.fill"
        case .local: return "iphone"
        case .cloud: return "icloud.fill"
        }
    }
}

private extension View {
    /// Transparent, separator-free List row.
    func musicClearRow(_ insets: EdgeInsets = EdgeInsets()) -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(insets)
    }
}

// MARK: - Music tab

struct MusicView: View {
    var bottomInset: CGFloat = 0
    /// Shows the Sources entries (Browse / Add Source). MusicHubViewController
    /// passes `false` because it already provides its own Local | Sources switch.
    var showsSourcesEntry: Bool = true

    @ObservedObject private var library = MusicLibrary.shared
    @ObservedObject private var driveLibrary = DriveMusicLibrary.shared
    @ObservedObject private var driveStore = DriveMusicStore.shared
    @ObservedObject private var auth = GoogleAuth.shared
    @ObservedObject private var downloader = DriveMusicDownloader.shared
    @ObservedObject private var player = MusicPlayerEngine.shared
    @ObservedObject private var history = MusicHistoryStore.shared
    @ObservedObject private var playlistStore = MusicPlaylistStore.shared
    @ObservedObject private var sourcesModel = MusicSourcesModel.shared   // Sources section (MusicSources.swift)
    @AppStorage("music.cloudEnabled") private var cloudEnabled = true
    @AppStorage("music.songSort") private var songSort: SongSort = .title
    @AppStorage("music.homeTab") private var homeTab: MusicHomeTab = .forYou
    @AppStorage("music.songFilter") private var songFilter: MusicSongFilter = .all
    @AppStorage("music.onlinePosters") private var onlinePosters = true

    @State private var query = ""
    @State private var searchActive = false
    @FocusState private var searchFocused: Bool
    @State private var showNowPlaying = false
    @State private var sourceScreen: EngineScreenHost.Screen?   // Add Source / Source File sheet
    @State private var showEngineNowPlaying = false
    @State private var pinned: [EngineTracklist] = EnginePinnedTracklistsStore.shared.pinnedTracklists
    @State private var openTracklist: EngineTracklist?
    @State private var openDriveFolder: DriveMusicFolder?
    @State private var showDrivePicker = false
    @State private var editingTrack: MusicTrack?
    @State private var miniDrag: CGSize = .zero
    @State private var route: Route = .library
    @State private var detailID: UUID?
    @State private var collectionRef: MusicCollectionRef?
    @State private var addToPlaylistTrack: MusicTrack?
    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""
    @State private var snapshot = MusicLibrarySnapshot()
    @State private var filtersPinned = false   // Songs tab: filter row scrolled to the top → pinned bar

    /// Library -> Playlists -> one playlist, or Library -> one album / artist.
    /// Pages slide inside this view (no sheet).
    private enum Route: Equatable {
        case library, playlists, playlist(UUID), collection(MusicCollectionRef)

        var depth: Int {
            switch self {
            case .library:                return 0
            case .playlists, .collection: return 1
            case .playlist:               return 2
            }
        }
        var isPlaylistBranch: Bool {
            switch self {
            case .playlists, .playlist: return true
            default:                    return false
            }
        }
        var isCollection: Bool {
            if case .collection = self { return true }
            return false
        }
    }

    private func go(_ r: Route) {
        if case .playlist(let id) = r { detailID = id }
        if case .collection(let ref) = r { collectionRef = ref }
        if r != .library { searchFocused = false }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.88)) { route = r }
    }

    enum SongSort: String, CaseIterable {
        case title, artist
        var label: String { self == .title ? "Title" : "Artist" }
        var icon: String { self == .title ? "textformat" : "person" }
    }

    // MARK: Data

    /// Local + Google Drive songs in one list, sorted by title.
    private var allTracks: [MusicTrack] {
        guard cloudEnabled, !driveLibrary.tracks.isEmpty else { return library.tracks }
        // A Drive song that was downloaded (same file name exists locally) shows once, as the local copy.
        let localNames = Set(library.tracks.map { $0.url.deletingPathExtension().lastPathComponent.lowercased() })
        let cloud = driveLibrary.tracks.filter { !localNames.contains($0.title.lowercased()) }
        return (library.tracks + cloud)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private func isLoved(_ t: MusicTrack) -> Bool { history.isLoved(key: snapshot.index.key(for: t)) }

    private func filtered(_ list: [MusicTrack], by filter: MusicSongFilter) -> [MusicTrack] {
        switch filter {
        case .all:   return list
        case .loved: return list.filter { isLoved($0) }
        case .local: return list.filter { !$0.isCloud }
        case .cloud: return list.filter(\.isCloud)
        }
    }

    /// Songs tab (filter applies) or search results (whole library), sorted.
    private var shown: [MusicTrack] {
        let base = query.isEmpty ? filtered(allTracks, by: songFilter) : allTracks.filter {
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

    private var isScanning: Bool { library.isLoading || driveLibrary.isLoading }

    /// Re-run the Drive crawl whenever the shortcuts or sign-in state change.
    private var driveKey: String {
        "\(auth.isSignedIn)|\(cloudEnabled)|" + driveStore.folders.map(\.id).joined(separator: ",")
    }

    private var recentTracks: [MusicTrack] {
        var seen = Set<URL>()
        return history.recent
            .compactMap { snapshot.index.resolve(key: $0.key, title: $0.title) }
            .filter { seen.insert($0.url).inserted }
            .prefix(20)
            .map { $0 }
    }

    private var lovedTracks: [MusicTrack] {
        var seen = Set<URL>()
        return history.loved
            .compactMap { snapshot.index.resolve(key: $0.key, title: $0.title) }
            .filter { seen.insert($0.url).inserted }
    }

    private func plays(_ g: MusicCollectionGroup) -> Int {
        g.keys.reduce(0) { $0 + history.playCounts[$1, default: 0] }
    }

    /// Most played first, then the biggest.
    private func ranked(_ groups: [MusicCollectionGroup]) -> [MusicCollectionGroup] {
        groups.map { ($0, plays($0)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.tracks.count > $1.0.tracks.count }
            .map { $0.0 }
    }

    /// Hero cover: what's playing, else what played last, else today's first pick.
    private var heroURL: URL? {
        if let c = player.current { return c.url }
        if let r = recentTracks.first { return r.url }
        return snapshot.dailyOrder.first?.url ?? allTracks.first?.url
    }

    private func albumRef(_ t: MusicTrack) -> MusicCollectionRef? {
        let name = t.album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let ref = MusicCollectionRef(kind: .album, name: name)
        return snapshot.group(for: ref) == nil ? nil : ref
    }

    private func artistRef(_ t: MusicTrack) -> MusicCollectionRef? {
        let name = t.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let ref = MusicCollectionRef(kind: .artist, name: name)
        return snapshot.group(for: ref) == nil ? nil : ref
    }

    // MARK: Body

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            // The GeometryReader stops at the bottom safe area (tab bar / mini player). Pages run down through it
            // (their lists still keep the inset) so rows scroll under the bars instead of ending in a black band.
            let h = geo.size.height + geo.safeAreaInsets.bottom
            let top = geo.safeAreaInsets.top
            let pageTop = geo.frame(in: .global).minY
            let depth = route.depth
            let inPlaylists = route.isPlaylistBranch
            let inCollection = route.isCollection
            let collectionGroup = collectionRef.flatMap { snapshot.group(for: $0) }
            ZStack(alignment: .topLeading) {
                // Page 0: home. Parallax-slides left and dims while a page covers it.
                libraryList(width: w, topInset: top, pageTop: pageTop)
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
                    .offset(x: inPlaylists ? (depth == 1 ? 0 : -w * 0.28) : w)
                    .opacity(depth == 2 ? 0.35 : 1)
                    .allowsHitTesting(route == .playlists)
                    .accessibilityHidden(route != .playlists)
                    .musicEdgeSwipeBack(enabled: route == .playlists) { go(.library) }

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

                // Page 1 (other branch): one album / artist
                if let group = collectionGroup {
                    MusicCollectionPage(group: group,
                                        onBack: { go(.library) },
                                        onAddToPlaylist: { addToPlaylistTrack = $0 },
                                        onEditTags: { editingTrack = $0 })
                        .frame(width: w, height: h)
                        .offset(x: inCollection ? 0 : w)
                        .allowsHitTesting(inCollection)
                        .accessibilityHidden(!inCollection)
                        .musicEdgeSwipeBack(enabled: inCollection) { go(.library) }
                }
            }
            .frame(width: w, height: h, alignment: .topLeading)
            // The pages now run under the bars, so give every list that space back as scroll margin
            // (otherwise the last song stays hidden behind the tab bar / mini player).
            .contentMargins(.bottom, geo.safeAreaInsets.bottom, for: .scrollContent)
            .contentMargins(.bottom, geo.safeAreaInsets.bottom, for: .scrollIndicators)
            // Clip sideways only (pages parked off-screen), so hero artwork can run under the status bar.
            .mask { Rectangle().padding(.top, -400) }
            // The album / artist vanished after a rescan: don't leave a dimmed, untappable home behind.
            .onChange(of: inCollection && collectionGroup == nil && !snapshot.isEmpty) { _, missing in
                if missing { go(.library) }
            }
        }
        // Pages stay inside the safe area; heroes and the backdrop run under it.
        .background { LibraryBackground().ignoresSafeArea() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                // Starting one kind of playback stops the other, so at most one has a track;
                // an Engine track (Sources) takes the slot while it exists.
                if sourcesModel.nowTrack != nil {
                    MusicEngineMiniPlayer { showEngineNowPlaying = true }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if player.current != nil {
                    miniPlayer
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                Color.clear.frame(height: bottomInset)
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: player.current != nil)
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: sourcesModel.nowTrack != nil)
        }
        .task { await library.reload() }
        .task(id: driveKey) { await driveLibrary.reload() }
        // Albums / artists / keys: rebuilt after the library settles (metadata arrives song by song).
        .task(id: allTracks) {
            if !snapshot.isEmpty { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            snapshot = MusicLibrarySnapshot(allTracks)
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
        .sheet(item: $sourceScreen) { screen in
            EngineScreenHost(screen: screen)
                .ignoresSafeArea()
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showEngineNowPlaying) {
            EngineNowPlayingView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(34)
                .presentationBackground(Color.black)
        }
        // A source was added (Add Source sheet saved): close the sheet and show it in Sources.
        .onReceive(NotificationCenter.default.publisher(for: .engineSourceAdded)) { _ in
            if case .add? = sourceScreen { sourceScreen = nil }
            if showsSourcesEntry, homeTab != .sources { selectTab(.sources) }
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

    // MARK: Home list

    private func libraryList(width: CGFloat, topInset: CGFloat, pageTop: CGFloat) -> some View {
        ZStack(alignment: .top) {
            homeList(width: width, topInset: topInset, pageTop: pageTop)

            // Songs tab: once the filter row reaches the top it stays pinned here,
            // and the song list fades out underneath it.
            if filtersPinned && homeTab == .songs && query.isEmpty {
                pinnedFilterBar(topInset: topInset)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: filtersPinned)
        .onChange(of: homeTab) { _, _ in filtersPinned = false }
        .onChange(of: query.isEmpty) { _, _ in filtersPinned = false }
    }

    private func homeList(width: CGFloat, topInset: CGFloat, pageTop: CGFloat) -> some View {
        List {
            hero(width: width, topInset: topInset)
                .listRowBackground(MusicHeroBackdrop(url: heroURL, fadeStart: 0.5))
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())

            if !query.isEmpty {
                searchSections(width: width)
            } else {
                switch homeTab {
                case .forYou:    forYouSections(width: width)
                case .songs:     songsSections(pageTop: pageTop)
                case .sources:   sourcesSections
                case .playlists: playlistsSections(width: width)
                case .artists:   artistsSections
                case .albums:    albumsSections(width: width)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollDismissesKeyboard(.interactively)
        .ignoresSafeArea(edges: .top)
        .refreshable { await reloadAll() }
    }

    private func reloadAll() async {
        await library.reload()
        await driveLibrary.reload(force: true)
    }

    // MARK: Hero

    private func hero(width: CGFloat, topInset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button(action: toggleSearch) {
                    MusicGlassIcon(symbol: (onSources ? (searchFocused || !sourcesModel.query.isEmpty) : searchActive)
                                   ? "xmark" : "magnifyingglass", size: 44)
                }
                .buttonStyle(MusicPressStyle())
                .accessibilityLabel(searchActive ? "Close search" : "Search")
                moreMenu
            }
            .padding(.top, topInset + 6)

            Color.clear.frame(height: max(width * 0.36, 110))

            Text("Music")
                .font(.system(size: 52, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.35), radius: 12, y: 4)

            heroSubtitle
                .padding(.top, 2)

            if searchActive || onSources {
                searchField
                    .padding(.top, 18)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if query.isEmpty {
                chips.padding(.top, 20)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
        .animation(.snappy(duration: 0.25), value: searchActive)
    }

    @ViewBuilder
    private var heroSubtitle: some View {
        if let e = sourcesModel.nowTrack {
            Button { showEngineNowPlaying = true } label: {
                HStack(spacing: 7) {
                    MusicEqualizerBars(playing: sourcesModel.nowPlaying)
                        .scaleEffect(0.85, anchor: .leading)
                        .frame(width: 14)
                    Text(e.title)
                        .fontWeight(.semibold)
                        .foregroundColor(.white.opacity(0.92))
                    if let sub = e.subtitle, !sub.isEmpty {
                        Text("·")
                        Text(sub)
                    }
                }
                .font(.system(size: 17))
                .foregroundColor(.white.opacity(0.65))
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Now playing \(e.title). Open player")
        } else if let c = player.current {
            Button { showNowPlaying = true } label: {
                HStack(spacing: 7) {
                    MusicEqualizerBars(playing: player.isPlaying)
                        .scaleEffect(0.85, anchor: .leading)
                        .frame(width: 14)
                    Text(c.title)
                        .fontWeight(.semibold)
                        .foregroundColor(.white.opacity(0.92))
                    Text("·")
                    Text(c.artist.isEmpty ? "Unknown Artist" : c.artist)
                }
                .font(.system(size: 17))
                .foregroundColor(.white.opacity(0.65))
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Now playing \(c.title). Open player")
        } else {
            let songs = allTracks.count
            let lists = playlistStore.playlists.count
            Text(songs == 0
                 ? "Your soundtrack, your mood."
                 : "\(songs) song\(songs == 1 ? "" : "s") · \(lists) playlist\(lists == 1 ? "" : "s")")
                .font(.system(size: 17))
                .foregroundColor(.white.opacity(0.65))
                .lineLimit(1)
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundColor(.white.opacity(0.6))
            TextField("", text: searchText,
                      prompt: Text(onSources ? "Search your sources: songs, albums, playlists"
                                             : "Search songs, artists, albums")
                        .foregroundColor(.white.opacity(0.45)))
                .foregroundColor(.white)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit { if onSources { sourcesModel.scheduleSearch(immediately: true) } }
            if onSources && sourcesModel.isSearching {
                ProgressView().controlSize(.small)
            }
            if !searchText.wrappedValue.isEmpty {
                Button { searchText.wrappedValue = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.white.opacity(0.6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .musicGlass(corner: 16)
    }

    /// Sources section: the hero search field searches the Engine sources instead of the library.
    private var onSources: Bool { homeTab == .sources && showsSourcesEntry && query.isEmpty }

    private var searchText: Binding<String> {
        onSources ? $sourcesModel.query : $query
    }

    private func toggleSearch() {
        if onSources {
            // The field is always shown here: the button just focuses it (or clears + closes the keyboard).
            if searchFocused || !sourcesModel.query.isEmpty {
                sourcesModel.query = ""
                searchFocused = false
            } else {
                searchFocused = true
            }
            return
        }
        if searchActive {
            query = ""
            searchFocused = false
            searchActive = false
        } else {
            searchActive = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { searchFocused = true }
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(MusicHomeTab.allCases.filter { $0 != .sources || showsSourcesEntry }, id: \.self) { tab in
                    MusicHomeChip(title: tab.title, symbol: tab.icon, selected: homeTab == tab) {
                        selectTab(tab)
                    }
                }
            }
            .padding(.horizontal, 20)
        }
        .padding(.horizontal, -20)
        .scrollClipDisabled()
    }

    private func selectTab(_ tab: MusicHomeTab) {
        guard homeTab != tab else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeInOut(duration: 0.2)) { homeTab = tab }
    }

    /// Opens the Songs tab with a filter (Browse tiles, Loved "See All").
    private func showSongs(_ filter: MusicSongFilter) {
        songFilter = filter
        if homeTab != .songs { selectTab(.songs) }
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button { newPlaylistName = ""; showNewPlaylist = true } label: {
                    Label("New Playlist", systemImage: "plus.rectangle.on.rectangle")
                }
                Button { go(.playlists) } label: { Label("Manage Playlists", systemImage: "music.note.list") }
            }
            if showsSourcesEntry {
                Section("Sources") {
                    Button { selectTab(.sources) } label: {
                        Label("Browse Sources", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    Button { sourceScreen = .add } label: {
                        Label("Add Source", systemImage: "plus.circle")
                    }
                }
            }
            Section("Google Drive") {
                Button { showDrivePicker = true } label: {
                    Label("Add Drive Folder", systemImage: "folder.badge.plus")
                }
                Toggle(isOn: $cloudEnabled) {
                    Label("Show Cloud Music", systemImage: "icloud")
                }
            }
            Section("Artwork") {
                Toggle(isOn: $onlinePosters) {
                    Label("Artist & Album Images", systemImage: "photo.on.rectangle")
                }
                if onlinePosters {
                    Button { Task { await MusicPosterStore.shared.clear() } } label: {
                        Label("Refresh Images", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }
            Section {
                Button { Task { await reloadAll() } } label: {
                    Label("Rescan Library", systemImage: "arrow.clockwise")
                }
                if !history.recent.isEmpty {
                    Button(role: .destructive) { history.clearHistory() } label: {
                        Label("Clear Listening History", systemImage: "clock.arrow.circlepath")
                    }
                }
            }
        } label: {
            MusicGlassIcon(symbol: "ellipsis", size: 44)
        }
        .accessibilityLabel("More")
    }

    // MARK: For You

    @ViewBuilder
    private func forYouSections(width: CGFloat) -> some View {
        if allTracks.isEmpty {
            emptyCard
                .musicClearRow(EdgeInsets(top: 10, leading: 20, bottom: 8, trailing: 20))
        }

        let recent = recentTracks
        if !recent.isEmpty {
            MusicHomeSectionHeader(title: "Recently Played", actionTitle: "Play All") {
                player.setShuffle(false)
                if let f = recent.first { player.play(f, in: recent) }
            }
            .musicClearRow(EdgeInsets(top: 18, leading: 20, bottom: 12, trailing: 20))

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(recent) { t in
                        MusicRecentCard(track: t, isCurrent: player.current?.id == t.id,
                                        isPlaying: player.isPlaying) {
                            player.setShuffle(false)
                            player.play(t, in: recent)
                        }
                        .contextMenu { songMenu(t) }
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollClipDisabled()
            .musicClearRow()
        }

        let mix = snapshot.dailyMix(history)
        if !mix.isEmpty {
            MusicHomeSectionHeader(title: "Made for You", actionTitle: nil)
                .musicClearRow(EdgeInsets(top: 26, leading: 20, bottom: 12, trailing: 20))
            MusicDailyMixCard(tracks: mix, personalized: !history.playCounts.isEmpty,
                              onPlay: { player.setShuffle(false); player.play(mix[0], in: mix) },
                              onShuffle: { player.playShuffled(mix) })
                .musicClearRow(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
        }

        MusicHomeSectionHeader(title: "Playlists",
                               detail: shelfHasContent ? "\(shownPlaylists.count + shownPinned.count)" : nil,
                               actionTitle: "See All") { go(.playlists) }
            .musicClearRow(EdgeInsets(top: 26, leading: 20, bottom: 12, trailing: 20))
        shelf(showsNew: true)
            .musicClearRow()

        let artists = Array(ranked(snapshot.artists).prefix(12))
        if !artists.isEmpty {
            MusicHomeSectionHeader(title: "Artists", detail: "\(snapshot.artists.count)") { selectTab(.artists) }
                .musicClearRow(EdgeInsets(top: 26, leading: 20, bottom: 12, trailing: 20))
            artistCarousel(artists)
                .musicClearRow()
        }

        let albums = Array(ranked(snapshot.albums).prefix(12))
        if !albums.isEmpty {
            MusicHomeSectionHeader(title: "Albums", detail: "\(snapshot.albums.count)") { selectTab(.albums) }
                .musicClearRow(EdgeInsets(top: 26, leading: 20, bottom: 12, trailing: 20))
            albumCarousel(albums)
                .musicClearRow()
        }

        let loved = lovedTracks
        if !loved.isEmpty {
            MusicHomeSectionHeader(title: "Loved Songs", detail: "\(loved.count)") { showSongs(.loved) }
                .musicClearRow(EdgeInsets(top: 26, leading: 20, bottom: 10, trailing: 20))
            songRows(Array(loved.prefix(5)), context: loved)
        }

        MusicHomeSectionHeader(title: "Browse", actionTitle: nil)
            .musicClearRow(EdgeInsets(top: 26, leading: 20, bottom: 12, trailing: 20))
        browseGrid
    }

    private func shelf(showsNew: Bool) -> some View {
        MusicPlaylistShelf(
            playlists: shownPlaylists,
            pinned: shownPinned,
            allTracks: allTracks,
            showsNew: showsNew,
            onNew: { newPlaylistName = ""; showNewPlaylist = true },
            onOpenPlaylist: { go(.playlist($0)) },
            onOpenPinned: { openTracklist = $0 },
            side: 150
        )
    }

    private func artistCarousel(_ groups: [MusicCollectionGroup]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(groups) { g in
                    MusicArtistBubble(group: g) { go(.collection(g.ref)) }
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollClipDisabled()
    }

    private func albumCarousel(_ groups: [MusicCollectionGroup]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(groups) { g in
                    MusicAlbumCard(group: g) { go(.collection(g.ref)) }
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollClipDisabled()
    }

    // MARK: Browse grid

    private struct BrowseItem: Identifiable {
        let id: String
        let title: String
        let detail: String
        let symbol: String
        let tint: Color
        var folder: DriveMusicFolder? = nil
        let action: () -> Void
    }

    private var browseItems: [BrowseItem] {
        let all = allTracks
        let localCount = all.filter { !$0.isCloud }.count
        let cloudCount = all.count - localCount
        func songs(_ n: Int) -> String { "\(n) song\(n == 1 ? "" : "s")" }

        var items: [BrowseItem] = [
            BrowseItem(id: "all", title: "All Songs", detail: songs(all.count),
                       symbol: "music.note", tint: LibraryTheme.accent) { showSongs(.all) },
            BrowseItem(id: "loved", title: "Loved", detail: songs(lovedTracks.count),
                       symbol: "heart.fill", tint: .pink) { showSongs(.loved) },
            BrowseItem(id: "local", title: "On This iPhone", detail: songs(localCount),
                       symbol: "iphone", tint: .teal) { showSongs(.local) }
        ]
        if cloudEnabled, cloudCount > 0 {
            items.append(BrowseItem(id: "cloud", title: "Google Drive", detail: songs(cloudCount),
                                    symbol: "icloud.fill", tint: .blue) { showSongs(.cloud) })
        }
        if cloudEnabled {
            for f in driveStore.folders {
                items.append(BrowseItem(id: "folder-" + f.id, title: f.name, detail: "Drive folder · Stream",
                                        symbol: "folder.fill", tint: .cyan, folder: f) { openDriveFolder = f })
            }
        }
        if showsSourcesEntry {
            items.append(BrowseItem(id: "sources", title: "Sources", detail: "Albums & playlists",
                                    symbol: "antenna.radiowaves.left.and.right", tint: .purple) {
                selectTab(.sources)
            })
        }
        items.append(BrowseItem(id: "addDrive", title: "Add Drive Folder", detail: "Stream from Google Drive",
                                symbol: "plus", tint: .gray) { showDrivePicker = true })
        return items
    }

    @ViewBuilder
    private var browseGrid: some View {
        let items = browseItems
        ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { start in
            HStack(spacing: 12) {
                browseTile(items[start])
                if start + 1 < items.count {
                    browseTile(items[start + 1])
                } else {
                    Color.clear.frame(maxWidth: .infinity)
                }
            }
            .musicClearRow(EdgeInsets(top: 0, leading: 20, bottom: 12, trailing: 20))
        }
    }

    private func browseTile(_ item: BrowseItem) -> some View {
        MusicBrowseTile(title: item.title, detail: item.detail, symbol: item.symbol,
                        tint: item.tint, action: item.action)
            .contextMenu {
                if let f = item.folder {
                    Button(role: .destructive) { driveStore.remove(f) } label: {
                        Label("Remove Shortcut", systemImage: "minus.circle")
                    }
                }
            }
    }

    // MARK: Songs tab

    @ViewBuilder
    private func songsSections(pageTop: CGFloat) -> some View {
        let songs = shown
        songsToolbar(songs)
            .musicClearRow(EdgeInsets(top: 18, leading: 20, bottom: 12, trailing: 20))
        filterChips
            // Pinned once this row slides under the top edge (global coordinates work inside List cells).
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.frame(in: .global).minY < pageTop + 0.5
            } action: { pinned in
                if filtersPinned != pinned { filtersPinned = pinned }
            }
            .musicClearRow(EdgeInsets(top: 0, leading: 0, bottom: 14, trailing: 0))
        if songs.isEmpty {
            emptyNote(isScanning ? "Scanning…" : emptyFilterText)
        }
        songRows(songs, context: songs)
    }

    private var emptyFilterText: String {
        switch songFilter {
        case .all:   return "No songs yet"
        case .loved: return "No Loved songs yet — tap ♡ in the player or long-press a song"
        case .local: return "No songs on this iPhone yet"
        case .cloud: return cloudEnabled ? "No Google Drive songs — add a Drive folder" : "Cloud Music is off"
        }
    }

    private func songsToolbar(_ songs: [MusicTrack]) -> some View {
        HStack(spacing: 12) {
            MusicPlayCapsule(height: 46) {
                if let f = songs.first { player.setShuffle(false); player.play(f, in: songs) }
            }
            .disabled(songs.isEmpty)

            Button { player.playShuffled(songs) } label: { MusicGlassSquare(symbol: "shuffle", width: 54, height: 46) }
                .buttonStyle(MusicPressStyle())
                .disabled(songs.isEmpty)
                .accessibilityLabel("Shuffle")

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 5) {
                    if isScanning { ProgressView().controlSize(.mini) }
                    Text("\(songs.count) SONG\(songs.count == 1 ? "" : "S")")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(0.8)
                        .foregroundColor(LibraryTheme.secondary)
                }
                sortMenu
            }
        }
        .opacity(songs.isEmpty ? 0.6 : 1)
    }

    private var sortMenu: some View {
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
            .foregroundColor(.white.opacity(0.85))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .musicGlass(corner: 13)
            .contentShape(Capsule())
        }
        .accessibilityLabel("Sort songs")
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MusicSongFilter.allCases, id: \.self) { f in
                    if f != .cloud || cloudEnabled {
                        MusicHomeChip(title: f.title, symbol: f.icon, selected: songFilter == f, compact: true) {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.easeInOut(duration: 0.2)) { songFilter = f }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollClipDisabled()
    }

    /// Same chips as the in-list row, on dark glass that runs under the status bar
    /// and fades out at the bottom so the songs scrolling beneath dissolve into it.
    private func pinnedFilterBar(topInset: CGFloat) -> some View {
        let glass = ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Color.black.opacity(0.55)
        }
        return filterChips
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 30)
            .background(alignment: .top) {
                VStack(spacing: 0) {
                    glass.frame(height: topInset + 4 + 40)
                    glass
                        .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
                        .frame(height: 30)
                }
                .padding(.top, -(topInset + 4))
                .allowsHitTesting(false)
            }
    }

    // MARK: Sources tab (Engine add-ons; model + components in MusicSources.swift)

    @ViewBuilder
    private var sourcesSections: some View {
        let m = sourcesModel
        sourceChips
            .onAppear { m.start() }
            .musicClearRow(EdgeInsets(top: 18, leading: 0, bottom: 14, trailing: 0))

        if m.sources.isEmpty {
            sourcesEmptyCard
                .musicClearRow(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))
        } else if m.trimmedQuery.isEmpty {
            if !m.recent.isEmpty {
                MusicHomeSectionHeader(title: "Recent Searches", actionTitle: "Clear") { m.clearRecent() }
                    .musicClearRow(EdgeInsets(top: 8, leading: 20, bottom: 10, trailing: 20))
                recentSearchChips
                    .musicClearRow(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
            }
            if !pinned.isEmpty {
                MusicHomeSectionHeader(title: "Pinned", detail: "\(pinned.count)", actionTitle: nil)
                    .musicClearRow(EdgeInsets(top: 22, leading: 20, bottom: 12, trailing: 20))
                engineTracklistCarousel(pinned)
                    .musicClearRow()
            }
            sourcesHint
                .musicClearRow(EdgeInsets(top: 22, leading: 20, bottom: 8, trailing: 20))
        } else {
            if m.isSearching && m.tracks.isEmpty && m.tracklists.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Searching \(m.enabled.count) source\(m.enabled.count == 1 ? "" : "s")…")
                        .font(.subheadline)
                        .foregroundColor(LibraryTheme.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .musicClearRow()
            } else if let status = m.status {
                emptyNote(status)
            }
            if !m.tracklists.isEmpty {
                MusicHomeSectionHeader(title: "Albums & Playlists", detail: "\(m.tracklists.count)", actionTitle: nil)
                    .musicClearRow(EdgeInsets(top: 8, leading: 20, bottom: 12, trailing: 20))
                engineTracklistCarousel(m.tracklists)
                    .musicClearRow()
            }
            if !m.tracks.isEmpty {
                MusicHomeSectionHeader(title: "Songs", detail: "\(m.tracks.count)", actionTitle: "Play All") {
                    if let f = m.tracks.first { MediaEnginePlaybackRegistry.shared.play(track: f, queue: m.tracks) }
                }
                .musicClearRow(EdgeInsets(top: 22, leading: 20, bottom: 10, trailing: 20))
                engineRows(m.tracks)
            }
        }
    }

    /// One chip per installed source: white = on (searched), glass = off. Tap toggles,
    /// long-press = Source File / Remove. "+ Add" opens Add Source.
    private var sourceChips: some View {
        let m = sourcesModel
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(m.sources) { src in
                    let on = m.enabled.contains(src.id)
                    MusicHomeChip(title: src.name, symbol: on ? "checkmark.circle.fill" : "circle",
                                  selected: on, compact: true) { m.toggle(src) }
                        .contextMenu {
                            Button { m.toggle(src) } label: {
                                Label(on ? "Turn Off" : "Turn On", systemImage: on ? "circle" : "checkmark.circle")
                            }
                            Button { sourceScreen = .file(id: src.id, name: src.name) } label: {
                                Label("View Source File", systemImage: "doc.text")
                            }
                            Button(role: .destructive) { m.remove(src) } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                }
                MusicHomeChip(title: "Add", symbol: "plus", selected: false, compact: true) { sourceScreen = .add }
                    .accessibilityLabel("Add Source")
            }
            .padding(.horizontal, 20)
        }
        .scrollClipDisabled()
    }

    private var recentSearchChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sourcesModel.recent, id: \.self) { q in
                    MusicHomeChip(title: q, symbol: "clock.arrow.circlepath", selected: false, compact: true) {
                        sourcesModel.query = q
                        sourcesModel.scheduleSearch(immediately: true)
                    }
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollClipDisabled()
    }

    private func engineTracklistCarousel(_ lists: [EngineTracklist]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(lists, id: \.self) { t in
                    MusicEngineTracklistCard(tracklist: t) { openTracklist = t }
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollClipDisabled()
    }

    private var sourcesHint: some View {
        let n = sourcesModel.enabled.count
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(LibraryTheme.accent)
                .frame(width: 42, height: 42)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(LibraryTheme.accent.opacity(0.16)))
            VStack(alignment: .leading, spacing: 3) {
                Text(n == 0 ? "All sources are off" : "Search \(n) source\(n == 1 ? "" : "s") at once")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                Text("Type above to find songs, albums and playlists. Tap a source to turn it on or off; long-press it for its file. Long-press an album to pin it.")
                    .font(.system(size: 12.5))
                    .foregroundColor(LibraryTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .musicCard(corner: 18)
    }

    private var sourcesEmptyCard: some View {
        VStack(spacing: 14) {
            LibraryIconTile(symbol: "antenna.radiowaves.left.and.right", side: 60)
            Text("No sources yet")
                .font(.headline)
                .foregroundColor(.white)
            Text("Add a source manifest (URL or pasted YAML) to search and stream from it right here.")
                .font(.subheadline)
                .foregroundColor(LibraryTheme.secondary)
                .multilineTextAlignment(.center)
            Button { sourceScreen = .add } label: {
                Label("Add Source", systemImage: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(MusicPressStyle())
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .musicCard(corner: 26)
    }

    /// Engine songs: same grouped card as the library songs; tap plays with the results as the queue.
    @ViewBuilder
    private func engineRows(_ tracks: [EngineTrack]) -> some View {
        ForEach(Array(tracks.enumerated()), id: \.element) { i, t in
            let isLast = i == tracks.count - 1
            let isCurrent = sourcesModel.nowTrack == t
            let detail = [t.subtitle, t.formattedDuration].compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: " · ")
            let source = MediaEngineStore.shared.source(id: t.mediaSourceId)?.name
            Button { MediaEnginePlaybackRegistry.shared.play(track: t, queue: tracks) } label: {
                HStack(spacing: 14) {
                    MusicRemoteArtwork(urlString: t.lowResArtworkUrl ?? t.highResArtworkUrl, side: 48, corner: 10)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.white.opacity(0.06), lineWidth: 1))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(isCurrent ? LibraryTheme.accentSoft : .white)
                            .lineLimit(1)
                        Text(detail.isEmpty ? (source ?? " ") : detail)
                            .font(.system(size: 12.5))
                            .foregroundColor(LibraryTheme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if isCurrent {
                        MusicEqualizerBars(playing: sourcesModel.nowPlaying)
                            .padding(.trailing, 2)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                if !isLast {
                    Rectangle().fill(LibraryTheme.stroke)
                        .frame(height: 0.5)
                        .padding(.leading, 62)
                }
            }
            .listRowBackground(SongRowBackground(isFirst: i == 0, isLast: isLast, isCurrent: isCurrent))
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 34, bottom: 0, trailing: 30))
            .contextMenu {
                Button { MediaEnginePlaybackRegistry.shared.play(track: t, queue: tracks) } label: {
                    Label("Play", systemImage: "play.fill")
                }
                if let s = t.url, let u = URL(string: s) {
                    ShareLink(item: u)
                    Button { UIPasteboard.general.url = u } label: { Label("Copy Link", systemImage: "link") }
                }
            }
        }
    }

    // MARK: Playlists / Artists / Albums tabs

    @ViewBuilder
    private func playlistsSections(width: CGFloat) -> some View {
        let side = floor((width - 40 - 14) / 2)
        MusicHomeSectionHeader(title: "Your Playlists",
                               detail: "\(shownPlaylists.count + shownPinned.count)",
                               actionTitle: "Manage") { go(.playlists) }
            .musicClearRow(EdgeInsets(top: 18, leading: 20, bottom: 14, trailing: 20))
        MusicPlaylistShelf(
            playlists: shownPlaylists,
            pinned: shownPinned,
            allTracks: allTracks,
            showsNew: true,
            onNew: { newPlaylistName = ""; showNewPlaylist = true },
            onOpenPlaylist: { go(.playlist($0)) },
            onOpenPinned: { openTracklist = $0 },
            layout: .grid(columns: 2),
            side: side
        )
        .musicClearRow(EdgeInsets(top: 0, leading: 0, bottom: 10, trailing: 0))
    }

    @ViewBuilder
    private var artistsSections: some View {
        MusicHomeSectionHeader(title: "Artists", detail: "\(snapshot.artists.count)", actionTitle: nil)
            .musicClearRow(EdgeInsets(top: 18, leading: 20, bottom: 12, trailing: 20))
        if snapshot.artists.isEmpty {
            emptyNote(isScanning ? "Scanning…" : "No artists yet — long-press a song and choose Edit Tags to add one")
        }
        ForEach(snapshot.artists) { g in
            Button { go(.collection(g.ref)) } label: { collectionRow(g, round: true) }
                .buttonStyle(MusicPressStyle())
                .musicClearRow(EdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 20))
        }
    }

    @ViewBuilder
    private func albumsSections(width: CGFloat) -> some View {
        let albums = snapshot.albums
        let side = floor((width - 40 - 14) / 2)
        MusicHomeSectionHeader(title: "Albums", detail: "\(albums.count)", actionTitle: nil)
            .musicClearRow(EdgeInsets(top: 18, leading: 20, bottom: 14, trailing: 20))
        if albums.isEmpty {
            emptyNote(isScanning ? "Scanning…" : "No albums yet — songs need an Album tag")
        }
        ForEach(Array(stride(from: 0, to: albums.count, by: 2)), id: \.self) { start in
            HStack(alignment: .top, spacing: 14) {
                MusicAlbumCard(group: albums[start], side: side) { go(.collection(albums[start].ref)) }
                if start + 1 < albums.count {
                    MusicAlbumCard(group: albums[start + 1], side: side) { go(.collection(albums[start + 1].ref)) }
                } else {
                    Spacer(minLength: 0)
                }
            }
            .musicClearRow(EdgeInsets(top: 0, leading: 20, bottom: 20, trailing: 20))
        }
    }

    private func collectionRow(_ g: MusicCollectionGroup, round: Bool) -> some View {
        HStack(spacing: 14) {
            MusicPosterView(group: g, side: 56, corner: round ? 28 : 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(g.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(g.subtitle)
                    .font(.system(size: 13))
                    .foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(LibraryTheme.secondary.opacity(0.6))
        }
        .padding(10)
        .musicCard(corner: 20)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: Search

    @ViewBuilder
    private func searchSections(width: CGFloat) -> some View {
        let songs = shown
        let artists = Array(snapshot.artists.filter { $0.name.localizedCaseInsensitiveContains(query) }.prefix(12))
        let albums = Array(snapshot.albums.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.subtitle.localizedCaseInsensitiveContains(query)
        }.prefix(12))
        let folders = cloudEnabled ? driveStore.folders.filter { $0.name.localizedCaseInsensitiveContains(query) } : []

        if shelfHasContent {
            MusicHomeSectionHeader(title: "Playlists", actionTitle: nil)
                .musicClearRow(EdgeInsets(top: 18, leading: 20, bottom: 12, trailing: 20))
            shelf(showsNew: false)
                .musicClearRow()
        }
        if !artists.isEmpty {
            MusicHomeSectionHeader(title: "Artists", actionTitle: nil)
                .musicClearRow(EdgeInsets(top: 22, leading: 20, bottom: 12, trailing: 20))
            artistCarousel(artists)
                .musicClearRow()
        }
        if !albums.isEmpty {
            MusicHomeSectionHeader(title: "Albums", actionTitle: nil)
                .musicClearRow(EdgeInsets(top: 22, leading: 20, bottom: 12, trailing: 20))
            albumCarousel(albums)
                .musicClearRow()
        }
        if !folders.isEmpty {
            MusicHomeSectionHeader(title: "Google Drive", actionTitle: nil)
                .musicClearRow(EdgeInsets(top: 22, leading: 20, bottom: 12, trailing: 20))
            ForEach(folders) { f in
                MusicBrowseTile(title: f.name, detail: "Drive folder · Stream", symbol: "folder.fill", tint: .cyan) {
                    openDriveFolder = f
                }
                .musicClearRow(EdgeInsets(top: 0, leading: 20, bottom: 10, trailing: 20))
            }
        }
        if !songs.isEmpty {
            MusicHomeSectionHeader(title: "Songs", detail: "\(songs.count)", actionTitle: nil)
                .musicClearRow(EdgeInsets(top: 22, leading: 20, bottom: 10, trailing: 20))
            songRows(songs, context: songs)
        }
        if songs.isEmpty && !shelfHasContent && artists.isEmpty && albums.isEmpty && folders.isEmpty {
            emptyNote(isScanning ? "Scanning…" : "No matches for “\(query)”")
        }
    }

    // MARK: Empty states

    private var emptyCard: some View {
        VStack(spacing: 14) {
            LibraryIconTile(symbol: isScanning ? "hourglass" : "music.note", side: 60)
            Text(isScanning ? "Scanning…" : "No music yet")
                .font(.headline)
                .foregroundColor(.white)
            if !isScanning {
                Text("Download or import audio into your Library, or stream a Google Drive folder.")
                    .font(.subheadline)
                    .foregroundColor(LibraryTheme.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button { showDrivePicker = true } label: {
                        Label("Add Drive Folder", systemImage: "folder.badge.plus")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 18)
                            .frame(height: 44)
                            .background(Capsule().fill(Color.white))
                    }
                    if showsSourcesEntry {
                        Button { selectTab(.sources) } label: {
                            Label("Sources", systemImage: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 18)
                                .frame(height: 44)
                                .musicGlass(corner: 22)
                        }
                    }
                }
                .buttonStyle(MusicPressStyle())
                .padding(.top, 4)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .musicCard(corner: 26)
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundColor(LibraryTheme.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
            .musicClearRow(EdgeInsets(top: 0, leading: 30, bottom: 0, trailing: 30))
    }

    // MARK: Song rows

    /// One grouped card (rounded top / bottom), hairline dividers between rows.
    /// `context` is the queue a tap plays from.
    @ViewBuilder
    private func songRows(_ songs: [MusicTrack], context: [MusicTrack]) -> some View {
        ForEach(Array(songs.enumerated()), id: \.element.id) { i, track in
            let isLast = i == songs.count - 1
            HStack(spacing: 6) {
                Button { player.play(track, in: context) } label: { row(track) }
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
                Button { history.toggleLove(track) } label: {
                    Label(isLoved(track) ? "Unlove" : "Love", systemImage: isLoved(track) ? "heart.slash" : "heart")
                }
                .tint(.pink)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button { player.addToQueue(track) } label: { Label("Queue", systemImage: "text.append") }
                    .tint(.indigo)
                Button { addToPlaylistTrack = track } label: { Label("Playlist", systemImage: "music.note.list") }
                    .tint(.gray)
            }
            .contextMenu { songMenu(track) }
        }
    }

    @ViewBuilder
    private func songMenu(_ track: MusicTrack) -> some View {
        Button { player.playNext(track) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { addToPlaylistTrack = track } label: { Label("Add to Playlist", systemImage: "music.note.list") }
        Button { player.addToQueue(track) } label: { Label("Add to Queue", systemImage: "text.append") }
        let loved = isLoved(track)
        Button { history.toggleLove(track) } label: {
            Label(loved ? "Remove from Loved" : "Love", systemImage: loved ? "heart.slash" : "heart")
        }
        if albumRef(track) != nil || artistRef(track) != nil {
            Divider()
            if let ref = albumRef(track) {
                Button { go(.collection(ref)) } label: { Label("Go to Album", systemImage: "square.stack") }
            }
            if let ref = artistRef(track) {
                Button { go(.collection(ref)) } label: { Label("Go to Artist", systemImage: "person") }
            }
        }
        Divider()
        if track.isCloud {
            Button { downloader.download(track) } label: {
                Label("Download to Library", systemImage: "arrow.down.circle")
            }
        } else {
            Button { editingTrack = track } label: { Label("Edit Tags", systemImage: "tag") }
            ShareLink(item: track.url)
        }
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

    /// Cloud songs show the artist when tagged, else their Drive folder; local songs keep their subtitle.
    private func subtitle(_ t: MusicTrack) -> String {
        guard t.isCloud else { return t.subtitle }
        return t.artist.isEmpty ? t.album : t.artist
    }

    private func row(_ t: MusicTrack) -> some View {
        let isCurrent = player.current?.id == t.id
        let loved = isLoved(t)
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
                    if loved {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(LibraryTheme.accent)
                    }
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
            if let c = player.current {
                let loved = history.isLoved(c)
                Button { history.toggleLove(c) } label: {
                    Label(loved ? "Remove from Loved" : "Love", systemImage: loved ? "heart.slash" : "heart")
                }
            }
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
            shape.fill(Color.white.opacity(0.035))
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
    @ObservedObject private var history = MusicHistoryStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var art: UIImage?
    @StateObject private var lyrics = MusicLyricsModel()
    @State private var showLyrics = false
    @State private var showTagEditor = false
    @State private var showQueue = false
    @Namespace private var artNS

    var body: some View {
        GeometryReader { geo in
            // Artwork scales with the screen so small phones never push the
            // controls off the bottom.
            let artSide = max(min(geo.size.width - 56, geo.size.height * 0.38), 160)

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
                        .padding(.top, showLyrics ? 8 : 20)

                    controls
                        .padding(.top, 10)

                    utilityRow
                        .padding(.top, 4)

                    Spacer(minLength: showLyrics ? 8 : 18)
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
        .sheet(isPresented: $showQueue) {
            MusicQueueSheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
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
            loveButton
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
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(player.current?.title ?? "")
                    .font(.system(size: 26, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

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
            Spacer(minLength: 0)
            loveButton
        }
        .frame(maxWidth: .infinity)
    }

    private var loveButton: some View {
        let loved = player.current.map { history.isLoved($0) } ?? false
        return Button {
            if let c = player.current { history.toggleLove(c) }
        } label: {
            Image(systemName: loved ? "heart.fill" : "heart")
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(loved ? LibraryTheme.accent : .white)
                .symbolEffect(.bounce, value: loved)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.white.opacity(loved ? 0.16 : 0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(MusicPressStyle())
        .disabled(player.current == nil)
        .accessibilityLabel(loved ? "Remove from Loved" : "Love")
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
                    .contentTransition(.symbolEffect(.replace))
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

    /// AirPlay on the left, Up Next on the right.
    private var utilityRow: some View {
        HStack {
            MusicAirPlayButton()
                .frame(width: 44, height: 44)
                .accessibilityLabel("AirPlay")
            Spacer()
            Button { showQueue = true } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MusicPressStyle())
            .accessibilityLabel("Up Next")
        }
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
