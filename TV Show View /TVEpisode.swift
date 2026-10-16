//
//  TVEpisode.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  TVShowsView.swift
//  TV / Movie library tab. Pick a folder inside the app's Documents (no
//  auto-scan of Documents), read its MP4s, and list them as shows.
//
//  Naming rules
//    Folder name  = show title, optional season: "Batman", "Batman S1", "Batman S01", "Batman Season 1"
//    File name    = "S01E01", "S1 E1", "1x01", "E01", "Episode 1", or just "01"
//    Missing season -> taken from folder name, else 1. Missing episode -> sort order.
//
//  Step 3 hooks: `TVShow.imdbID` (OMDB) and `onPlay` (VLC player).
//

import SwiftUI

// MARK: - Models

struct TVEpisode: Identifiable, Hashable {
    let id: String            // path relative to Documents, unique
    let season: Int
    let episode: Int
    let fileName: String

    /// Rebuilt from the *current* Documents path every time, so it never goes stale
    /// (the app container path changes between installs/updates).
    var url: URL { LibraryPaths.fileURL(forRelative: id) }

    var code: String { String(format: "S%02d · E%02d", season, episode) }

    /// Sidecar subtitle with the same base name as the video ("Show.S01E01.mp4" -> "Show.S01E01.srt").
    var subtitleURL: URL? {
        let base = url.deletingPathExtension()
        for ext in ["srt", "vtt", "SRT", "VTT"] {
            let candidate = base.appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}

// MARK: - Player

@MainActor
enum TVPlayerPresenter {
    /// `queue` is the show's episodes: it powers the "Up Next" card / auto-play of the
    /// following episode. Omit it to play just this one file.
    static func play(_ episode: TVEpisode, queue: [TVEpisode] = [], fromStart: Bool = false) {
        guard let presenter = TopViewController.find() else { return }
        guard FileManager.default.fileExists(atPath: episode.url.path) else {
            PlaybackAlert.fileMissing(episode.fileName); return
        }
        if fromStart { PlaybackProgressStore.shared.resetProgress(episode.url) }
        // Don't override a subtitle the user already picked for this file inside the player
        // (same key VLCPlayerViewController uses for `subtitleKey`).
        let hasSaved = UserDefaults.standard.string(forKey: "vlc_srt_\(episode.url.absoluteString)") != nil
        let player = VLCPlayerViewController(url: episode.url,
                                             subtitleURL: hasSaved ? nil : episode.subtitleURL)
        TVPlaybackDriver(current: episode, queue: queue).attach(to: player)
        presenter.present(player, animated: true)
    }
}

/// Wires one player session to the library: progress + watched marks, and the
/// next-episode chain (the player clears its "next" slot after every advance, so it is
/// re-armed on the following main-queue turn).
@MainActor
private final class TVPlaybackDriver {
    private let episodes: [TVEpisode]
    private var index: Int
    private weak var player: VLCPlayerViewController?

    init(current: TVEpisode, queue: [TVEpisode]) {
        // Specials only chain into specials; regular seasons chain in season/episode order.
        let pool = queue.filter { ($0.season == 0) == (current.season == 0) }
            .sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
        if let i = pool.firstIndex(of: current) {
            episodes = pool
            index = i
        } else {
            episodes = [current]
            index = 0
        }
    }

    func attach(to player: VLCPlayerViewController) {
        self.player = player
        armNext()
        player.onPlaybackProgress = { url, _ in
            Task { @MainActor in PlaybackProgressStore.shared.recordProgress(url) }
        }
        player.onPlaybackFinished = { url in
            Task { @MainActor in PlaybackProgressStore.shared.markWatched(url) }
        }
        player.onNextEpisode = { [self] in
            Task { @MainActor in self.advanced() }
        }
    }

    private func advanced() {
        PlaybackProgressStore.shared.markWatched(episodes[index].url)
        if index + 1 < episodes.count { index += 1 }
        armNext()
    }

    private func armNext() {
        guard let player else { return }
        if index + 1 < episodes.count {
            let next = episodes[index + 1]
            player.nextEpisodeURL = next.url
            player.nextEpisodeTitle = next.code
        } else {
            player.nextEpisodeURL = nil
            player.nextEpisodeTitle = nil
        }
    }
}

// MARK: - Next up

struct TVNextUp {
    enum Kind { case resume, next, start, rewatch }
    let episode: TVEpisode
    let progress: Float
    let kind: Kind

    var buttonTitle: String {
        switch kind {
        case .resume: return "Resume"
        case .next: return "Up Next"
        case .start: return "Play"
        case .rewatch: return "Watch Again"
        }
    }
}

extension TVShow {
    /// Season / episode order, with specials (season 0) last.
    var playbackOrder: [TVEpisode] {
        episodes.sorted {
            let a = ($0.season == 0 ? Int.max : $0.season, $0.episode)
            let b = ($1.season == 0 ? Int.max : $1.season, $1.episode)
            return a < b
        }
    }

    /// What the big Play button should do: resume the episode being watched, else the
    /// first unwatched episode after the last one watched, else start from the top.
    @MainActor
    func nextUp(using store: PlaybackProgressStore) -> TVNextUp? {
        let ordered = playbackOrder
        guard !ordered.isEmpty else { return nil }

        let inProgress = ordered.filter { store.progress(for: $0.url) > 0 }
        if let ep = inProgress.max(by: { store.lastPlayed($0.url) < store.lastPlayed($1.url) }) {
            return TVNextUp(episode: ep, progress: store.progress(for: ep.url), kind: .resume)
        }
        if let last = ordered.lastIndex(where: { store.isWatched($0.url) }) {
            let after = ordered[(last + 1)...].first { !store.isWatched($0.url) }
            if let next = after ?? ordered.first(where: { !store.isWatched($0.url) }) {
                return TVNextUp(episode: next, progress: 0, kind: .next)
            }
            return TVNextUp(episode: ordered[0], progress: 0, kind: .rewatch)
        }
        return TVNextUp(episode: ordered[0], progress: 0, kind: .start)
    }

    /// Latest time any episode of this show was played (0 = never).
    @MainActor
    func lastActivity(using store: PlaybackProgressStore) -> Double {
        episodes.map { store.lastPlayed($0.url) }.max() ?? 0
    }

    @MainActor
    func unwatchedCount(using store: PlaybackProgressStore) -> Int {
        episodes.filter { !store.isWatched($0.url) }.count
    }
}


struct TVShow: Identifiable, Hashable {
    let id: String            // lowercased title
    let title: String
    var episodes: [TVEpisode]
    var imdbID: String? = nil // reserved for OMDB step

    /// Cache key for OMDB lookups.
    var omdbKey: String { "t|\(title.lowercased())" }

    var seasons: [Int] { Array(Set(episodes.map(\.season))).sorted() }
    func episodes(in season: Int) -> [TVEpisode] { episodes.filter { $0.season == season } }

    var summary: String {
        let s = seasons.count
        return "\(s) season\(s == 1 ? "" : "s") · \(episodes.count) episode\(episodes.count == 1 ? "" : "s")"
    }
}

// MARK: - Name Parsing

enum TVNameParser {
    static func parseFolder(_ name: String) -> (title: String, season: Int?) {
        let pattern = #"^(.*?)[\s._\-]*(?:Season[\s._\-]*|S)(\d{1,2})$"#
        let ns = name as NSString
        if let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
           let m = re.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)),
           let season = Int(ns.substring(with: m.range(at: 2))) {
            return (clean(ns.substring(with: m.range(at: 1))), season)
        }
        return (clean(name), nil)
    }

