//
//  DetailModel.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//  Rebuilt title page.
//
//  Structure: ONE scroll view. The backdrop is the top of the scrolled content (it scrolls away with the page,
//  nothing fixed behind the episode list). Inside the hero: title + action dock on the left, poster on the right.
//  Below it: overview (collapsible), trailers, episodes card, related titles.
//
//  MediaDetailView: the title page. The dock itself lives in DetailActionDock.swift.
//  Upcoming episodes come from TVMaze and / or Trakt (UpcomingEpisodes, per the show's air-times source);
//  the page loads both when it opens and re-reads them when the source pin changes.
//

import SwiftUI
import UIKit

@MainActor
@Observable
final class DetailModel {
    enum Phase {
        case loading
        case loaded(MediaDetail)
        case failed(String)
    }

    private(set) var phase: Phase = .loading

    func load(_ item: CatalogItem, client: QrmziClient) async {
        phase = .loading
        do { phase = .loaded(try await client.detail(for: item)) }
        catch { phase = .failed(error.localizedDescription) }
    }
}

struct MediaDetailView: View {
    let item: CatalogItem
    @Environment(StreamingHub.self) private var hub
    @Environment(\.openURL) private var openURL
    @Environment(\.streamBottomInset) private var bottomInset   // floating tab bar height
    @State private var model = DetailModel()
    @ObservedObject private var tvmaze = TVMazeStore.shared   // re-renders when TVMaze finishes loading
    @ObservedObject private var tmdbStore = TMDBStore.shared  // re-runs the trailer lookup when the key changes
    @State private var trailerHits: [TMDBStore.TrailerHit] = []
    @State private var selectedSeason: Int?
    @State private var selecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var showCustomizer = false
    @State private var showCast = false
    @State private var layoutVersion = 0
    @State private var showNoSource = false
    @State private var swipeActive = false   // a row swipe is in progress: ignore the row's tap
    @State private var overviewExpanded = false
    @State private var scrollTracker = ScrollTracker()
    @State private var pendingPlay: Task<Void, Never>?
    @State private var pendingEpisodeID: String?
    /// Air-times source (calendar setting + per-show pins): a change re-applies the upcoming rows.
    @AppStorage(TVCalShowSource.storageKey) private var airPinsRaw = ""
    @AppStorage(TVCalSource.storageKey) private var airSourceRaw = TVCalSource.auto.rawValue

    /// Poster on the right of the hero; the title sits to its left, the dock runs full width underneath.
    private static let posterWidth: CGFloat = 128
    /// Clear backdrop above the poster, so the picture breathes before the poster starts.
    private static let heroTopSpace: CGFloat = 250
    /// Ends about where the poster ends, so the poster sits on the fade rather than hanging off it.
    private static let backdropHeight: CGFloat = 450
    /// Space between the poster / title row and the dock under it.
    private static let dockGap: CGFloat = 18
    /// Scroll distance at which the compact title bar takes over (the hero title has scrolled away).
    private static let titleBarRevealAt: CGFloat = 300
    /// A tap on an episode starts it after this short pause, so a brush while scrolling doesn't launch the player.
    private static let playDelayMS = 220

    private var rawDetail: MediaDetail? {
        if case .loaded(let d) = model.phase { return d }
        return nil
    }

    /// Add-on detail with the saved season layout applied (numbers only; ids untouched).
    private var detail: MediaDetail? {
        _ = layoutVersion          // local layout change
        _ = hub.progressVersion    // Drive sync merged a layout from another device
        _ = airPinsRaw             // upcoming rows follow the show's air-times source
        _ = airSourceRaw
        guard let d = rawDetail else { return nil }
        return UpcomingEpisodes.apply(to: SeasonLayoutStore.shared.apply(to: d))
    }

