//
//  TVEpisode.swift
//  Wz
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
    static func play(_ episode: TVEpisode) {
        guard let presenter = TopViewController.find() else { return }
        guard FileManager.default.fileExists(atPath: episode.url.path) else {
            PlaybackAlert.fileMissing(episode.fileName); return
        }
        // Don't override a subtitle the user already picked for this file inside the player
        // (same key VLCPlayerViewController uses for `subtitleKey`).
        let hasSaved = UserDefaults.standard.string(forKey: "vlc_srt_\(episode.url.absoluteString)") != nil
        let player = VLCPlayerViewController(url: episode.url,
                                             subtitleURL: hasSaved ? nil : episode.subtitleURL)
        presenter.present(player, animated: true)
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
    @State private var showKey = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, 20)
                    .padding(.top, topPadding)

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

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                AppHeaderTheme.eyebrowText("WATCH · SERIES")
                Text("TV Shows")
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
            emptyState(symbol: "tv.fill", text: "No TV shows yet.\nAdd a show folder.",
                       button: "Add Folders") { requestAdd() }
        } else if store.isScanning && store.shows.isEmpty {
            VStack { Spacer(); ProgressView().tint(.white); Spacer() }
                .frame(maxWidth: .infinity)
        } else if store.shows.isEmpty {
            emptyState(symbol: "film", text: "No videos found in the selected folders",
                       button: "Add More Folders") { requestAdd() }
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(store.shows) { show in
                        NavigationLink(value: show) { showRow(show) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 24)
                .padding(.bottom, 24)
            }
            .refreshable { store.rescan() }
        }
    }

    private func showRow(_ show: TVShow) -> some View {
        let info = omdb.info(for: show.omdbKey)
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
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.3))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.06)))
        .task(id: omdb.generation) {
            await omdb.load(key: show.omdbKey, title: show.title, year: nil, isSeries: true)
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

    private func iconTile(side: CGFloat, symbol: String = "tv.fill") -> some View {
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

// MARK: - Show Detail

struct TVShowDetailView: View {
    let show: TVShow
    let onPlay: ((TVEpisode, [TVEpisode]) -> Void)?
    /// Floating tab bar height, so the last episodes scroll clear of it.
    var bottomInset: CGFloat = 0

    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @ObservedObject private var omdb = OMDBStore.shared
    @ObservedObject private var tmdb = TMDBStore.shared
    @State private var showKey = false
    @State private var showSource = false
    @State private var selectedSeason: Int?

    // MARK: Season selection

    private var seasonKey: String { "tv.lastSeason.\(show.id)" }

    /// The season being listed: the user's pick, else the one they last opened
    /// for this show, else the first available. Always one that exists.
    private var activeSeason: Int? {
        if let s = selectedSeason, show.seasons.contains(s) { return s }
        if let saved = UserDefaults.standard.object(forKey: seasonKey) as? Int, show.seasons.contains(saved) { return saved }
        return show.seasons.first
    }

    private func seasonName(_ s: Int) -> String { s == 0 ? "Specials" : "Season \(s)" }

    private func episodeCountText(_ s: Int) -> String {
        let n = show.episodes(in: s).count
        return "\(n) episode\(n == 1 ? "" : "s")"
    }

    private func select(_ s: Int) {
        selectedSeason = s
        UserDefaults.standard.set(s, forKey: seasonKey)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                AppHeaderTheme.eyebrowText("SERIES · \(show.seasons.count) SEASON\(show.seasons.count == 1 ? "" : "S")")
                Text(omdb.info(for: show.omdbKey)?.title ?? show.title)
                    .font(AppHeaderTheme.largeTitleFont)
                    .minimumScaleFactor(0.6)
                    .foregroundColor(.white)
                    .padding(.bottom, 8)

                OMDBInfoCard(title: show.title,
                             info: omdb.info(for: show.omdbKey),
                             symbol: "tv.fill",
                             isMissing: omdb.missing.contains(show.omdbKey),
                             onSetupKey: { showKey = true },
                             onEditSource: { showSource = true })
                    .padding(.bottom, 8)

                if let active = activeSeason {
                    seasonPicker(active: active)
                        .padding(.top, 4)
                        .padding(.bottom, 2)

                    ForEach(show.episodes(in: active)) { ep in
                        episodeRow(ep)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24 + bottomInset)
        }
        .background { AppHeaderTheme.backgroundView(image: settingsStore.backgroundImage) }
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
                                  title: omdb.info(for: show.omdbKey)?.title ?? show.title,
                                  imdbID: omdb.info(for: show.omdbKey)?.imdbIDText,
                                  season: season)
        }
    }

    private var thumbTaskID: String {
        "\(activeSeason ?? -1)|\(tmdb.generation)|\(omdb.info(for: show.omdbKey)?.imdbIDText ?? "")"
    }

    /// Menu of every available season (scales to 20+ season series) with
    /// previous / next steppers; only the chosen season's episodes are listed.
    private func seasonPicker(active: Int) -> some View {
        let seasons = show.seasons
        let index = seasons.firstIndex(of: active) ?? 0

        return HStack(spacing: 10) {
            Menu {
                ForEach(seasons, id: \.self) { s in
                    Button { select(s) } label: {
                        if s == active {
                            Label("\(seasonName(s)) · \(episodeCountText(s))", systemImage: "checkmark")
                        } else {
                            Text("\(seasonName(s)) · \(episodeCountText(s))")
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(seasonName(active))
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                    Text(episodeCountText(active))
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.6))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 16)
                .frame(height: 42)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                .contentShape(Capsule())
            }

            seasonStepButton("chevron.left", enabled: index > 0) { select(seasons[index - 1]) }
            seasonStepButton("chevron.right", enabled: index < seasons.count - 1) { select(seasons[index + 1]) }
        }
    }

    private func seasonStepButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white.opacity(enabled ? 0.9 : 0.25))
                .frame(width: 42, height: 42)
                .background(Circle().fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func episodeRow(_ ep: TVEpisode) -> some View {
        Button {
            if let onPlay { onPlay(ep, show.episodes) } else { TVPlayerPresenter.play(ep) }
        } label: {
            HStack(spacing: 12) {
                EpisodeThumbnail(
                    urlString: tmdb.stillURL(showKey: show.omdbKey,
                                             imdbID: omdb.info(for: show.omdbKey)?.imdbIDText,
                                             season: ep.season, episode: ep.episode),
                    number: ep.episode)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ep.code)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                    Text(ep.fileName)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Image(systemName: "play.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.6))
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
        }
        .buttonStyle(.plain)
    }
}
