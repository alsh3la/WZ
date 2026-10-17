//
//  MediaStyle.swift
//  Grim
//
//  Created by rs on 16/10/2026.
//


//
//  MediaUI.swift
//  Grim
//
//  Shared building blocks for the Movies / TV Shows library screens.
//  • MediaStyle               – accent-theme-aware colors
//  • PlaybackProgressStore    – resume progress (read from the VLC player's saved
//                               position), watched marks and last-played times
//  • PosterFill / MediaPoster / MediaBackdrop – poster loading with shimmer
//  • MediaHeader, MediaKindSwitcher, MediaControlsBar – header, Movies|TV pill,
//    search + sort + list/grid controls
//  • MediaEmptyState, MediaSkeletonGrid, badges
//

import SwiftUI
import UIKit

// MARK: - Style

enum MediaStyle {
    static var accent: Color { AccentThemeManager.shared.current.accent }
    static var soft: Color { AccentThemeManager.shared.current.soft }
    static var tile: Color { AccentThemeManager.shared.current.tile }
    static var gradient: [Color] { AccentThemeManager.shared.current.gradient }

    static let card = Color.white.opacity(0.06)
    static let stroke = Color.white.opacity(0.08)
}

// MARK: - Playback progress

/// Single source of truth for "how far along is this file".
///
/// • Progress is NOT stored here — VLCPlayerViewController already persists the
///   playhead (0…1) in UserDefaults under `vlc_pos_<file URL>`, so we read that key.
///   It is removed below 1% and above 99%, so "no value" means not started / finished.
/// • "Watched" marks and last-played times are ours, keyed by Documents-relative path.
@MainActor
final class PlaybackProgressStore: ObservableObject {
    static let shared = PlaybackProgressStore()

    /// Bumps on every change so views that read the store re-render.
    @Published private(set) var revision = 0

    private let watchedKey = "media.watched.v1"
    private let playedKey = "media.lastPlayed.v1"
    private var watched: Set<String>
    private var played: [String: Double]
    private var lastRecordFlush = Date.distantPast

    private init() {
        let d = UserDefaults.standard
        watched = Set(d.stringArray(forKey: watchedKey) ?? [])
        played = (d.dictionary(forKey: playedKey) as? [String: Double]) ?? [:]
    }

    private func id(_ url: URL) -> String {
        let rel = LibraryPaths.relativePath(for: url)
        return rel.isEmpty ? url.absoluteString : rel
    }

    // MARK: Read

    /// 0 when not started / finished, otherwise 0.01…0.99.
    func progress(for url: URL) -> Float {
        let p = UserDefaults.standard.float(forKey: "vlc_pos_\(url.absoluteString)")
        return (p > 0.01 && p < 0.99) ? p : 0
    }

    func isWatched(_ url: URL) -> Bool { watched.contains(id(url)) }

    /// Seconds since 1970 of the last time this file was played (0 = never).
    func lastPlayed(_ url: URL) -> Double { played[id(url)] ?? 0 }

    // MARK: Write

    /// Called on every playback tick. The in-memory time is always current, but the whole
    /// dictionary is only written to disk (and observers notified) every few seconds.
    func recordProgress(_ url: URL) {
        let now = Date()
        played[id(url)] = now.timeIntervalSince1970
        guard now.timeIntervalSince(lastRecordFlush) >= 8 else { return }
        lastRecordFlush = now
        UserDefaults.standard.set(played, forKey: playedKey)
        revision += 1
    }

    func markWatched(_ url: URL) {
        watched.insert(id(url))
        played[id(url)] = Date().timeIntervalSince1970
        UserDefaults.standard.removeObject(forKey: "vlc_pos_\(url.absoluteString)")
        persist()
    }

    /// Bulk mark (a whole season, or "everything up to here").
    func setWatched(_ urls: [URL], _ value: Bool) {
        for url in urls {
            if value {
                watched.insert(id(url))
                UserDefaults.standard.removeObject(forKey: "vlc_pos_\(url.absoluteString)")
            } else {
                watched.remove(id(url))
            }
        }
        persist()
    }

