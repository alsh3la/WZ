//
//  Movie.swift
//  Wz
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
    static func play(_ movie: Movie) {
        guard let presenter = TopViewController.find() else { return }
        guard FileManager.default.fileExists(atPath: movie.url.path) else {
            PlaybackAlert.fileMissing(movie.url.lastPathComponent); return
        }
        // Don't override a subtitle the user already picked for this file inside the player
        // (same key VLCPlayerViewController uses for `subtitleKey`).
        let hasSaved = UserDefaults.standard.string(forKey: "vlc_srt_\(movie.url.absoluteString)") != nil
        let player = VLCPlayerViewController(url: movie.url, subtitleURL: hasSaved ? nil : movie.subtitleURL)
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

    @ObservedObject private var store = MovieLibraryStore.shared
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @ObservedObject private var omdb = OMDBStore.shared
    @State private var showKey = false
    @State private var infoMovie: Movie?

    private func play(_ movie: Movie) {
        if let onPlay { onPlay(movie) } else { MoviePlayerPresenter.play(movie) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, topPadding)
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

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                AppHeaderTheme.eyebrowText("WATCH · FILMS")
                Text("Movies")
                    .font(AppHeaderTheme.largeTitleFont)
                    .foregroundColor(.white)
                if !store.folders.isEmpty {
                    Label("\(store.folders.count) folder\(store.folders.count == 1 ? "" : "s")", systemImage: "folder.fill")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.white.opacity(0.5))
                        .padding(.top, 2)
                }
            }
            Spacer()
            HStack(spacing: 10) {
                if !store.folders.isEmpty {
                    circleButton("arrow.clockwise") { store.rescan() }
                }
                circleButton(omdb.hasKey ? "key.fill" : "key") { showKey = true }
                circleButton("folder.badge.plus") { requestAdd() }
            }
            .padding(.top, 6)
        }
    }

    private func circleButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var content: some View {
        if store.folders.isEmpty {
            emptyState(symbol: "film.fill", text: "No movies yet.\nAdd one folder per movie.",
                       button: "Add Folders") { requestAdd() }
        } else if store.isScanning && store.movies.isEmpty {
            VStack { Spacer(); ProgressView().tint(.white); Spacer() }
                .frame(maxWidth: .infinity)
        } else if store.movies.isEmpty {
            emptyState(symbol: "film", text: "No videos found in the selected folders",
                       button: "Add More Folders") { requestAdd() }
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(store.movies) { movie in
                        movieRow(movie)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .padding(.bottom, 24)
            }
            .refreshable { store.rescan() }
        }
    }

    private func movieRow(_ movie: Movie) -> some View {
        let info = omdb.info(for: movie.omdbKey)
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
                    }
                    Spacer()
                    Image(systemName: "play.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.6))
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
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.06)))
        .contextMenu {
            Button { infoMovie = movie } label: { Label("Info", systemImage: "info.circle") }
            Button(role: .destructive) { store.remove(movie.id) } label: {
                Label("Remove from Library", systemImage: "trash")
            }
        }
        .task(id: omdb.generation) {
            await omdb.load(key: movie.omdbKey, title: movie.title, year: movie.year, isSeries: false)
        }
    }

    private func emptyState(symbol: String, text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 14) {
            Spacer()
            iconTile(side: 64, symbol: symbol)
            Text(text)
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.5))
                .multilineTextAlignment(.center)
            Button(action: action) {
                Text(button)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.blue))
            }
            .buttonStyle(.plain)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity)
    }

    private func iconTile(side: CGFloat, symbol: String = "film.fill") -> some View {
        RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)
            .fill(Color(red: 0.09, green: 0.16, blue: 0.30))
            .frame(width: side, height: side)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: side * 0.42, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(colors: AppHeaderTheme.eyebrowGradient, startPoint: .top, endPoint: .bottom)
                    )
            )
    }
}
