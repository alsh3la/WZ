//
//  Movie.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  MoviesView.swift
//  Movie library tab. Every folder you add = ONE movie (pick as many folders as you want).
//
//  Folder name  = movie title, optional year: "Inception (2010)", "Inception 2010", "Inception.2010.1080p"
//  Main video   = the largest video file inside the folder (extras/samples are ignored)
//  Subtitles    = first .srt / .vtt found in the folder is loaded automatically
//

import SwiftUI
import UIKit

// MARK: - Model

struct Movie: Identifiable, Hashable {
    let id: String            // folder path relative to Documents
    let title: String
    let year: Int?
    let url: URL              // main video file
    let sizeBytes: Int64
    let subtitleURL: URL?

    /// Cache key for OMDB lookups.
    var omdbKey: String { "m|\(title.lowercased())|\(year ?? 0)" }

    var detail: String {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        if sizeBytes > 0 { parts.append(ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Name Parsing

enum MovieNameParser {
    static func parse(_ folderName: String) -> (title: String, year: Int?) {
        // 1) "(2010)" / "[2010]"
        if let m = match(#"^(.*?)[\s._\-]*[\(\[]((?:19|20)\d{2})[\)\]]"#, in: folderName), !clean(m.0).isEmpty {
            return (clean(m.0), Int(m.1))
        }
        // 2) dotted release names: "Inception.2010.1080p..."
        if let m = match(#"^(.*?)[\s._\-]+((?:19|20)\d{2})(?:[\s._\-]|$)"#, in: folderName), !clean(m.0).isEmpty {
            return (clean(m.0), Int(m.1))
        }
        let c = clean(folderName)
        return (c.isEmpty ? folderName : c, nil)
    }

    private static func clean(_ s: String) -> String {
        var t = s.trimmingCharacters(in: CharacterSet(charactersIn: " ._-"))
        if !t.contains(" ") { t = t.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ") }
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static func match(_ pattern: String, in s: String) -> (String, String)? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 3 else { return nil }
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }
}

// MARK: - Scanner

enum MovieScanner {
    static func scanMovie(folder: URL, id: String) -> Movie? {
        guard let en = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return nil }

        var videos: [(url: URL, size: Int64)] = []
        var subs: [URL] = []
        for case let url as URL in en {
            let ext = url.pathExtension.lowercased()
            if LibraryPaths.videoExtensions.contains(ext) {
                let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                videos.append((url, size))
            } else if ext == "srt" || ext == "vtt" {
                subs.append(url)
            }
        }
        guard let main = videos.max(by: { $0.size < $1.size }) else { return nil }
        // Rebuild from the current Documents path so the URL always resolves.
        let mainRel = LibraryPaths.relativePath(for: main.url)
        let mainURL = mainRel.isEmpty ? main.url : LibraryPaths.fileURL(forRelative: mainRel)
        subs.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        let parsed = MovieNameParser.parse(folder.lastPathComponent)
        return Movie(id: id, title: parsed.title, year: parsed.year,
                     url: mainURL, sizeBytes: main.size, subtitleURL: subs.first)
    }
}

// MARK: - Store

@MainActor
final class MovieLibraryStore: LibraryFolderStore {
    static let shared = MovieLibraryStore()

    @Published private(set) var movies: [Movie] = []

    private init() { super.init(defaultsKey: "movie.library.folders") }

    override func rescan() {
        let items = folderURLs
        guard !items.isEmpty else { movies = []; return }
        isScanning = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                items.compactMap { MovieScanner.scanMovie(folder: $0.url, id: $0.rel) }
            }.value
            movies = result.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            isScanning = false
        }
    }
}

// MARK: - Player

@MainActor
enum MoviePlayerPresenter {
    static func play(_ movie: Movie, fromStart: Bool = false) {
        guard let presenter = TopViewController.find() else { return }
        guard FileManager.default.fileExists(atPath: movie.url.path) else {
            PlaybackAlert.fileMissing(movie.url.lastPathComponent); return
        }
        if fromStart { PlaybackProgressStore.shared.resetProgress(movie.url) }
        // Don't override a subtitle the user already picked for this file inside the player
        // (same key VLCPlayerViewController uses for `subtitleKey`).
        let hasSaved = UserDefaults.standard.string(forKey: "vlc_srt_\(movie.url.absoluteString)") != nil
        let player = VLCPlayerViewController(url: movie.url, subtitleURL: hasSaved ? nil : movie.subtitleURL)
        // Feeds Continue Watching / watched marks in the library.
        player.onPlaybackProgress = { url, _ in
            Task { @MainActor in PlaybackProgressStore.shared.recordProgress(url) }
        }
        player.onPlaybackFinished = { url in
            Task { @MainActor in PlaybackProgressStore.shared.markWatched(url) }
        }
        presenter.present(player, animated: true)
    }
}

// MARK: - Main View

struct MoviesView: View {
    /// Override to handle playback yourself. Defaults to the VLC player.
    var onPlay: ((Movie) -> Void)? = nil
    /// Called when the user taps "add folder" (the parent asks Movie vs TV Show first).
    var requestAdd: () -> Void = {}
    var topPadding: CGFloat = 60
    /// Floating tab bar height — reserved at the bottom of the list so the last movie scrolls clear of it.
    var bottomInset: CGFloat = 0

    @ObservedObject private var store = MovieLibraryStore.shared
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @ObservedObject private var omdb = OMDBStore.shared
    @ObservedObject private var progress = PlaybackProgressStore.shared

    @AppStorage("library.layout") private var layoutRaw = MediaLayout.grid.rawValue
    @AppStorage("library.sort.movie") private var sortRaw = MediaSort.title.rawValue

    @State private var query = ""
    @State private var showKey = false
    @State private var infoMovie: Movie?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)

    private var layout: MediaLayout { MediaLayout(rawValue: layoutRaw) ?? .grid }
    private var sort: MediaSort { MediaSort(rawValue: sortRaw) ?? .title }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func play(_ movie: Movie, fromStart: Bool = false) {
        if fromStart { progress.resetProgress(movie.url) }
        if let onPlay { onPlay(movie) } else { MoviePlayerPresenter.play(movie) }
    }

    // MARK: Derived data

    private func displayTitle(_ m: Movie) -> String { omdb.info(for: m.omdbKey)?.title ?? m.title }

    private func yearValue(_ m: Movie) -> Int {
        if let y = m.year { return y }
        if let t = omdb.info(for: m.omdbKey)?.yearText { return Int(String(t.prefix(4))) ?? 0 }
        return 0
    }

    private func ratingValue(_ m: Movie) -> Double {
        Double(omdb.info(for: m.omdbKey)?.ratingText ?? "") ?? 0
    }

    private var visibleMovies: [Movie] {
        var list = store.movies
        if !trimmedQuery.isEmpty {
            list = list.filter {
                displayTitle($0).localizedCaseInsensitiveContains(trimmedQuery)
                    || $0.title.localizedCaseInsensitiveContains(trimmedQuery)
            }
        }
        let byTitle: (Movie, Movie) -> Bool = {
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
                let a = progress.lastPlayed($0.url), b = progress.lastPlayed($1.url)
                return a != b ? a > b : byTitle($0, $1)
            }
        }
    }