    func resetProgress(_ url: URL) {
        UserDefaults.standard.removeObject(forKey: "vlc_pos_\(url.absoluteString)")
        revision += 1
    }

    fileprivate func historySnapshot(positions: [String: Float]) -> [WatchHistoryRecord] {
        watched.union(played.keys).union(positions.keys)
            .filter { !$0.contains("://") }          // files outside Documents have no portable path
            .sorted()
            .map { WatchHistoryRecord(path: $0, watched: watched.contains($0),
                                      lastPlayed: played[$0] ?? 0, position: positions[$0]) }
    }

    fileprivate func applyHistory(_ records: [WatchHistoryRecord]) -> Int {
        let d = UserDefaults.standard
        var changed = 0
        for r in records where !r.path.isEmpty {
            let key = "vlc_pos_" + LibraryPaths.url(forRelative: r.path).absoluteString
            var touched = false
            if r.watched, !watched.contains(r.path) {
                watched.insert(r.path)
                d.removeObject(forKey: key)
                touched = true
            }
            if r.lastPlayed > (played[r.path] ?? 0) {
                played[r.path] = r.lastPlayed
                if !watched.contains(r.path), let p = r.position { d.set(p, forKey: key) }
                touched = true
            }
            if touched { changed += 1 }
        }
        if changed > 0 { persist() }
        return changed
    }

    private func persist() {
        let d = UserDefaults.standard
        d.set(Array(watched), forKey: watchedKey)
        d.set(played, forKey: playedKey)
        revision += 1
    }
}

// MARK: - Watch history sync (Drive)

/// One file's history, keyed by Documents-relative path so it survives container-path changes
/// and works across devices.
struct WatchHistoryRecord: Codable, Equatable {
    var path: String
    var watched: Bool
    var lastPlayed: Double      // seconds since 1970, 0 = never
    var position: Float?        // resume point 0.01…0.99, nil = none
}

struct WatchHistoryFile: Codable {
    var version = 1
    var exportedAt = Date().timeIntervalSince1970
    var records: [WatchHistoryRecord]
}

extension PlaybackProgressStore {
    /// Every watched mark, last-played time and resume point as JSON (Movies and TV together).
    func exportHistory() throws -> Data {
        var positions: [String: Float] = [:]
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() where key.hasPrefix("vlc_pos_") {
            guard let url = URL(string: String(key.dropFirst(8))),
                  let p = (value as? NSNumber)?.floatValue, p > 0.01, p < 0.99 else { continue }
            let rel = LibraryPaths.relativePath(for: url)
            if !rel.isEmpty { positions[rel] = p }
        }
        let records = historySnapshot(positions: positions)
        guard !records.isEmpty else { throw DriveSyncError.nothingToUpload("Watch History") }
        return try JSONEncoder().encode(WatchHistoryFile(records: records))
    }

    /// Merge, never replace: watched is a union, the newer last-played time wins, and its resume
    /// point is adopted only when the file isn't already watched. Returns how many files changed.
    @discardableResult
    func mergeHistory(_ data: Data) throws -> Int {
        let file = try JSONDecoder().decode(WatchHistoryFile.self, from: data)
        return applyHistory(file.records)
    }
}

// MARK: - Press feedback

struct MediaPressStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Shimmer

struct MediaShimmer: ViewModifier {
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, Color.white.opacity(0.14), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.6)
                        .offset(x: phase * geo.size.width * 1.6)
                }
                .allowsHitTesting(false)
            )
            .clipped()
            .onAppear {
                withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { phase = 1 }
            }
    }
}

extension View {
    func mediaShimmer() -> some View { modifier(MediaShimmer()) }
}

// MARK: - Posters

/// Loads a poster and fills whatever frame it is given (no intrinsic size).
struct PosterFill: View {
    let urlString: String?
    var symbol: String = "film.fill"
    var alignment: Alignment = .top

    @State private var image: UIImage?
    @State private var loading = false