    static func parseFile(_ fileName: String) -> (season: Int?, episode: Int?) {
        let base = (fileName as NSString).deletingPathExtension
        if let c = captures(#"S(\d{1,2})[\s._\-]*E(\d{1,3})"#, in: base), c.count == 2 { return (c[0], c[1]) }
        if let c = captures(#"(?<!\d)(\d{1,2})x(\d{1,3})(?!\d)"#, in: base), c.count == 2 { return (c[0], c[1]) }
        if let c = captures(#"(?<![A-Za-z0-9])E(?:p|pisode)?[\s._\-]*(\d{1,3})(?!\d)"#, in: base), c.count == 1 { return (nil, c[0]) }
        if let c = captures(#"^(\d{1,3})$"#, in: base), c.count == 1 { return (nil, c[0]) }
        return (nil, nil)
    }

    private static func clean(_ s: String) -> String {
        var t = s.trimmingCharacters(in: CharacterSet(charactersIn: " ._-"))
        if !t.contains(" ") { t = t.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ") }
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static func captures(_ pattern: String, in s: String) -> [Int]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (1..<m.numberOfRanges).compactMap { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : Int(ns.substring(with: r))
        }
    }
}

// MARK: - Scanner (only runs on the folder the user picked)

enum TVScanner {
    static let videoExtensions = LibraryPaths.videoExtensions

    static func scan(root: URL) -> [TVShow] {
        guard let en = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var groups: [URL: [URL]] = [:]
        for case let url as URL in en where videoExtensions.contains(url.pathExtension.lowercased()) {
            groups[url.deletingLastPathComponent(), default: []].append(url)
        }

        var shows: [String: TVShow] = [:]
        for (folder, files) in groups {
            let parsed = TVNameParser.parseFolder(folder.lastPathComponent)
            var title = parsed.title
            if title.isEmpty { title = TVNameParser.parseFolder(folder.deletingLastPathComponent().lastPathComponent).title }
            if title.isEmpty { title = folder.lastPathComponent }

            let sorted = files.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            let eps: [TVEpisode] = sorted.enumerated().compactMap { i, f in
                guard !LibraryPaths.relativePath(for: f).isEmpty else { return nil }
                let p = TVNameParser.parseFile(f.lastPathComponent)
                return TVEpisode(id: LibraryPaths.relativePath(for: f),
                                 season: p.season ?? parsed.season ?? 1,
                                 episode: p.episode ?? (i + 1),
                                 fileName: f.lastPathComponent)
            }
            guard !eps.isEmpty else { continue }

            let key = title.lowercased()
            if var existing = shows[key] {
                existing.episodes += eps
                shows[key] = existing
            } else {
                shows[key] = TVShow(id: key, title: title, episodes: eps)
            }
        }

        return shows.values
            .map { show -> TVShow in
                var s = show
                s.episodes.sort { ($0.season, $0.episode) < ($1.season, $1.episode) }
                return s
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}

// MARK: - Store

/// Multi-folder, same as movies. Every folder you add is scanned for shows
/// (a folder can be one show, or a parent holding several show folders).
@MainActor
final class TVLibraryStore: LibraryFolderStore {
    static let shared = TVLibraryStore()

    @Published private(set) var shows: [TVShow] = []

    private init() {
        super.init(defaultsKey: "tv.library.folders")
        migrateLegacyRoot()
    }

    /// Old versions stored a single root under "tv.library.rootRelativePath".
    private func migrateLegacyRoot() {
        let legacyKey = "tv.library.rootRelativePath"
        guard let rel = UserDefaults.standard.string(forKey: legacyKey) else { return }
        UserDefaults.standard.removeObject(forKey: legacyKey)
        guard !rel.isEmpty else { return }   // "" meant Documents itself; not selectable now
        add([LibraryPaths.url(forRelative: rel)])
    }

    override func rescan() {
        let roots = folderURLs.map(\.url)
        guard !roots.isEmpty else { shows = []; return }
        isScanning = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> [TVShow] in
                var merged: [String: TVShow] = [:]
                for root in roots {
                    for show in TVScanner.scan(root: root) {
                        if var existing = merged[show.id] {
                            let known = Set(existing.episodes.map(\.id))
                            existing.episodes += show.episodes.filter { !known.contains($0.id) }
                            existing.episodes.sort { ($0.season, $0.episode) < ($1.season, $1.episode) }
                            merged[show.id] = existing
                        } else {
                            merged[show.id] = show
                        }
                    }
                }
                return merged.values.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            }.value
            shows = result
            isScanning = false
        }
    }
}

// MARK: - Main View

struct TVShowsView: View {
    /// (tapped episode, full episode list of that show). Defaults to the VLC player.
    var onPlay: ((TVEpisode, [TVEpisode]) -> Void)? = nil
    /// Called when the user taps "add folder" (the parent asks Movie vs TV Show first).
    var requestAdd: () -> Void = {}
    var topPadding: CGFloat = 60
    /// Floating tab bar height — reserved at the bottom of the pushed show/episode screen.
    var bottomInset: CGFloat = 0

    @ObservedObject private var store = TVLibraryStore.shared
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @ObservedObject private var omdb = OMDBStore.shared
    @ObservedObject private var progress = PlaybackProgressStore.shared

    @AppStorage("library.layout") private var layoutRaw = MediaLayout.grid.rawValue
    @AppStorage("library.sort.tv") private var sortRaw = MediaSort.title.rawValue

    @State private var query = ""
    @State private var showKey = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)

    private var layout: MediaLayout { MediaLayout(rawValue: layoutRaw) ?? .grid }
    private var sort: MediaSort { MediaSort(rawValue: sortRaw) ?? .title }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func play(_ ep: TVEpisode, in show: TVShow) {
        if let onPlay { onPlay(ep, show.episodes) } else { TVPlayerPresenter.play(ep, queue: show.episodes) }
    }

    // MARK: Derived data

    private func displayTitle(_ s: TVShow) -> String { omdb.info(for: s.omdbKey)?.title ?? s.title }

    private func yearValue(_ s: TVShow) -> Int {
        guard let t = omdb.info(for: s.omdbKey)?.yearText else { return 0 }
        return Int(String(t.prefix(4))) ?? 0
    }

    private func ratingValue(_ s: TVShow) -> Double {
        Double(omdb.info(for: s.omdbKey)?.ratingText ?? "") ?? 0
    }

    private var visibleShows: [TVShow] {
        var list = store.shows
        if !trimmedQuery.isEmpty {
            list = list.filter {
                displayTitle($0).localizedCaseInsensitiveContains(trimmedQuery)
                    || $0.title.localizedCaseInsensitiveContains(trimmedQuery)
            }
        }
        let byTitle: (TVShow, TVShow) -> Bool = {
            displayTitle($0).localizedCaseInsensitiveCompare(displayTitle($1)) == .orderedAscending
        }
        switch sort {
        case .title:
            return list.sorted(by: byTitle)
        case .year:
            return list.sorted { yearValue($0) != yearValue($1) ? yearValue($0) > yearValue($1) : byTitle($0, $1) }
        case .rating:
            return list.sorted { ratingValue($0) != ratingValue($1) ? ratingValue($0) > ratingValue($1) : byTitle($0, $1) }
        case .recent:
            return list.sorted {
                let a = $0.lastActivity(using: progress), b = $1.lastActivity(using: progress)
                return a != b ? a > b : byTitle($0, $1)
            }
        }
    }

    private struct ContinueEntry: Identifiable {
        let show: TVShow
        let up: TVNextUp
        var id: String { show.id }
    }

    /// Shows with activity that still have something to watch: resume or the next episode.
    private var continueEntries: [ContinueEntry] {
        store.shows.compactMap { show -> ContinueEntry? in
            guard show.lastActivity(using: progress) > 0,
                  let up = show.nextUp(using: progress),
                  up.kind == .resume || up.kind == .next else { return nil }
            return ContinueEntry(show: show, up: up)
        }
        .sorted { $0.show.lastActivity(using: progress) > $1.show.lastActivity(using: progress) }
    }

    private var headerSubtitle: String {
        let folders = "\(store.folders.count) folder\(store.folders.count == 1 ? "" : "s")"
        if store.shows.isEmpty { return store.folders.isEmpty ? "" : folders }
        return "\(store.shows.count) show\(store.shows.count == 1 ? "" : "s") · \(folders)"
    }

    // MARK: Body

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                MediaHeader(eyebrow: "WATCH · SERIES", title: "TV Shows", subtitle: headerSubtitle) {
                    if !store.folders.isEmpty {
                        MediaCircleButton(symbol: "arrow.clockwise") { store.rescan() }
                    }
                    MediaCircleButton(symbol: omdb.hasKey ? "key.fill" : "key") { showKey = true }
                    MediaCircleButton(symbol: "folder.badge.plus", filled: true) { requestAdd() }
                }
                .padding(.horizontal, 20)
                .padding(.top, topPadding)

                MediaKindSwitcher()
                    .padding(.horizontal, 20)
                    .padding(.top, 16)

                content
            }
            .background { AppHeaderTheme.backgroundView(image: settingsStore.backgroundImage) }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: TVShow.self) { show in
                TVShowDetailView(show: show, onPlay: onPlay, bottomInset: bottomInset)
            }
        }
        .tint(.white)
        .sheet(isPresented: $showKey) { OMDBKeySheet() }
        .task {
            if !store.folders.isEmpty && store.shows.isEmpty { store.rescan() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.folders.isEmpty {
            MediaEmptyState(symbol: "tv.fill", text: "No TV shows yet.\nAdd a show folder.",
                            button: "Add Folders") { requestAdd() }
        } else if store.isScanning && store.shows.isEmpty {
            ScrollView {
                MediaSkeletonGrid()
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
            }
            .scrollDisabled(true)
        } else if store.shows.isEmpty {
            MediaEmptyState(symbol: "film", text: "No videos found in the selected folders",
                            button: "Add More Folders") { requestAdd() }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    MediaControlsBar(query: $query, sortKey: "library.sort.tv", placeholder: "Search shows")

                    if trimmedQuery.isEmpty && !continueEntries.isEmpty {
                        continueSection
                    }

                    if visibleShows.isEmpty {
                        Text("No shows match “\(trimmedQuery)”")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.5))
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    } else {
                        collection
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                // Reserve room for the floating tab bar (nested NavigationStack
                // doesn't inherit MainAppView's safe-area inset).
                .padding(.bottom, 24 + bottomInset)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { store.rescan() }
        }
    }

    // MARK: Continue watching

    private var continueSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            MediaSectionTitle(text: "Continue Watching")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(continueEntries) { entry in
                        let info = omdb.info(for: entry.show.omdbKey)
                        ContinueWatchingCard(
                            posterURL: info?.posterURL,
                            title: info?.title ?? entry.show.title,
                            subtitle: "\(entry.up.buttonTitle) · \(entry.up.episode.code)",
                            progress: entry.up.progress,
                            symbol: "tv.fill"
                        ) { play(entry.up.episode, in: entry.show) }
                        .task(id: omdb.generation) {
                            await omdb.load(key: entry.show.omdbKey, title: entry.show.title, year: nil, isSeries: true)
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.horizontal, -20)
        }
    }

