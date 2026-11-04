//
//  DetailModel.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  MediaDetailView.swift
//  Title page: backdrop, meta, action dock (Resume / Favorite / Restart), overview,
//  season picker, episodes, related titles. The dock itself lives in DetailActionDock.swift.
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
    @Environment(\.dismiss) private var dismiss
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
    @State private var scrollTracker = ScrollTracker()

    private var rawDetail: MediaDetail? {
        if case .loaded(let d) = model.phase { return d }
        return nil
    }

    /// Add-on detail with the saved season layout applied (numbers only; ids untouched).
    private var detail: MediaDetail? {
        _ = layoutVersion          // local layout change
        _ = hub.progressVersion    // Drive sync merged a layout from another device
        guard let d = rawDetail else { return nil }
        return UpcomingEpisodes.apply(to: SeasonLayoutStore.shared.apply(to: d))
    }

    var body: some View {
        ZStack(alignment: .top) {
            AppHeaderTheme.backgroundView()
            backdrop
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Color.clear.frame(height: 190).background(ScrollOffsetReader())
                    titleBlock
                    // Until the dock is available (it needs the episode list), the heart is still reachable.
                    if detail == nil { favoritePill }
                    switch model.phase {
                    case .loading: ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 30)
                    case .failed(let message): failure(message)
                    case .loaded: if let d = detail { loaded(d).transition(.opacity) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40 + bottomInset)   // last episode must scroll clear of the tab bar
                .animation(.easeOut(duration: 0.3), value: rawDetail != nil)   // content fades in when the detail arrives
            }
            .scrollIndicators(.hidden)
            .coordinateSpace(.named("detailScroll"))
            .onPreferenceChange(ScrollOffsetKey.self) { scrollTracker.update($0) }
            titleBar
            backButton
            markBar
        }
        .animation(.easeInOut(duration: 0.2), value: selectedIDs.isEmpty)
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .swipeBack()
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
            Text("This episode was added from TVMaze / TMDB. The add-on has no source for it.")
        }
        .task(id: "\(tmdbStore.generation)|\(rawDetail?.itemID ?? "")") { await loadTrailers() }
        .task {
            await model.load(item, client: hub.client)
            if let d = detail { TraktSyncManager.shared.applyRemoteWatched(to: d) }   // watched state from Trakt
            if let d = detail, selectedSeason == nil { selectedSeason = hub.target(for: d).episode.season }
            if let d = rawDetail { hub.prefetchBackdrop(for: d) }   // backdrop ready before Play is tapped
            if let d = rawDetail, d.episodes.count > 1 {   // upcoming episodes come from TVMaze
                await tvmaze.load(tvmaze.query(showKey: d.itemID, title: d.name))
            }
        }
    }

    // MARK: Pieces

    private var backdrop: some View {
        ParallaxBackdrop(tracker: scrollTracker,
                         url: hub.backdrops.url(for: item.id) ?? detail?.background ?? detail?.poster ?? item.poster,
                         title: item.name)
    }

    private var titleBar: some View {
        ScrolledTitleBar(tracker: scrollTracker, title: detail?.name ?? item.name)
    }

    private var backButton: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(detail?.name ?? item.name)
                .font(.system(size: 32, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
            let bits = [item.type.capitalized, detail?.releaseInfo] + (detail?.genres.prefix(3).map { Optional($0) } ?? [])
            Text(bits.compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(BS.secondary)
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
        let _ = hub.progressVersion   // refresh Resume after the player closes
        if d.itemID != item.itemID {   // the add-on answered for a different id than we asked for
            Text("The add-on returned “\(d.itemID)” for the requested “\(item.itemID)”.")
                .font(.system(size: 12))
                .foregroundColor(.orange)
        }
        actionDock(d)
        if !d.overview.isEmpty {
            Text(d.overview)
                .font(.system(size: 15))
                .foregroundColor(BS.secondary)
                .lineSpacing(3)
        }
        // Trailers: above Episodes for series, above More Like This for movies. Hidden when there are none.
        if !trailerHits.isEmpty { TrailerRail(hits: trailerHits, title: d.name) }
        if d.episodes.count > 1 { episodes(d) }
        // Movies and series: TMDB recommendations. Each card opens its own title page.
        RelatedTitlesRail(item: item, title: d.name, imdbID: imdbShowID(d), releaseInfo: d.releaseInfo,
                          isSeries: item.type.lowercased() != "movie")
            .padding(.top, 4)
    }

    // MARK: Action dock

    private func actionDock(_ d: MediaDetail) -> some View {
        let target = hub.target(for: d)
        let ep = target.episode
        let entry = hub.engine.progress.entry(for: pk(ep.id, d))
        let single = d.episodes.count == 1

        var ratio = 0.0
        if target.resuming, let e = entry, e.duration > 0 { ratio = min(e.position / e.duration, 1) }

        let headline = single
            ? (target.resuming ? "Pick up where you left off" : "Watch now")
            : "S\(ep.season) · E\(ep.number)"

        var bits: [String] = []
        if !single { bits.append(ep.title) }
        if target.resuming, let e = entry, e.duration > e.position {
            bits.append("\(max(Int((e.duration - e.position) / 60), 1)) min left")
        }

        return DetailActionDock(
            resuming: target.resuming,
            headline: headline,
            subline: bits.isEmpty ? nil : bits.joined(separator: " · "),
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
            seasonSummary(watched: watchedCount, total: real.count)
            BSCard {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, ep in
                    if index > 0 { BSDivider() }
                    EpisodeRow(episode: ep, selectionMode: selecting, isSelected: selectedIDs.contains(ep.id), showTitle: d.name,
                               fallbackImage: hub.backdrops.url(for: item.id) ?? d.background ?? d.poster ?? item.poster,
                               badge: ep.id == target.episode.id && !store.isWatched(pk(ep.id, d)) ? (target.resuming ? "RESUME" : "UP NEXT") : nil,
                               addonID: d.addonID) {
                        if swipeActive { return }   // the finger was swiping, not tapping
                        if selecting { toggleSelection(ep.id) }
                        else if !ep.canTryPlay { showNoSource = true }
                        else { hub.play(ep, in: d) }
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

    // MARK: Select & mark watched

    /// "5 of 12 watched" with a thin progress line, for the season on screen.
    @ViewBuilder private func seasonSummary(watched: Int, total: Int) -> some View {
        if total > 0 {
            VStack(alignment: .leading, spacing: 6) {
                Text(watched == total ? "All \(total) watched" : "\(watched) of \(total) watched · \(total - watched) left")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(BS.tertiary)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.08))
                        Capsule().fill(watched == total ? Color.green : BS.link)
                            .frame(width: geo.size.width * CGFloat(watched) / CGFloat(max(total, 1)))
                    }
                }
                .frame(height: 3)
            }
            .padding(.horizontal, 4)
        }
    }

    private func selectionHeader(_ list: [Episode], in d: MediaDetail) -> some View {
        let allSelected = !list.isEmpty && list.allSatisfy { selectedIDs.contains($0.id) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                Text(selecting ? (selectedIDs.isEmpty ? "Select episodes" : "\(selectedIDs.count) selected") : "Episodes")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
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
                            .font(.system(size: 17, weight: .semibold))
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


// MARK: - Title page scroll polish

/// Scroll position of the title page, shared with the backdrop and the title bar only. Views that don't read
/// `offset` (the episode list) are not re-rendered while scrolling.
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

/// Backdrop that drifts slower than the content (parallax), fades as you scroll, and stretches when you pull down.
private struct ParallaxBackdrop: View {
    let tracker: ScrollTracker
    let url: URL?
    let title: String

    var body: some View {
        let y = tracker.offset
        let pull = min(max(-y, 0), 240)
        let scrolled = max(y, 0)
        PosterImage(url: url, title: title)
            .frame(height: 360 + pull)
            .opacity(0.85 - min(scrolled / 360, 1) * 0.5)
            .overlay(LinearGradient(colors: [.clear, AppHeaderTheme.backgroundGradient[1]],
                                    startPoint: .center, endPoint: .bottom))
            .offset(y: -scrolled * 0.35)
            .ignoresSafeArea(edges: .top)
    }
}

/// Blurred bar with the title that fades in once the header has scrolled away.
private struct ScrolledTitleBar: View {
    let tracker: ScrollTracker
    let title: String

    var body: some View {
        let o = min(max((tracker.offset - 150) / 70, 0), 1)
        VStack(spacing: 0) {
            Text(title)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, 64)   // clear of the back button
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