    var body: some View {
        MediaStyle.tile
            .overlay(alignment: alignment) {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .allowsHitTesting(false)
                        .transition(.opacity)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(colors: MediaStyle.gradient, startPoint: .top, endPoint: .bottom)
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .overlay { if loading && image == nil { Color.clear.mediaShimmer() } }
            .clipped()
            .animation(.easeOut(duration: 0.25), value: image != nil)
            .task(id: urlString) {
                guard let urlString else { image = nil; loading = false; return }
                loading = true
                image = await PosterLoader.load(urlString)
                loading = false
            }
    }
}

/// 2:3 poster that takes the width it is offered (grid cells, cards).
struct MediaPoster: View {
    let urlString: String?
    let symbol: String
    var corner: CGFloat = 14

    var body: some View {
        PosterFill(urlString: urlString, symbol: symbol)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(MediaStyle.stroke, lineWidth: 0.5))
    }
}

/// Blurred, faded poster that sits behind a detail screen's header.
struct MediaBackdrop: View {
    let urlString: String?

    var body: some View {
        PosterFill(urlString: urlString, alignment: .center)
            .frame(height: 440)
            .scaleEffect(1.3)
            .blur(radius: 50)
            .opacity(urlString == nil ? 0 : 0.55)
            .mask(
                LinearGradient(colors: [.black, .black.opacity(0.6), .clear],
                               startPoint: .top, endPoint: .bottom)
            )
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
    }
}

// MARK: - Small pieces

struct MediaProgressBar: View {
    let value: Float
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.28))
                Capsule()
                    .fill(MediaStyle.accent)
                    .frame(width: geo.size.width * CGFloat(min(max(value, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

struct MediaRatingBadge: View {
    let text: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "star.fill").font(.system(size: 8, weight: .bold)).foregroundColor(.yellow)
            Text(text).font(.system(size: 11, weight: .bold, design: .rounded)).foregroundColor(.white)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.black.opacity(0.62)))
    }
}

struct MediaCountBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.system(size: 11, weight: .heavy, design: .rounded))
            .foregroundColor(.white)
            .frame(minWidth: 20, minHeight: 20)
            .padding(.horizontal, 3)
            .background(Capsule().fill(MediaStyle.accent))
    }
}

struct MediaWatchedBadge: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 9, weight: .heavy))
            .foregroundColor(.white)
            .frame(width: 20, height: 20)
            .background(Circle().fill(MediaStyle.accent))
    }
}

struct MediaSectionTitle: View {
    let text: String
    var trailing: String? = nil

    var body: some View {
        HStack {
            Text(text)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            Spacer()
            if let trailing {
                Text(trailing).font(.caption.weight(.medium)).foregroundColor(.white.opacity(0.45))
            }
        }
    }
}

struct MediaCircleButton: View {
    let symbol: String
    var filled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 38, height: 38)
                .background(Circle().fill(filled ? MediaStyle.accent : Color.white.opacity(0.12)))
        }
        .buttonStyle(MediaPressStyle(scale: 0.9))
    }
}

/// "⋯" menu that replaces the separate Refresh / API Key / Add buttons in the library headers.
struct MediaMoreMenu: View {
    var hasFolders: Bool
    var hasKey: Bool
    let onRefresh: () -> Void
    let onKey: () -> Void
    let onAdd: () -> Void

    var body: some View {
        Menu {
            if hasFolders {
                Button(action: onRefresh) { Label("Refresh", systemImage: "arrow.clockwise") }
            }
            Button(action: onKey) { Label("API Key", systemImage: hasKey ? "key.fill" : "key") }
            Button(action: onAdd) { Label("Add to Library", systemImage: "folder.badge.plus") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.white.opacity(0.12)))
        }
    }
}

// MARK: - Header

struct MediaHeader<Actions: View>: View {
    let eyebrow: String
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                AppHeaderTheme.eyebrowText(eyebrow)
                Text(title)
                    .font(AppHeaderTheme.largeTitleFont)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption.weight(.medium))
                        .foregroundColor(.white.opacity(0.5))
                        .padding(.top, 2)
                        .contentTransition(.numericText())
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 10) { actions }
                .padding(.top, 6)
        }
    }
}

// MARK: - Movies | TV Shows pill