    // MARK: Collection

    @ViewBuilder
    private var collection: some View {
        if layout == .grid {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(visibleShows) { show in
                    NavigationLink(value: show) { showCard(show) }
                        .buttonStyle(MediaPressStyle())
                        .contextMenu { menuItems(for: show) }
                }
            }
        } else {
            LazyVStack(spacing: 12) {
                ForEach(visibleShows) { show in
                    NavigationLink(value: show) { showRow(show) }
                        .buttonStyle(MediaPressStyle())
                        .contextMenu { menuItems(for: show) }
                }
            }
        }
    }

    @ViewBuilder
    private func menuItems(for show: TVShow) -> some View {
        if let up = show.nextUp(using: progress) {
            Button { play(up.episode, in: show) } label: {
                Label("\(up.buttonTitle) \(up.episode.code)", systemImage: "play.fill")
            }
        }
        Button { progress.setWatched(show.episodes.map(\.url), true) } label: {
            Label("Mark All as Watched", systemImage: "eye")
        }
        Button { progress.setWatched(show.episodes.map(\.url), false) } label: {
            Label("Mark All as Unwatched", systemImage: "eye.slash")
        }
    }

    private func showCard(_ show: TVShow) -> some View {
        let info = omdb.info(for: show.omdbKey)
        let unwatched = show.unwatchedCount(using: progress)

        return VStack(alignment: .leading, spacing: 7) {
            MediaPoster(urlString: info?.posterURL, symbol: "tv.fill")
                .overlay(alignment: .topLeading) {
                    if let r = info?.ratingText { MediaRatingBadge(text: r).padding(6) }
                }
                .overlay(alignment: .topTrailing) {
                    if unwatched > 0 {
                        if unwatched < show.episodes.count { MediaCountBadge(count: unwatched).padding(6) }
                    } else {
                        MediaWatchedBadge().padding(6)
                    }
                }

            Text(info?.title ?? show.title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("\(show.seasons.count) season\(show.seasons.count == 1 ? "" : "s")")
                .font(.caption2)
                .foregroundColor(.white.opacity(0.45))
        }
        .contentShape(Rectangle())
        .task(id: omdb.generation) {
            await omdb.load(key: show.omdbKey, title: show.title, year: nil, isSeries: true)
        }
    }

    private func showRow(_ show: TVShow) -> some View {
        let info = omdb.info(for: show.omdbKey)
        let unwatched = show.unwatchedCount(using: progress)
        let sub = [show.summary, info?.ratingText.map { "★ \($0)" }]
            .compactMap { $0 }.joined(separator: " · ")

        return HStack(spacing: 14) {
            PosterView(urlString: info?.posterURL, width: 56, height: 82, symbol: "tv.fill")
            VStack(alignment: .leading, spacing: 4) {
                Text(info?.title ?? show.title)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text(sub)
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.5))
                    .multilineTextAlignment(.leading)
                if let g = info?.genreText {
                    Text(g)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.4))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if unwatched > 0 && unwatched < show.episodes.count {
                MediaCountBadge(count: unwatched)
            } else if unwatched == 0 {
                MediaWatchedBadge()
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.3))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(MediaStyle.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(MediaStyle.stroke, lineWidth: 0.5))
        .contentShape(Rectangle())
        .task(id: omdb.generation) {
            await omdb.load(key: show.omdbKey, title: show.title, year: nil, isSeries: true)
        }
    }
}