    var body: some View {
        ZStack(alignment: .top) {
            AppHeaderTheme.backgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).background(ScrollOffsetReader())
                    hero
                    VStack(alignment: .leading, spacing: 22) {
                        switch model.phase {
                        case .loading: detailSkeleton
                        case .failed(let message): failure(message)
                        case .loaded: if let d = detail { loaded(d).transition(.opacity) }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 40 + bottomInset)   // last episode must scroll clear of the tab bar
                    .animation(.easeOut(duration: 0.3), value: rawDetail != nil)   // content fades in when the detail arrives
                }
            }
            .ignoresSafeArea(.container, edges: .top)   // the hero starts at the very top of the screen
            .scrollIndicators(.hidden)
            .coordinateSpace(.named("detailScroll"))
            .onPreferenceChange(ScrollOffsetKey.self) { scrollTracker.update($0) }
            statusScrim
            titleBar
            markBar
        }
        .animation(.easeInOut(duration: 0.2), value: selectedIDs.isEmpty)
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .swipeBack()
        .onDisappear { pendingPlay?.cancel(); pendingEpisodeID = nil }
        .sheet(isPresented: $showCustomizer) {
            if let d = detail {
                CustomizerSheet(item: item, detail: d, onLayoutChanged: { afterLayoutChange() })
                    .environment(hub)
            }
        }
        .sheet(isPresented: $showCast) {
            if let d = detail {
                if d.episodes.count > 1 { CastCrewSheet(detail: d) }                       // series: TVMaze
                else { MovieCastCrewSheet(detail: d, imdbID: imdbShowID(d)) }              // movies: TMDB
            }
        }
        .alert("No Source", isPresented: $showNoSource) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This episode was added from TVMaze / Trakt / TMDB. The add-on has no source for it.")
        }
        .task(id: "\(tmdbStore.generation)|\(rawDetail?.itemID ?? "")") { await loadTrailers() }
        .task {
            await model.load(item, client: hub.client)
            if let d = detail { TraktSyncManager.shared.applyRemoteWatched(to: d) }   // watched state from Trakt
            if let d = detail, selectedSeason == nil { selectedSeason = hub.target(for: d).episode.season }
            if let d = rawDetail { PosterFinder.shared.learn(d.poster, for: item.id) }   // cards of this title use it too
            if let d = rawDetail { hub.prefetchBackdrop(for: d) }   // backdrop ready before Play is tapped
            if let d = rawDetail, d.episodes.count > 1 {   // upcoming episodes come from TVMaze and / or Trakt
                if TVCalSource.effective(for: d.itemID) != .tvmaze {
                    let imdb = imdbShowID(d)
                    Task { await TraktAirStore.shared.load(itemID: d.itemID, title: d.name, imdb: imdb) }
                }
                await tvmaze.load(tvmaze.query(showKey: d.itemID, title: d.name))
            }
        }
    }

    // MARK: Chrome (status scrim, title bar). No back button: swipe from the left edge to go back.

    /// Keeps the clock and battery readable over the backdrop and over content scrolling underneath.
    private var statusScrim: some View {
        LinearGradient(colors: [Color.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
            .frame(height: 96)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
    }

    private var titleBar: some View {
        ScrolledTitleBar(tracker: scrollTracker, title: detail?.name ?? item.name, revealAt: Self.titleBarRevealAt)
    }

    // MARK: Hero: backdrop behind, title + dock on the left, poster on the right

    private var backdropURL: URL? {
        hub.backdrops.url(for: item.id) ?? detail?.background ?? detail?.poster ?? item.poster
    }

    /// Placeholder with the shape of the loaded screen (overview, season chips, episode rows).
    private var detailSkeleton: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(0..<3, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 5).fill(BS.cardFill)
                        .frame(height: 11).frame(maxWidth: i == 2 ? 200 : .infinity).shimmering()
                }
            }
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { _ in Capsule().fill(BS.cardFill).frame(width: 72, height: 32).shimmering() }
            }
            ForEach(0..<4, id: \.self) { _ in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(BS.cardFill).frame(width: 120, height: 68).shimmering()
                    VStack(alignment: .leading, spacing: 8) {
                        Capsule().fill(BS.cardFill).frame(width: 150, height: 12).shimmering()
                        Capsule().fill(BS.cardFill).frame(width: 90, height: 10).shimmering()
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.top, 12)
        .accessibilityHidden(true)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: Self.heroTopSpace)
            headerRow
                .padding(.horizontal, 16)
                .padding(.bottom, 22)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) {
            HeroBackdrop(url: backdropURL, title: item.name)
                .frame(height: Self.backdropHeight)
        }
    }

    /// Row 1: title block (bottom-aligned, so it sits right above the dock) next to the poster.
    /// Row 2: the dock at full width.
    private var headerRow: some View {
        VStack(alignment: .leading, spacing: Self.dockGap) {
            HStack(alignment: .bottom, spacing: 16) {
                titleBlock
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 2)
                posterView
            }
            // Until the dock is available (it needs the episode list), the heart is still reachable.
            if let d = detail { actionDock(d) } else { favoritePill }
        }
    }

    private var posterURL: URL? {
        hub.posters.url(for: item.id) ?? detail?.poster ?? item.poster
    }

    private var posterView: some View {
        PosterImage(url: posterURL, title: item.name)
            .frame(width: Self.posterWidth, height: Self.posterWidth * 1.5)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.6), radius: 18, y: 10)
            .accessibilityHidden(true)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(detail?.name ?? item.name)
                .font(.system(size: 26, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(3)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .shadow(color: .black.opacity(0.5), radius: 6, y: 2)
            let bits: [String?] = [item.type.capitalized, detail?.releaseInfo] + (detail?.genres.prefix(2).map { Optional($0) } ?? [])
            Text(bits.compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(BS.secondary)
                .lineLimit(2)
        }
    }

    // MARK: Favorite

    /// Keeps `item.id` (so the Library entry matches the catalog entry) but prefers the
    /// fuller name / poster once the detail has loaded.
    private var favoriteItem: CatalogItem {
        CatalogItem(itemID: item.itemID, type: item.type,
                    name: detail?.name ?? item.name,
                    poster: detail?.poster ?? item.poster,
                    addonID: item.addonID, addonName: item.addonName)
    }

    private func toggleFavorite() {
        hub.favorites.toggle(favoriteItem)
    }

    private var favoritePill: some View {
        FavoritePill(isOn: hub.favorites.contains(item.id), action: toggleFavorite)
            .frame(height: 42)
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 12) {
            Text(message).font(.system(size: 14)).foregroundColor(BS.red).multilineTextAlignment(.center)
            Button("Try Again") { Task { await model.load(item, client: hub.client) } }
                .foregroundColor(BS.link)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 20)
    }

    @ViewBuilder
    private func loaded(_ d: MediaDetail) -> some View {
        if d.itemID != item.itemID {   // the add-on answered for a different id than we asked for
            Text("The add-on returned “\(d.itemID)” for the requested “\(item.itemID)”.")
                .font(.system(size: 12))
                .foregroundColor(.orange)
        }
        if !d.overview.isEmpty { overview(d.overview) }
        // Trailers: above Episodes for series, above More Like This for movies. Hidden when there are none.
        if !trailerHits.isEmpty { TrailerRail(hits: trailerHits, title: d.name) }
        if d.episodes.count > 1 { episodes(d) }
        // Movies and series: TMDB recommendations. Each card opens its own title page.
        RelatedTitlesRail(item: item, title: d.name, imdbID: imdbShowID(d), releaseInfo: d.releaseInfo,
                          isSeries: item.type.lowercased() != "movie")
            .padding(.top, 4)
    }

    /// Four lines, then a More / Less toggle (only when the text is long enough to need it).
    private func overview(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(.system(size: 15))
                .foregroundColor(BS.secondary)
                .lineSpacing(4)
                .lineLimit(overviewExpanded ? nil : 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            if text.count > 200 {
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.easeInOut(duration: 0.25)) { overviewExpanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(overviewExpanded ? "Less" : "More")
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(overviewExpanded ? 180 : 0))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(BS.link)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Action dock

    private func actionDock(_ d: MediaDetail) -> some View {
        let _ = hub.progressVersion   // refresh Resume after the player closes
        let target = hub.target(for: d)
        let ep = target.episode
        let entry = hub.engine.progress.entry(for: pk(ep.id, d))
        let single = d.episodes.count == 1

        var ratio = 0.0
        if target.resuming, let e = entry, e.duration > 0 { ratio = min(e.position / e.duration, 1) }

        let headline = single
            ? (target.resuming ? "Continue" : "Watch now")
            : "S\(ep.season) · E\(ep.number)"

        // Kept as two separate strings: the episode title can be Arabic, the time left is Latin, and mixing
        // them in one line scrambles the order.
        var timeLeft: String?
        if target.resuming, let e = entry, e.duration > e.position {
            timeLeft = "\(max(Int((e.duration - e.position) / 60), 1)) min left"
        }

        return DetailActionDock(
            resuming: target.resuming,
            headline: headline,
            subline: single ? nil : ep.title,
            timeLeft: timeLeft,
            ratio: ratio,
            isFavorite: hub.favorites.contains(item.id),
            onPlay: { hub.play(ep, in: d) },
            onRestart: {
                hub.engine.progress.clear(pk(ep.id, d))   // forget the saved position, then start from 0
                hub.play(ep, in: d)
            },
            onToggleFavorite: toggleFavorite,
            showCast: true,   // series: TVMaze, movies: TMDB
            onCustomize: { showCustomizer = true },
            onCast: { showCast = true },
            onIMDb: imdbShowID(d).map { id in { openIMDb(id) } }
        )
    }

    // MARK: Episodes

    private func episodes(_ d: MediaDetail) -> some View {
        let seasons = Array(Set(d.episodes.map(\.season))).sorted { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) }
        // The saved season may not exist (Ignore Missing skips early seasons; a synced layout can change them).
        let current = selectedSeason.flatMap { seasons.contains($0) ? $0 : nil } ?? seasons.first ?? 1
        let list = d.episodes.filter { $0.season == current }
        let store = hub.engine.progress
        let target = hub.target(for: d)
        let real = list.filter { !$0.isFiller }
        let watchedCount = real.filter { store.isWatched(pk($0.id, d)) }.count
        return VStack(alignment: .leading, spacing: 12) {
            selectionHeader(list, in: d)
            if seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasons, id: \.self) { s in
                            let seasonReal = d.episodes.filter { $0.season == s && !$0.isFiller }
                            let done = !seasonReal.isEmpty && seasonReal.allSatisfy { store.isWatched(pk($0.id, d)) }
                            ChipButton(title: (s == 0 ? "Specials" : "Season \(s)") + (done ? " ✓" : ""), isSelected: s == current) {
                                UISelectionFeedbackGenerator().selectionChanged()
                                withAnimation(.easeInOut(duration: 0.2)) { selectedSeason = s }
                            }
                        }
                    }
                }
            }
            SeasonSummaryBar(watched: watchedCount, total: real.count)
            episodeCard {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, ep in
                    if index > 0 { EpisodeDivider() }
                    EpisodeRow(episode: ep, selectionMode: selecting, isSelected: selectedIDs.contains(ep.id), isPending: pendingEpisodeID == ep.id, showTitle: d.name,
                               fallbackImage: hub.backdrops.url(for: item.id) ?? d.background ?? d.poster ?? item.poster,
                               badge: ep.id == target.episode.id && !store.isWatched(pk(ep.id, d)) ? (target.resuming ? "RESUME" : "UP NEXT") : nil,
                               addonID: d.addonID) {
                        if swipeActive { return }   // the finger was swiping, not tapping
                        if selecting { toggleSelection(ep.id) }
                        else if !ep.canTryPlay { showNoSource = true }
                        else { schedulePlay(ep, in: d) }
                    }
                    .modifier(EpisodeSwipe(
                        enabled: !selecting && !ep.isFiller,
                        watched: store.isWatched(pk(ep.id, d)),
                        blockTap: $swipeActive,
                        onToggle: { setWatched([ep.id], !store.isWatched(pk(ep.id, d)), in: d) },
                        onUpToHere: {
                            if let i = d.episodes.firstIndex(where: { $0.id == ep.id }) {
                                setWatched(d.episodes[...i].filter { !$0.isFiller }.map(\.id), true, in: d)
                            }
                        }
                    ))
                    .contextMenu {
                        let watched = hub.engine.progress.isWatched(pk(ep.id, d))
                        Button { setWatched([ep.id], !watched, in: d) } label: {
                            Label(watched ? "Mark as Unwatched" : "Mark as Watched",
                                  systemImage: watched ? "eye.slash" : "checkmark.circle")
                        }
                        Button {
                            if let i = d.episodes.firstIndex(where: { $0.id == ep.id }) {
                                setWatched(d.episodes[...i].filter { !$0.isFiller }.map(\.id), true, in: d)
                            }
                        } label: { Label("Mark Up to Here as Watched", systemImage: "checkmark.circle.fill") }
                        Button { startSelecting(with: ep.id) } label: { Label("Select Episodes", systemImage: "checklist") }
                        if let imdb = imdbShowID(d) {
                            Button { openIMDb(imdb) } label: {
                                Label("Open on IMDb", systemImage: "arrow.up.right.square")
                            }
                        }
                    }
                }
            }
        }
    }

    /// No card: the rows sit straight on the page. Pulled 12pt past the page margin (the rows pad themselves by
    /// 12), so the episode numbers line up with the "Episodes" heading and the current-row highlight has room.
    private func episodeCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .padding(.horizontal, -EpisodeRow.rowPadding)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: Trailers

    private func loadTrailers() async {
        guard let d = rawDetail, tmdbStore.hasKey else { trailerHits = []; return }
        let year: String? = {
            guard let r = d.releaseInfo, r.count >= 4 else { return nil }
            let y = String(r.prefix(4))
            return y.allSatisfy(\.isNumber) ? y : nil
        }()
        let r = await tmdbStore.trailers(showKey: d.itemID, title: d.name, imdbID: imdbShowID(d), year: year,
                                         isSeries: item.type.lowercased() != "movie")
        guard !Task.isCancelled else { return }
        trailerHits = r.hits
    }

    // MARK: IMDb

    /// Pinned thumbnail ID, else the add-on's own IMDb id, else TVMaze's.
    private func imdbShowID(_ d: MediaDetail) -> String? {
        let tvmaze = TVMazeStore.shared
        return TMDBStore.shared.imdbOverride(for: d.itemID)
            ?? OMDBStore.parseIMDbID(d.itemID)
            ?? tvmaze.show(for: tvmaze.query(showKey: d.itemID, title: d.name))?.imdbID
    }

    /// The title's general IMDb page (movie or TV show).
    private func openIMDb(_ imdb: String) {
        if let url = URL(string: "https://www.imdb.com/title/\(imdb)/") { openURL(url) }
    }

    // MARK: Delayed play

    /// Starts the episode after a short pause. The start is dropped if a swipe begins, the list scrolls,
    /// or the page closes in that window. A second tap on the same row while waiting is ignored (no double start).
    private func schedulePlay(_ ep: Episode, in d: MediaDetail) {
        guard pendingEpisodeID != ep.id else { return }
        pendingPlay?.cancel()
        pendingEpisodeID = ep.id
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let startOffset = scrollTracker.offset
        pendingPlay = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Self.playDelayMS))
            let stillValid = !Task.isCancelled && !swipeActive && abs(scrollTracker.offset - startOffset) < 6
            pendingEpisodeID = nil
            if stillValid { hub.play(ep, in: d) }
        }
    }

    // MARK: Select & mark watched

    /// "9 of 26 watched" and "17 left" on one line, with a thin accent progress line under it.
    @ViewBuilder private func seasonSummary(watched: Int, total: Int) -> some View {
        if total > 0 {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(watched == total ? "All \(total) watched" : "\(watched) of \(total) watched")
                    Spacer()
                    if watched != total { Text("\(total - watched) left") }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(BS.tertiary)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.08))
                        Capsule().fill(BS.link)
                            .frame(width: geo.size.width * CGFloat(watched) / CGFloat(max(total, 1)))
                    }
                }
                .frame(height: 3)
            }
        }
    }

    private func selectionHeader(_ list: [Episode], in d: MediaDetail) -> some View {
        let allSelected = !list.isEmpty && list.allSatisfy { selectedIDs.contains($0.id) }
        return HStack(spacing: 14) {
            Text(selecting ? (selectedIDs.isEmpty ? "Select episodes" : "\(selectedIDs.count) selected") : "Episodes")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            Spacer()
            if selecting {
                Button(allSelected ? "None" : "All") {
                    if allSelected { list.forEach { selectedIDs.remove($0.id) } }
                    else { list.forEach { selectedIDs.insert($0.id) } }
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(BS.link)
            }
            if !selecting {
                let real = list.filter { !$0.isFiller }.map(\.id)
                Menu {
                    Button { setWatched(real, true, in: d) } label: {
                        Label("Mark Season as Watched", systemImage: "checkmark.circle")
                    }
                    Button { setWatched(real, false, in: d) } label: {
                        Label("Mark Season as Unwatched", systemImage: "eye.slash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(BS.link)
                }
                .disabled(real.isEmpty)
            }
            Button(selecting ? "Done" : "Select") {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation { selecting.toggle() }
                if !selecting { selectedIDs = [] }
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(BS.link)
        }
    }

    // MARK: Season layout (edited in CustomizerSheet)

    private func afterLayoutChange() {
        // First season that has a real episode (with Ignore Missing that may be S6; added seasons come before it).
        selectedSeason = detail.flatMap { d in d.episodes.first { !$0.isFiller && $0.season != 0 }?.season }
        selectedIDs = []
        layoutVersion += 1
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func toggleSelection(_ id: String) {
        UISelectionFeedbackGenerator().selectionChanged()
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }

    private func startSelecting(with id: String) {
        withAnimation { selecting = true }
        selectedIDs = [id]
    }

    /// Watch progress is stored per add-on.
    private func pk(_ id: String, _ d: MediaDetail) -> String { ProgressStore.key(d.addonID, id) }

    private func setWatched(_ ids: [String], _ watched: Bool, in d: MediaDetail) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let keys = ids.map { pk($0, d) }
        if watched { hub.engine.progress.markWatched(keys) } else { hub.engine.progress.markUnwatched(keys) }
        TraktSyncManager.shared.setWatched(watched, episodeIDs: ids, in: d)   // push to Trakt (no-op when disconnected)
        hub.progressChanged()
        // Everything watched: nothing left to continue.
        if d.episodes.filter({ !$0.isFiller }).allSatisfy({ hub.engine.progress.isWatched(pk($0.id, d)) }) { hub.history.removeTitle(item.itemID, type: item.type) }
    }

    /// Floating action once something is selected: marks watched, or unwatched when all selected already are.
    @ViewBuilder private var markBar: some View {
        if selecting, !selectedIDs.isEmpty, let d = detail {
            let _ = hub.progressVersion
            let ids = Array(selectedIDs)
            let allWatched = ids.allSatisfy { hub.engine.progress.isWatched(pk($0, d)) }
            VStack {
                Spacer()
                Button {
                    setWatched(ids, !allWatched, in: d)
                    withAnimation { selecting = false }
                    selectedIDs = []
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: allWatched ? "eye.slash.fill" : "checkmark.circle.fill")
                        Text(allWatched ? "Mark \(ids.count) as Unwatched" : "Mark \(ids.count) as Watched")
                    }
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(.black)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .background(Capsule().fill(Color.white))
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                }
                .buttonStyle(DockPressStyle())
            }
            .padding(.bottom, 16 + bottomInset)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}


// MARK: - Title page scroll helpers

/// Scroll position of the title page, read only by the title bar. Views that don't read `offset`
/// (the episode list) are not re-rendered while scrolling.
@Observable
final class ScrollTracker: @unchecked Sendable {
    /// 0 at rest, positive when scrolled up, negative when pulled down.
    private(set) var offset: CGFloat = 0
    @ObservationIgnored private var base: CGFloat?

    func update(_ raw: CGFloat) {
        let b = base ?? raw
        base = b
        let next = b - raw
        if abs(next - offset) >= 0.5 { offset = next }
    }
}

private struct ScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct ScrollOffsetReader: View {
    var body: some View {
        GeometryReader { geo in
            Color.clear.preference(key: ScrollOffsetKey.self, value: geo.frame(in: .named("detailScroll")).minY)
        }
    }
}

/// The backdrop picture, fading into the page colour at the bottom. It lives inside the scrolled content,
/// so it scrolls away with the hero instead of staying behind the episode list.
private struct HeroBackdrop: View {
    let url: URL?
    let title: String

    @State private var sharp = false

    var body: some View {
        PosterImage(url: url, title: title)
            .blur(radius: sharp ? 0 : 20)   // arrives soft, settles sharp
            .onAppear { withAnimation(.easeOut(duration: 0.6)) { sharp = true } }
            .overlay(
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: AppHeaderTheme.backgroundGradient[1].opacity(0.6), location: 0.6),
                    .init(color: AppHeaderTheme.backgroundGradient[1], location: 1.0)
                ], startPoint: .top, endPoint: .bottom)
            )
            .clipped()
            .allowsHitTesting(false)
    }
}

/// Blurred bar with the title that fades in once the hero's title has scrolled away.
private struct ScrolledTitleBar: View {
    let tracker: ScrollTracker
    let title: String
    /// Scroll offset at which the bar starts to fade in.
    let revealAt: CGFloat

    var body: some View {
        let o = min(max((tracker.offset - revealAt) / 60, 0), 1)
        VStack(spacing: 0) {
            Text(title)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(.ultraThinMaterial, ignoresSafeAreaEdges: .top)
                .overlay(alignment: .bottom) { Rectangle().fill(BS.cardStroke).frame(height: 0.5) }
            Spacer(minLength: 0)
        }
        .opacity(o)
        .allowsHitTesting(false)
    }
}