    private var continueMovies: [Movie] {
        store.movies
            .filter { progress.progress(for: $0.url) > 0 }
            .sorted { progress.lastPlayed($0.url) > progress.lastPlayed($1.url) }
    }

    private var headerSubtitle: String {
        let folders = "\(store.folders.count) folder\(store.folders.count == 1 ? "" : "s")"
        if store.movies.isEmpty { return store.folders.isEmpty ? "" : folders }
        return "\(store.movies.count) film\(store.movies.count == 1 ? "" : "s") · \(folders)"
    }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MediaHeader(eyebrow: "WATCH · FILMS", title: "Movies", subtitle: headerSubtitle) {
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
        .sheet(isPresented: $showKey) { OMDBKeySheet() }
        .sheet(item: $infoMovie) { movie in
            MovieDetailSheet(movie: movie) { play(movie) }
        }
        .task {
            if !store.folders.isEmpty && store.movies.isEmpty { store.rescan() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.folders.isEmpty {
            MediaEmptyState(symbol: "film.fill", text: "No movies yet.\nAdd one folder per movie.",
                            button: "Add Folders") { requestAdd() }
        } else if store.isScanning && store.movies.isEmpty {
            ScrollView {
                MediaSkeletonGrid()
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
            }
            .scrollDisabled(true)
        } else if store.movies.isEmpty {
            MediaEmptyState(symbol: "film", text: "No videos found in the selected folders",
                            button: "Add More Folders") { requestAdd() }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    MediaControlsBar(query: $query, sortKey: "library.sort.movie", placeholder: "Search movies")

                    if trimmedQuery.isEmpty && !continueMovies.isEmpty {
                        continueSection
                    }

                    if visibleMovies.isEmpty {
                        Text("No movies match “\(trimmedQuery)”")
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
                // Reserve room for the floating tab bar.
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
                    ForEach(continueMovies) { movie in
                        let info = omdb.info(for: movie.omdbKey)
                        ContinueWatchingCard(
                            posterURL: info?.posterURL,
                            title: info?.title ?? movie.title,
                            subtitle: "\(Int(progress.progress(for: movie.url) * 100))% watched",
                            progress: progress.progress(for: movie.url),
                            symbol: "film.fill"
                        ) { play(movie) }
                        .task(id: omdb.generation) {
                            await omdb.load(key: movie.omdbKey, title: movie.title, year: movie.year, isSeries: false)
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
                ForEach(visibleMovies) { movieCard($0) }
            }
        } else {
            LazyVStack(spacing: 12) {
                ForEach(visibleMovies) { movieRow($0) }
            }
        }
    }

    private func menuItems(for movie: Movie) -> some View {
        let p = progress.progress(for: movie.url)
        let watched = progress.isWatched(movie.url)
        return Group {
            Button { play(movie) } label: {
                Label(p > 0 ? "Resume" : "Play", systemImage: "play.fill")
            }
            if p > 0 {
                Button { play(movie, fromStart: true) } label: {
                    Label("Start Over", systemImage: "arrow.counterclockwise")
                }
            }
            Button { infoMovie = movie } label: { Label("Info", systemImage: "info.circle") }
            Button {
                if watched { progress.setWatched([movie.url], false) } else { progress.markWatched(movie.url) }
            } label: {
                Label(watched ? "Mark as Unwatched" : "Mark as Watched",
                      systemImage: watched ? "eye.slash" : "eye")
            }
            Button(role: .destructive) { store.remove(movie.id) } label: {
                Label("Remove from Library", systemImage: "trash")
            }
        }
    }

    private func movieCard(_ movie: Movie) -> some View {
        let info = omdb.info(for: movie.omdbKey)
        let p = progress.progress(for: movie.url)
        let watched = progress.isWatched(movie.url)
        let year = info?.yearText ?? movie.year.map(String.init)

        return Button { infoMovie = movie } label: {
            VStack(alignment: .leading, spacing: 7) {
                MediaPoster(urlString: info?.posterURL, symbol: "film.fill")
                    .overlay(alignment: .topLeading) {
                        if let r = info?.ratingText { MediaRatingBadge(text: r).padding(6) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if watched && p == 0 { MediaWatchedBadge().padding(6) }
                    }
                    .overlay(alignment: .bottom) {
                        if p > 0 { MediaProgressBar(value: p).padding(8) }
                    }

                Text(info?.title ?? movie.title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let year {
                    Text(year).font(.caption2).foregroundColor(.white.opacity(0.45))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(MediaPressStyle())
        .contextMenu { menuItems(for: movie) }
        .task(id: omdb.generation) {
            await omdb.load(key: movie.omdbKey, title: movie.title, year: movie.year, isSeries: false)
        }
    }

    private func movieRow(_ movie: Movie) -> some View {
        let info = omdb.info(for: movie.omdbKey)
        let p = progress.progress(for: movie.url)
        let watched = progress.isWatched(movie.url)
        let sub = [movie.detail, info?.ratingText.map { "★ \($0)" }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")

        return HStack(spacing: 10) {
            Button { play(movie) } label: {
                HStack(spacing: 14) {
                    PosterView(urlString: info?.posterURL, width: 56, height: 82, symbol: "film.fill")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(info?.title ?? movie.title)
                            .font(.system(size: 18, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                        if !sub.isEmpty {
                            Text(sub)
                                .font(.subheadline)
                                .foregroundColor(.white.opacity(0.5))
                                .multilineTextAlignment(.leading)
                        }
                        if let g = info?.genreText {
                            Text(g)
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.4))
                                .lineLimit(1)
                        }
                        if p > 0 {
                            MediaProgressBar(value: p).padding(.top, 2)
                        }
                    }
                    Spacer(minLength: 4)
                    if watched && p == 0 {
                        MediaWatchedBadge()
                    } else {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13))
                            .foregroundColor(MediaStyle.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button { infoMovie = movie } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 20))
                    .foregroundColor(.white.opacity(0.7))
                    .frame(width: 36, height: 44)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(MediaStyle.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(MediaStyle.stroke, lineWidth: 0.5))
        .contextMenu { menuItems(for: movie) }
        .task(id: omdb.generation) {
            await omdb.load(key: movie.omdbKey, title: movie.title, year: movie.year, isSeries: false)
        }
    }
}