// MARK: - Show Detail

struct TVShowDetailView: View {
    let show: TVShow
    let onPlay: ((TVEpisode, [TVEpisode]) -> Void)?
    /// Floating tab bar height, so the last episodes scroll clear of it.
    var bottomInset: CGFloat = 0

    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @ObservedObject private var omdb = OMDBStore.shared
    @ObservedObject private var tmdb = TMDBStore.shared
    @ObservedObject private var progress = PlaybackProgressStore.shared
    @State private var showKey = false
    @State private var showSource = false
    @State private var selectedSeason: Int?

    private var info: OMDBInfo? { omdb.info(for: show.omdbKey) }

    // MARK: Season selection

    private var seasonKey: String { "tv.lastSeason.\(show.id)" }

    /// The season being listed: the user's pick, else the one they last opened for this
    /// show, else the one they're up to, else the first available. Always one that exists.
    private var activeSeason: Int? {
        if let s = selectedSeason, show.seasons.contains(s) { return s }
        if let saved = UserDefaults.standard.object(forKey: seasonKey) as? Int, show.seasons.contains(saved) { return saved }
        if let up = show.nextUp(using: progress), show.seasons.contains(up.episode.season) { return up.episode.season }
        return show.seasons.first
    }

    private func seasonName(_ s: Int) -> String { s == 0 ? "Specials" : "Season \(s)" }

