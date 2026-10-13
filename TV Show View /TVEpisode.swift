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
    let id: String            // full path, unique
    let url: URL
    let season: Int
    let episode: Int
    let fileName: String

    var code: String { String(format: "S%02d · E%02d", season, episode) }
}

struct TVShow: Identifiable, Hashable {
    let id: String            // lowercased title
    let title: String
    var episodes: [TVEpisode]
    var imdbID: String? = nil // reserved for OMDB step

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
    static let videoExtensions: Set<String> = ["mp4", "m4v"]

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
            let eps: [TVEpisode] = sorted.enumerated().map { i, f in
                let p = TVNameParser.parseFile(f.lastPathComponent)
                return TVEpisode(id: f.path, url: f,
                                 season: p.season ?? parsed.season ?? 1,
                                 episode: p.episode ?? (i + 1),
                                 fileName: f.lastPathComponent)
            }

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

@MainActor
final class TVLibraryStore: ObservableObject {
    static let shared = TVLibraryStore()

    @Published private(set) var shows: [TVShow] = []
    @Published private(set) var isScanning = false
    @Published private(set) var rootRelativePath: String?   // relative to Documents ("" = Documents itself)

    private let defaultsKey = "tv.library.rootRelativePath"

    static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var rootURL: URL? {
        guard let rel = rootRelativePath else { return nil }
        return rel.isEmpty ? Self.documentsURL : Self.documentsURL.appendingPathComponent(rel, isDirectory: true)
    }

    var displayPath: String {
        guard let rel = rootRelativePath else { return "" }
        return rel.isEmpty ? "Documents" : "Documents/\(rel)"
    }

    private init() {
        rootRelativePath = UserDefaults.standard.string(forKey: defaultsKey)
    }

    /// Stored relative so it survives the app container path changing between installs/updates.
    func select(_ url: URL) {
        let docs = Self.documentsURL.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        let rel = p.hasPrefix(docs + "/") ? String(p.dropFirst(docs.count + 1)) : ""
        rootRelativePath = rel
        UserDefaults.standard.set(rel, forKey: defaultsKey)
        rescan()
    }

    func clearSelection() {
        rootRelativePath = nil
        shows = []
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    func rescan() {
        guard let root = rootURL else { shows = []; return }
        isScanning = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { TVScanner.scan(root: root) }.value
            shows = result
            isScanning = false
        }
    }
}

// MARK: - Main View

struct TVShowsView: View {
    /// (tapped episode, full episode list of that show). Wire to VLC in step 3.
    var onPlay: ((TVEpisode, [TVEpisode]) -> Void)? = nil

    @ObservedObject private var store = TVLibraryStore.shared
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @State private var showPicker = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, 20)
                    .padding(.top, 60)