/// Writes the same `library.selectedKind` key the Watch tab's long-press menu uses.
struct MediaKindSwitcher: View {
    @AppStorage("library.selectedKind") private var kindRaw = MediaKind.movie.rawValue
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 4) {
            ForEach(MediaKind.allCases) { kind in
                let on = kindRaw == kind.rawValue
                Button {
                    guard !on else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { kindRaw = kind.rawValue }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: kind.symbol).font(.system(size: 12, weight: .semibold))
                        Text(kind.title).font(.system(size: 14, weight: .semibold, design: .rounded))
                    }
                    .foregroundColor(on ? .white : .white.opacity(0.55))
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background {
                        if on {
                            Capsule().fill(MediaStyle.accent).matchedGeometryEffect(id: "pill", in: pill)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }
}

// MARK: - Search / sort / layout

enum MediaLayout: String {
    case list, grid
}

enum MediaSort: String, CaseIterable, Identifiable {
    case title, year, rating, recent
    var id: String { rawValue }

    var label: String {
        switch self {
        case .title: return "Title"
        case .year: return "Year"
        case .rating: return "Rating"
        case .recent: return "Recently Watched"
        }
    }

    var symbol: String {
        switch self {
        case .title: return "textformat"
        case .year: return "calendar"
        case .rating: return "star"
        case .recent: return "clock"
        }
    }
}

struct MediaControlsBar: View {
    @Binding var query: String
    let placeholder: String

    @AppStorage("library.layout") private var layoutRaw = MediaLayout.grid.rawValue
    @AppStorage private var sortRaw: String
    @FocusState private var focused: Bool

    init(query: Binding<String>, sortKey: String, placeholder: String) {
        _query = query
        self.placeholder = placeholder
        _sortRaw = AppStorage(wrappedValue: MediaSort.title.rawValue, sortKey)
    }

    private var layout: MediaLayout { MediaLayout(rawValue: layoutRaw) ?? .grid }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(focused ? MediaStyle.accent : .white.opacity(0.45))
                TextField("", text: $query,
                          prompt: Text(placeholder).foregroundColor(.white.opacity(0.4)))
                    .font(.system(size: 15))
                    .foregroundColor(.white)
                    .focused($focused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().strokeBorder(focused ? MediaStyle.accent.opacity(0.8) : .clear, lineWidth: 1))
            .animation(.easeOut(duration: 0.18), value: focused)

            Menu {
                Picker("Sort", selection: $sortRaw) {
                    ForEach(MediaSort.allCases) { sort in
                        Label(sort.label, systemImage: sort.symbol).tag(sort.rawValue)
                    }
                }
            } label: {
                circleLabel("arrow.up.arrow.down")
            }

            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                    layoutRaw = (layout == .grid ? MediaLayout.list : .grid).rawValue
                }
            } label: {
                circleLabel(layout == .grid ? "list.bullet" : "square.grid.2x2.fill")
            }
            .buttonStyle(MediaPressStyle(scale: 0.9))
        }
    }

    private func circleLabel(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 40, height: 40)
            .background(Circle().fill(Color.white.opacity(0.08)))
    }
}

// MARK: - Empty / skeleton

struct MediaEmptyState: View {
    let symbol: String
    let text: String
    var button: String? = nil
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(MediaStyle.tile)
                .frame(width: 64, height: 64)
                .overlay(
                    Image(systemName: symbol)
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(colors: MediaStyle.gradient, startPoint: .top, endPoint: .bottom)
                        )
                )
            Text(text)
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.5))
                .multilineTextAlignment(.center)
            if let button {
                Button(action: action) {
                    Text(button)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(MediaStyle.accent))
                }
                .buttonStyle(MediaPressStyle(scale: 0.94))
            }
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity)
    }
}

/// Shimmering placeholder grid shown while a library is being scanned.
struct MediaSkeletonGrid: View {
    var count = 9

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                        .aspectRatio(2.0 / 3.0, contentMode: .fit)
                        .mediaShimmer()
                    RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.07)).frame(height: 10)
                    RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.05)).frame(width: 40, height: 8)
                }
            }
        }
    }
}