    private func select(_ s: Int) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { selectedSeason = s }
        UserDefaults.standard.set(s, forKey: seasonKey)
    }

    private func play(_ ep: TVEpisode, fromStart: Bool = false) {
        if fromStart { progress.resetProgress(ep.url) }
        if let onPlay { onPlay(ep, show.episodes) } else { TVPlayerPresenter.play(ep, queue: show.episodes) }
    }

    // MARK: Body

    var body: some View {
        ZStack(alignment: .top) {
            AppHeaderTheme.backgroundView(image: settingsStore.backgroundImage)
            MediaBackdrop(urlString: info?.posterURL)
                .ignoresSafeArea(edges: .top)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    AppHeaderTheme.eyebrowText("SERIES · \(show.seasons.count) SEASON\(show.seasons.count == 1 ? "" : "S")")
                    Text(info?.title ?? show.title)
                        .font(AppHeaderTheme.largeTitleFont)
                        .minimumScaleFactor(0.6)
                        .foregroundColor(.white)
                        .padding(.bottom, 4)

                    if let up = show.nextUp(using: progress) {
                        playButton(up)
                    }

                    OMDBInfoCard(title: show.title,
                                 info: info,
                                 symbol: "tv.fill",
                                 isMissing: omdb.missing.contains(show.omdbKey),
                                 onSetupKey: { showKey = true },
                                 onEditSource: { showSource = true })
                        .padding(.vertical, 8)

                    if let active = activeSeason {
                        if show.seasons.count > 1 { seasonChips(active: active) }
                        seasonHeader(active)
                        ForEach(show.episodes(in: active)) { ep in
                            episodeRow(ep)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24 + bottomInset)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .sheet(isPresented: $showKey) { OMDBKeySheet() }
        .sheet(isPresented: $showSource) {
            OMDBSourceSheet(key: show.omdbKey, initialQuery: show.title, isSeries: true)
        }
        .task(id: omdb.generation) {
            await omdb.load(key: show.omdbKey, title: show.title, year: nil, isSeries: true)
        }
        // Episode thumbnails: reload when the season, the TMDB key, or the OMDB match (IMDb ID) changes.
        .task(id: thumbTaskID) {
            guard let season = activeSeason else { return }
            await tmdb.loadSeason(showKey: show.omdbKey,
                                  title: info?.title ?? show.title,
                                  imdbID: info?.imdbIDText,
                                  season: season)
        }
    }

    private var thumbTaskID: String {
        "\(activeSeason ?? -1)|\(tmdb.generation)|\(info?.imdbIDText ?? "")"
    }

    // MARK: Play button

    private func playButton(_ up: TVNextUp) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if show.seasons.contains(up.episode.season) { select(up.episode.season) }
            play(up.episode)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "play.fill").font(.system(size: 18, weight: .bold))
                VStack(alignment: .leading, spacing: 2) {
                    Text(up.buttonTitle)
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                    Text(up.progress > 0
                         ? "\(up.episode.code) · \(Int(up.progress * 100))% watched"
                         : up.episode.code)
                        .font(.system(size: 12, weight: .medium))
                        .opacity(0.85)
                }
                Spacer()
            }
            .foregroundColor(.white)
            .padding(.horizontal, 18)
            .frame(height: 58)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [MediaStyle.accent, MediaStyle.accent.opacity(0.7)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            )
            .overlay(alignment: .bottom) {
                if up.progress > 0 {
                    MediaProgressBar(value: up.progress, height: 3).padding(.horizontal, 18).padding(.bottom, 6)
                }
            }
        }
        .buttonStyle(MediaPressStyle())
    }

    // MARK: Seasons

    private func seasonChips(active: Int) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(show.seasons, id: \.self) { s in
                        let on = s == active
                        Button { select(s) } label: {
                            Text(s == 0 ? "Specials" : "S\(s)")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundColor(on ? .white : .white.opacity(0.6))
                                .padding(.horizontal, 16)
                                .frame(height: 36)
                                .background(Capsule().fill(on ? MediaStyle.accent : Color.white.opacity(0.1)))
                        }
                        .buttonStyle(MediaPressStyle(scale: 0.93))
                        .id(s)
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.horizontal, -20)
            .onAppear { proxy.scrollTo(active, anchor: .center) }
            .onChange(of: active) { _, new in
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(new, anchor: .center) }
            }
        }
        .padding(.top, 4)
    }

    private func seasonHeader(_ season: Int) -> some View {
        let eps = show.episodes(in: season)
        let done = eps.filter { progress.isWatched($0.url) }.count

        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(seasonName(season))
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                Text("\(done) of \(eps.count) watched")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.5))
                    .contentTransition(.numericText())
            }
            Spacer()
            Menu {
                Button { progress.setWatched(eps.map(\.url), true) } label: {
                    Label("Mark Season as Watched", systemImage: "eye")
                }
                Button { progress.setWatched(eps.map(\.url), false) } label: {
                    Label("Mark Season as Unwatched", systemImage: "eye.slash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
        }
        .padding(.top, 6)
    }

    // MARK: Episodes

    private func episodeRow(_ ep: TVEpisode) -> some View {
        let p = progress.progress(for: ep.url)
        let watched = progress.isWatched(ep.url)
        let name = tmdb.episodeName(showKey: show.omdbKey, imdbID: info?.imdbIDText,
                                    season: ep.season, episode: ep.episode)
        let still = tmdb.stillURL(showKey: show.omdbKey, imdbID: info?.imdbIDText,
                                  season: ep.season, episode: ep.episode)

        return Button { play(ep) } label: {
            HStack(spacing: 12) {
                EpisodeThumbnail(urlString: still, number: ep.episode)
                    .opacity(watched && p == 0 ? 0.55 : 1)
                    .overlay(alignment: .bottom) {
                        if p > 0 { MediaProgressBar(value: p).padding(.horizontal, 6).padding(.bottom, 5) }
                    }

                VStack(alignment: .leading, spacing: 2) {
                    Text(ep.code)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                    Text(name ?? ep.fileName)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)

                if watched && p == 0 {
                    MediaWatchedBadge()
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13))
                        .foregroundColor(p > 0 ? MediaStyle.accent : .white.opacity(0.6))
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(p > 0 ? MediaStyle.accent.opacity(0.14) : MediaStyle.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(p > 0 ? MediaStyle.accent.opacity(0.35) : MediaStyle.stroke, lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MediaPressStyle())
        .contextMenu {
            Button { play(ep) } label: {
                Label(p > 0 ? "Resume" : "Play", systemImage: "play.fill")
            }
            if p > 0 {
                Button { play(ep, fromStart: true) } label: {
                    Label("Start Over", systemImage: "arrow.counterclockwise")
                }
            }
            Button {
                if watched { progress.setWatched([ep.url], false) } else { progress.markWatched(ep.url) }
            } label: {
                Label(watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: watched ? "eye.slash" : "eye")
            }
            Button {
                let order = show.playbackOrder
                if let i = order.firstIndex(of: ep) {
                    progress.setWatched(order[...i].map(\.url), true)
                }
            } label: {
                Label("Mark Watched Up to Here", systemImage: "checkmark.circle")
            }
        }
    }
}