                content
            }
            .background { AppHeaderTheme.backgroundView(image: settingsStore.backgroundImage) }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: TVShow.self) { show in
                TVShowDetailView(show: show, onPlay: onPlay)
            }
        }
        .tint(.white)
        .sheet(isPresented: $showPicker) {
            TVFolderPickerView { url in
                store.select(url)
            }
        }
        .task {
            if store.rootRelativePath != nil && store.shows.isEmpty { store.rescan() }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                AppHeaderTheme.eyebrowText("WATCH · SERIES")
                Text("TV Shows")
                    .font(AppHeaderTheme.largeTitleFont)
                    .foregroundColor(.white)
                if store.rootRelativePath != nil {
                    Label(store.displayPath, systemImage: "folder.fill")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.white.opacity(0.5))
                        .padding(.top, 2)
                }
            }
            Spacer()
            HStack(spacing: 10) {
                if store.rootRelativePath != nil {
                    circleButton("arrow.clockwise") { store.rescan() }
                }
                circleButton("folder.badge.plus") { showPicker = true }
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
        if store.rootRelativePath == nil {
            emptyState(symbol: "tv.fill", text: "No folder selected",
                       button: "Select Folder") { showPicker = true }
        } else if store.isScanning && store.shows.isEmpty {
            VStack { Spacer(); ProgressView().tint(.white); Spacer() }
                .frame(maxWidth: .infinity)
        } else if store.shows.isEmpty {
            emptyState(symbol: "film", text: "No MP4 files found in \(store.displayPath)",
                       button: "Choose Another Folder") { showPicker = true }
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
        HStack(spacing: 14) {
            iconTile(side: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(show.title)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(2)
                Text(show.summary)
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.5))
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.3))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.06)))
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

    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @State private var showPlayerAlert = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                AppHeaderTheme.eyebrowText("SERIES · \(show.seasons.count) SEASON\(show.seasons.count == 1 ? "" : "S")")
                Text(show.title)
                    .font(AppHeaderTheme.largeTitleFont)
                    .minimumScaleFactor(0.6)
                    .foregroundColor(.white)
                    .padding(.bottom, 8)

                ForEach(show.seasons, id: \.self) { season in
                    Text("SEASON \(season)")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .tracking(2)
                        .foregroundColor(.white.opacity(0.45))
                        .padding(.top, 12)

                    ForEach(show.episodes(in: season)) { ep in
                        episodeRow(ep)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background { AppHeaderTheme.backgroundView(image: settingsStore.backgroundImage) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .alert("Player not linked yet", isPresented: $showPlayerAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("VLC playback gets wired in the next step.")
        }
    }

    private func episodeRow(_ ep: TVEpisode) -> some View {
        Button {
            if let onPlay { onPlay(ep, show.episodes) } else { showPlayerAlert = true }
        } label: {
            HStack(spacing: 12) {
                Text(String(format: "E%02d", ep.episode))
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .frame(width: 46, height: 36)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.1)))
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

// MARK: - Folder Picker (inside the app's Documents)

struct TVFolderPickerView: View {
    let onSelect: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path: [URL] = []

    var body: some View {
        NavigationStack(path: $path) {
            TVFolderLevelView(folder: TVLibraryStore.documentsURL, isRoot: true, onPick: pick)
                .navigationDestination(for: URL.self) { url in
                    TVFolderLevelView(folder: url, isRoot: false, onPick: pick)
                }
        }
        .tint(.white)
        .preferredColorScheme(.dark)
    }

    private func pick(_ url: URL) {
        onSelect(url)
        dismiss()
    }
}

private struct TVFolderLevelView: View {
    struct Row: Identifiable {
        let url: URL
        let videoCount: Int
        var id: URL { url }
    }

    let folder: URL
    let isRoot: Bool
    let onPick: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var rows: [Row] = []
    @State private var loaded = false

    var body: some View {
        List {
            if loaded && rows.isEmpty {
                Text("No subfolders")
                    .foregroundColor(.white.opacity(0.5))
                    .listRowBackground(Color.clear)
            }
            ForEach(rows) { row in
                NavigationLink(value: row.url) {
                    HStack {
                        Image(systemName: "folder.fill").foregroundColor(Color(red: 0.478, green: 0.686, blue: 0.988))
                        Text(row.url.lastPathComponent).foregroundColor(.white)
                        Spacer()
                        if row.videoCount > 0 {
                            Text("\(row.videoCount) mp4")
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.45))
                        }
                    }
                }
                .listRowBackground(Color.white.opacity(0.06))
            }
        }
        .scrollContentBackground(.hidden)
        .background { AppHeaderTheme.backgroundView() }
        .navigationTitle(isRoot ? "Documents" : folder.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isRoot {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Use This Folder") { onPick(folder) }.fontWeight(.semibold)
            }
        }
        .task { await load() }
    }

    private func load() async {
        let target = folder
        let result: [Row] = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let items = (try? fm.contentsOfDirectory(
                at: target,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            return items
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                .map { dir in
                    var n = 0
                    if let en = fm.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                        for case let u as URL in en where TVScanner.videoExtensions.contains(u.pathExtension.lowercased()) { n += 1 }
                    }
                    return Row(url: dir, videoCount: n)
                }
        }.value
        rows = result
        loaded = true
    }
}