//
//  MusicHome.swift
//  Grim
//
//  Music tab redesign — shared pieces used by MusicView (cinematic home), the album /
//  artist page, the playlist page, the mini player and Now Playing.
//
//  - MusicHistoryStore      recently played + play counts + Loved songs (persisted, stable keys)
//  - MusicLibrarySnapshot   albums / artists / daily-mix order, rebuilt when the library changes
//  - Glass components       backdrop, glass icon, chips, section header, Play capsule, cards
//  - MusicCollectionPage    album / artist page (inline, slides inside MusicView)
//  - MusicQueueSheet        Up Next
//  - MusicAirPlayButton     AVRoutePickerView
//

import SwiftUI
import UIKit
import Combine
import AVKit
import CryptoKit

// MARK: - History + Loved

@MainActor
final class MusicHistoryStore: ObservableObject {
    static let shared = MusicHistoryStore()

    struct Entry: Codable, Hashable {
        var key: String     // MusicTrack.playlistKey
        var title: String   // fallback match
        var date: Date
    }

    @Published private(set) var recent: [Entry] = []
    @Published private(set) var playCounts: [String: Int] = [:]
    @Published private(set) var loved: [MusicPlaylist.Entry] = []
    private(set) var lovedKeys: Set<String> = []

    private let recentKey = "music.history.recent.v1"
    private let countsKey = "music.history.counts.v1"
    private let lovedKey = "music.loved.v1"
    private let maxRecent = 40

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: recentKey),
           let v = try? JSONDecoder().decode([Entry].self, from: data) { recent = v }
        if let data = d.data(forKey: countsKey),
           let v = try? JSONDecoder().decode([String: Int].self, from: data) { playCounts = v }
        if let data = d.data(forKey: lovedKey),
           let v = try? JSONDecoder().decode([MusicPlaylist.Entry].self, from: data) { loved = v }
        lovedKeys = Set(loved.map(\.key))
    }

    /// Called by MusicPlayerEngine every time a song starts.
    func record(_ track: MusicTrack) {
        let k = track.playlistKey
        recent.removeAll { $0.key == k }
        recent.insert(Entry(key: k, title: track.title, date: Date()), at: 0)
        if recent.count > maxRecent { recent.removeLast(recent.count - maxRecent) }
        playCounts[k, default: 0] += 1
        if playCounts.count > 3000 {
            let keep = playCounts.sorted { $0.value > $1.value }.prefix(2000)
            playCounts = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        saveRecent()
        saveCounts()
    }

    func isLoved(_ track: MusicTrack) -> Bool { lovedKeys.contains(track.playlistKey) }
    func isLoved(key: String) -> Bool { lovedKeys.contains(key) }

    func toggleLove(_ track: MusicTrack) {
        let k = track.playlistKey
        if lovedKeys.contains(k) {
            loved.removeAll { $0.key == k }
        } else {
            loved.insert(MusicPlaylist.Entry(key: k, title: track.title), at: 0)
        }
        lovedKeys = Set(loved.map(\.key))
        if let data = try? JSONEncoder().encode(loved) { UserDefaults.standard.set(data, forKey: lovedKey) }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func clearHistory() {
        recent = []
        playCounts = [:]
        saveRecent()
        saveCounts()
    }

    private func saveRecent() {
        if let data = try? JSONEncoder().encode(recent) { UserDefaults.standard.set(data, forKey: recentKey) }
    }

    private func saveCounts() {
        if let data = try? JSONEncoder().encode(playCounts) { UserDefaults.standard.set(data, forKey: countsKey) }
    }
}

// MARK: - Library snapshot (albums / artists / keys)

/// Resolves stored keys (history, Loved) back to tracks. Built once per library change,
/// because `playlistKey` touches the file system.
struct MusicTrackIndex {
    private var byKey: [String: MusicTrack] = [:]
    private var byTitle: [String: MusicTrack] = [:]
    private var keys: [URL: String] = [:]

    init() {}

    init(_ all: [MusicTrack]) {
        for t in all {
            let k = t.playlistKey
            keys[t.url] = k
            if byKey[k] == nil { byKey[k] = t }
            let title = t.title.lowercased()
            if byTitle[title] == nil { byTitle[title] = t }
            let file = t.url.deletingPathExtension().lastPathComponent.lowercased()
            if byTitle[file] == nil { byTitle[file] = t }
        }
    }

    var isEmpty: Bool { keys.isEmpty }

    func key(for t: MusicTrack) -> String { keys[t.url] ?? t.playlistKey }

    func resolve(key: String, title: String) -> MusicTrack? {
        if let t = byKey[key] { return t }
        return title.isEmpty ? nil : byTitle[title.lowercased()]
    }
}

struct MusicCollectionRef: Hashable {
    enum Kind: Hashable { case album, artist }
    let kind: Kind
    let name: String
}

struct MusicCollectionGroup: Identifiable {
    let ref: MusicCollectionRef
    let tracks: [MusicTrack]
    let keys: [String]          // aligned with `tracks`
    let subtitle: String
    let isCloudOnly: Bool
    /// Album: its most common real artist (nil for untagged / Drive folders). Artist: the name itself.
    let primaryArtist: String?

    var id: MusicCollectionRef { ref }
    var name: String { ref.name }
    /// Local covers load faster than Drive ones, so prefer a local track.
    var artworkURL: URL? { (tracks.first { !$0.isCloud } ?? tracks.first)?.url }
}

struct MusicLibrarySnapshot {
    private(set) var index = MusicTrackIndex()
    private(set) var albums: [MusicCollectionGroup] = []
    private(set) var artists: [MusicCollectionGroup] = []
    /// Whole library in today's order (stable for the day) — fills the Daily Mix.
    private(set) var dailyOrder: [MusicTrack] = []
    private var albumByName: [String: Int] = [:]
    private var artistByName: [String: Int] = [:]

    init() {}

    init(_ all: [MusicTrack]) {
        let index = MusicTrackIndex(all)
        self.index = index

        var albumBuckets: [String: [MusicTrack]] = [:]
        var albumNames: [String: String] = [:]
        var artistBuckets: [String: [MusicTrack]] = [:]
        var artistNames: [String: String] = [:]

        for t in all {
            let album = t.album.trimmingCharacters(in: .whitespacesAndNewlines)
            if !album.isEmpty {
                let k = album.lowercased()
                albumBuckets[k, default: []].append(t)
                if albumNames[k] == nil { albumNames[k] = album }
            }
            let artist = t.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.isRealArtist(artist, t) {
                let k = artist.lowercased()
                artistBuckets[k, default: []].append(t)
                if artistNames[k] == nil { artistNames[k] = artist }
            }
        }

        let byTitle: (MusicTrack, MusicTrack) -> Bool = {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }

        albums = albumBuckets.map { entry -> MusicCollectionGroup in
            let k = entry.key
            let sorted = entry.value.sorted(by: byTitle)
            let names = sorted.map { $0.artist.trimmingCharacters(in: .whitespacesAndNewlines) }
                .enumerated().filter { Self.isRealArtist($0.element, sorted[$0.offset]) }.map(\.element)
            let cloudOnly = sorted.allSatisfy(\.isCloud)
            let main = Self.mostCommon(names)
            let sub = main ?? (cloudOnly ? "Google Drive" : "Unknown Artist")
            return MusicCollectionGroup(ref: MusicCollectionRef(kind: .album, name: albumNames[k] ?? k),
                                        tracks: sorted, keys: sorted.map { index.key(for: $0) },
                                        subtitle: sub, isCloudOnly: cloudOnly, primaryArtist: main)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        artists = artistBuckets.map { entry -> MusicCollectionGroup in
            let k = entry.key
            let sorted = entry.value.sorted(by: byTitle)
            let albumCount = Set(sorted.map { $0.album.lowercased() }.filter { !$0.isEmpty }).count
            let songs = "\(sorted.count) song\(sorted.count == 1 ? "" : "s")"
            let sub = albumCount > 1 ? "\(albumCount) albums · \(songs)" : songs
            let name = artistNames[k] ?? k
            return MusicCollectionGroup(ref: MusicCollectionRef(kind: .artist, name: name),
                                        tracks: sorted, keys: sorted.map { index.key(for: $0) },
                                        subtitle: sub, isCloudOnly: sorted.allSatisfy(\.isCloud),
                                        primaryArtist: name)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        for (i, g) in albums.enumerated() { albumByName[g.name.lowercased()] = i }
        for (i, g) in artists.enumerated() { artistByName[g.name.lowercased()] = i }

        let day = Self.dayStamp
        dailyOrder = all.map { ($0, Self.stableHash(index.key(for: $0) + day)) }
            .sorted { $0.1 < $1.1 }
            .map { $0.0 }
    }

    var isEmpty: Bool { index.isEmpty }

    func group(for ref: MusicCollectionRef) -> MusicCollectionGroup? {
        switch ref.kind {
        case .album:  return albumByName[ref.name.lowercased()].map { albums[$0] }
        case .artist: return artistByName[ref.name.lowercased()].map { artists[$0] }
        }
    }

    /// Most played + Loved, topped up with today's picks; order shuffled per day.
    @MainActor
    func dailyMix(_ history: MusicHistoryStore, size: Int = 25) -> [MusicTrack] {
        var out: [MusicTrack] = []
        var seen = Set<URL>()
        func add(_ t: MusicTrack?) {
            guard let t, out.count < size, seen.insert(t.url).inserted else { return }
            out.append(t)
        }
        let titles = Dictionary(history.recent.map { ($0.key, $0.title) }, uniquingKeysWith: { a, _ in a })
        for (k, _) in history.playCounts.sorted(by: { $0.value > $1.value }).prefix(12) {
            add(index.resolve(key: k, title: titles[k] ?? ""))
        }
        for e in history.loved.prefix(8) { add(index.resolve(key: e.key, title: e.title)) }
        for t in dailyOrder where out.count < size { add(t) }
        let day = Self.dayStamp
        return out.sorted { Self.stableHash(index.key(for: $0) + day) < Self.stableHash(index.key(for: $1) + day) }
    }

    // MARK: Helpers

    /// Drive tracks without tags carry the placeholder artist "Google Drive".
    private static func isRealArtist(_ name: String, _ t: MusicTrack) -> Bool {
        !name.isEmpty && !(t.isCloud && name == "Google Drive")
    }

    private static func mostCommon(_ names: [String]) -> String? {
        var counts: [String: Int] = [:]
        for n in names { counts[n, default: 0] += 1 }
        return counts.max { $0.value < $1.value }?.key
    }

    private static var dayStamp: String { String(Int(Date().timeIntervalSince1970 / 86_400)) }

    /// FNV-1a — stable across launches (Swift's `hashValue` is not).
    static func stableHash(_ s: String) -> UInt64 {
        var h: UInt64 = 14_695_981_039_346_656_037
        for b in s.utf8 { h ^= UInt64(b); h &*= 1_099_511_628_211 }
        return h
    }
}

// MARK: - Backdrop

/// Large artwork behind a header: cover edge to edge, darkened toward the leading edge
/// for the title, faded out at the bottom into the page background. Crossfades on change.
struct MusicHeroBackdrop: View {
    let url: URL?
    var blur: CGFloat = 0
    /// Album / artist page: use its poster (artist photo / album cover) instead of `url`.
    var poster: MusicCollectionGroup? = nil
    /// 0…1 — where the bottom fade starts. 1 = no fade.
    var fadeStart: CGFloat = 0.55

    private var loadKey: String {
        (url?.absoluteString ?? "") + "|" + (poster.map { "\($0.ref.kind)|\($0.name)" } ?? "")
    }

    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .overlay {
                ZStack {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: blur, opaque: true)
                            .id(ObjectIdentifier(image))
                            .transition(.opacity)
                    } else {
                        placeholder.transition(.opacity)
                    }
                }
            }
            .overlay {
                LinearGradient(colors: [Color.black.opacity(0.6), Color.black.opacity(0.05)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .overlay {
                LinearGradient(colors: [Color.black.opacity(0.35), .clear, Color.black.opacity(0.55)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay {
                LinearGradient(colors: [LibraryTheme.accent.opacity(0.18), .clear],
                               startPoint: .bottomLeading, endPoint: .topTrailing)
            }
            .clipped()
            .mask {
                LinearGradient(stops: fadeStops, startPoint: .top, endPoint: .bottom)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: loadKey) {
                let img: UIImage?
                if let poster {
                    img = await MusicPosters.image(for: poster)
                } else if let url {
                    img = await MusicArtworkStore.shared.image(for: url)
                } else {
                    img = nil
                }
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.6)) { image = img }
            }
    }

    private var fadeStops: [Gradient.Stop] {
        if fadeStart >= 1 {
            return [Gradient.Stop(color: .black, location: 0), Gradient.Stop(color: .black, location: 1)]
        }
        return [Gradient.Stop(color: .black, location: 0),
                Gradient.Stop(color: .black, location: fadeStart),
                Gradient.Stop(color: .clear, location: 1)]
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [LibraryTheme.accent.opacity(0.5), LibraryTheme.accent.opacity(0.06)],
                           startPoint: .topTrailing, endPoint: .bottomLeading)
            Image(systemName: "music.note")
                .font(.system(size: 170, weight: .ultraLight))
                .foregroundColor(.white.opacity(0.07))
                .rotationEffect(.degrees(-12))
                .offset(x: 90, y: -10)
        }
    }
}

// MARK: - Glass building blocks

extension View {
    /// Floating translucent surface (buttons, chips, mini player).
    func musicGlass(corner: CGFloat, strokeOpacity: Double = 0.1) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        return background {
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(Color.black.opacity(0.32)))
        }
        .overlay(shape.strokeBorder(Color.white.opacity(strokeOpacity), lineWidth: 1))
    }

    /// Solid dark card for repeated rows (cheaper than a material in long lists).
    func musicCard(corner: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        return background(shape.fill(Color.white.opacity(0.05)))
            .overlay(shape.strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
    }
}

/// Round glass icon button label.
struct MusicGlassIcon: View {
    let symbol: String
    var size: CGFloat = 40
    var tint: Color = .white

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.38, weight: .semibold))
            .foregroundColor(tint)
            .frame(width: size, height: size)
            .background {
                Circle().fill(.ultraThinMaterial)
                    .overlay(Circle().fill(Color.black.opacity(0.32)))
            }
            .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            .contentShape(Circle())
    }
}

/// Rounded-square glass icon label (Shuffle / Add next to the Play capsule).
struct MusicGlassSquare: View {
    let symbol: String
    var width: CGFloat = 58
    var height: CGFloat = 50
    var active = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundColor(active ? LibraryTheme.accent : .white)
            .frame(width: width, height: height)
            .musicGlass(corner: 16, strokeOpacity: 0.12)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// White "▶ Play" button.
struct MusicPlayCapsule: View {
    var title: String = "Play"
    var symbol: String = "play.fill"
    var height: CGFloat = 50
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 15, weight: .bold))
                Text(title).font(.system(size: 17, weight: .semibold))
            }
            .lineLimit(1)
            .foregroundColor(.black)
            .padding(.horizontal, 28)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white))
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(MusicPressStyle())
    }
}

/// Segment chip: white when selected, glass otherwise.
struct MusicHomeChip: View {
    let title: String
    let symbol: String
    let selected: Bool
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 5 : 7) {
                Image(systemName: symbol).font(.system(size: compact ? 11 : 13, weight: .bold))
                Text(title).font(.system(size: compact ? 13 : 15, weight: .semibold))
            }
            .lineLimit(1)
            .foregroundColor(selected ? .black : .white.opacity(0.9))
            .padding(.horizontal, compact ? 12 : 16)
            .frame(height: compact ? 32 : 40)
            .background {
                if selected {
                    Capsule().fill(Color.white)
                } else {
                    Capsule().fill(.ultraThinMaterial).overlay(Capsule().fill(Color.black.opacity(0.32)))
                }
            }
            .overlay(Capsule().strokeBorder(Color.white.opacity(selected ? 0 : 0.1), lineWidth: 1))
            .contentShape(Capsule())
            .animation(.snappy(duration: 0.2), value: selected)
        }
        .buttonStyle(MusicPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// "Recently Played            See All ›"
struct MusicHomeSectionHeader: View {
    let title: String
    var detail: String? = nil
    var actionTitle: String? = "See All"
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            if let detail {
                Text(detail)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(LibraryTheme.secondary)
            }
            Spacer(minLength: 0)
            if let action, let actionTitle {
                Button(action: action) {
                    HStack(spacing: 3) {
                        Text(actionTitle)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white.opacity(0.6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// "♫ 14 Songs" pill.
struct MusicInfoChip: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
            Text(text).font(.system(size: 14, weight: .medium))
        }
        .lineLimit(1)
        .foregroundColor(.white.opacity(0.82))
        .padding(.horizontal, 14)
        .frame(height: 38)
        .musicGlass(corner: 14)
    }
}

// MARK: - Cards

/// Recently Played card: big cover with a glass play disc.
struct MusicRecentCard: View {
    let track: MusicTrack
    var side: CGFloat = 150
    let isCurrent: Bool
    let isPlaying: Bool
    let onPlay: () -> Void

    var body: some View {
        Button(action: onPlay) {
            VStack(alignment: .leading, spacing: 8) {
                MusicArtworkView(url: track.url, side: side, corner: 18, iconSize: side * 0.22)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: isCurrent && isPlaying ? "waveform" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .symbolEffect(.variableColor.iterative, isActive: isCurrent && isPlaying)
                            .frame(width: 36, height: 36)
                            .background {
                                Circle().fill(.ultraThinMaterial)
                                    .overlay(Circle().fill(Color.black.opacity(0.35)))
                            }
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                            .padding(10)
                    }
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 6)

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(isCurrent ? LibraryTheme.accentSoft : .white)
                        .lineLimit(1)
                    Text(track.artist.isEmpty ? (track.album.isEmpty ? "Unknown Artist" : track.album) : track.artist)
                        .font(.system(size: 13))
                        .foregroundColor(LibraryTheme.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: side, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MusicPressStyle())
    }
}

struct MusicAlbumCard: View {
    let group: MusicCollectionGroup
    var side: CGFloat = 150
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                MusicPosterView(group: group, side: side, corner: 18)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1))
                    .overlay(alignment: .topTrailing) {
                        if group.isCloudOnly {
                            Image(systemName: "icloud.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 24, height: 24)
                                .background(Circle().fill(Color.black.opacity(0.55)))
                                .padding(8)
                        }
                    }
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 6)

                VStack(alignment: .leading, spacing: 2) {
                    Text(group.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(group.subtitle)
                        .font(.system(size: 13))
                        .foregroundColor(LibraryTheme.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: side, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MusicPressStyle())
    }
}

struct MusicArtistBubble: View {
    let group: MusicCollectionGroup
    var side: CGFloat = 104
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                MusicPosterView(group: group, side: side, corner: side / 2)
                    .overlay(Circle().stroke(Color.white.opacity(0.1), lineWidth: 1))
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 6)
                VStack(spacing: 2) {
                    Text(group.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                    Text("\(group.tracks.count) song\(group.tracks.count == 1 ? "" : "s")")
                        .font(.system(size: 12))
                        .foregroundColor(LibraryTheme.secondary)
                }
                .lineLimit(1)
            }
            .frame(width: side + 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(MusicPressStyle())
    }
}

/// "Your Daily Mix" banner: cinematic cover, stacked thumbnails, Play + Shuffle.
struct MusicDailyMixCard: View {
    let tracks: [MusicTrack]
    let personalized: Bool
    let onPlay: () -> Void
    let onShuffle: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundColor(LibraryTheme.accent)
                Text(personalized ? "MADE FOR YOU" : "TODAY'S PICKS")
                    .tracking(1.1)
                    .foregroundColor(.white.opacity(0.75))
            }
            .font(.system(size: 11, weight: .bold))

            Text("Your Daily Mix")
                .font(.system(size: 25, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Text(personalized ? "The songs you play most, plus a few you haven't heard in a while."
                              : "A fresh mix from your library, new every day.")
                .font(.system(size: 13))
                .foregroundColor(.white.opacity(0.7))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                MusicPlayCapsule(height: 42, action: onPlay)
                Button(action: onShuffle) { MusicGlassIcon(symbol: "shuffle", size: 42) }
                    .buttonStyle(MusicPressStyle())
                    .accessibilityLabel("Shuffle Daily Mix")
            }
            .padding(.top, 4)
        }
        .padding(.trailing, 104)
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .leading)
        .background { MusicHeroBackdrop(url: tracks.first?.url, blur: 6, fadeStart: 1) }
        .overlay(alignment: .trailing) {
            ZStack {
                ForEach(Array(tracks.dropFirst().prefix(3).enumerated()), id: \.element.id) { i, t in
                    MusicArtworkView(url: t.url, side: 70, corner: 14)
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.white.opacity(0.18), lineWidth: 1))
                        .shadow(color: .black.opacity(0.5), radius: 8, y: 4)
                        .rotationEffect(.degrees(Double(i - 1) * 9))
                        .offset(x: CGFloat(i - 1) * 14, y: CGFloat(i - 1) * -26)
                }
            }
            .frame(width: 110)
            .padding(.trailing, 14)
            .allowsHitTesting(false)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
    }
}

/// Browse grid tile (source / filter shortcut).
struct MusicBrowseTile: View {
    let title: String
    let detail: String
    let symbol: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(tint)
                    .frame(width: 42, height: 42)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.16)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundColor(LibraryTheme.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 62)
            .musicCard(corner: 18)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(MusicPressStyle())
    }
}

// MARK: - Album / Artist page

struct MusicCollectionPage: View {
    let group: MusicCollectionGroup
    let onBack: () -> Void
    let onAddToPlaylist: (MusicTrack) -> Void
    var onEditTags: ((MusicTrack) -> Void)? = nil

    @ObservedObject private var player = MusicPlayerEngine.shared
    @ObservedObject private var history = MusicHistoryStore.shared
    @ObservedObject private var downloader = DriveMusicDownloader.shared

    private var isArtist: Bool { group.ref.kind == .artist }

    /// Albums keep title order; artists show their most played first ("Top Tracks").
    private var tracks: [MusicTrack] {
        guard isArtist else { return group.tracks }
        let counts = history.playCounts
        return zip(group.tracks, group.keys).enumerated()
            .sorted { a, b in
                let ca = counts[a.element.1, default: 0], cb = counts[b.element.1, default: 0]
                return ca != cb ? ca > cb : a.offset < b.offset
            }
            .map { $0.element.0 }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let top = geo.safeAreaInsets.top
            let list = tracks
            ZStack(alignment: .top) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        hero(list, width: w, topInset: top)
                        trackList(list)
                            .padding(.top, 26)
                            .padding(.bottom, 24)
                    }
                }
                .scrollIndicators(.hidden)
                .ignoresSafeArea(edges: .top)

                // No floating buttons: clean artwork. Back = swipe from the left edge.
            }
        }
        .libraryBackground()
    }

    // MARK: Pieces

    private func hero(_ list: [MusicTrack], width: CGFloat, topInset: CGFloat) -> some View {
        let coverSide = min(width * 0.32, 132)
        return VStack(alignment: .leading, spacing: 18) {
            Color.clear.frame(height: topInset + max(width * 0.58, 190))

            HStack(alignment: .bottom, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(isArtist ? "ARTIST" : "ALBUM")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.2)
                        .foregroundColor(LibraryTheme.accentSoft)
                    Text(group.name)
                        .font(.system(size: 36, weight: .heavy, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                    Text(group.subtitle)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(.white.opacity(0.7))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                cover(coverSide)
            }

            HStack(spacing: 12) {
                MusicPlayCapsule { play(list.first, in: list) }
                    .contextMenu {   // long-press Play: queue the whole album / artist
                        Button { playNextAll(list) } label: { Label("Play Next", systemImage: "text.insert") }
                        Button { queueAll(list) } label: { Label("Add to Queue", systemImage: "text.append") }
                    }
                Button { player.playShuffled(list) } label: { MusicGlassSquare(symbol: "shuffle") }
                    .buttonStyle(MusicPressStyle())
                    .accessibilityLabel("Shuffle")
                Spacer(minLength: 0)
            }
            .disabled(list.isEmpty)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) { chips(list) }
            }
            .scrollClipDisabled()
        }
        .padding(.horizontal, 20)
        .background { MusicHeroBackdrop(url: group.artworkURL, fadeStart: 0.45) }
    }

    private func cover(_ side: CGFloat) -> some View {
        let corner: CGFloat = isArtist ? side / 2 : 20
        return MusicPosterView(group: group, side: side, corner: corner)
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.6), radius: 18, y: 10)
    }

    @ViewBuilder
    private func chips(_ list: [MusicTrack]) -> some View {
        MusicInfoChip(symbol: "music.note", text: "\(list.count) Song\(list.count == 1 ? "" : "s")")
        let seconds = list.reduce(0) { $0 + $1.duration }
        if seconds >= 60 { MusicInfoChip(symbol: "clock", text: Self.durationText(seconds)) }
        let cloud = list.filter(\.isCloud).count
        if cloud == list.count, cloud > 0 {
            MusicInfoChip(symbol: "icloud.fill", text: "Google Drive")
        } else if cloud == 0 {
            MusicInfoChip(symbol: "iphone", text: "On iPhone")
        } else {
            MusicInfoChip(symbol: "square.stack.3d.up.fill", text: "iPhone + Drive")
        }
        let lovedCount = zip(group.tracks, group.keys).filter { history.isLoved(key: $0.1) }.count
        if lovedCount > 0 { MusicInfoChip(symbol: "heart.fill", text: "\(lovedCount) Loved") }
    }

    private func trackList(_ list: [MusicTrack]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(isArtist ? "Top Tracks" : "Songs")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 20)

            LazyVStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                    trackRow(t, in: list)
                    if i < list.count - 1 {
                        Rectangle().fill(Color.white.opacity(0.07))
                            .frame(height: 0.5)
                            .padding(.leading, 88)
                            .padding(.trailing, 20)
                    }
                }
            }
        }
    }

    private func trackRow(_ t: MusicTrack, in list: [MusicTrack]) -> some View {
        let isCurrent = player.current?.id == t.id
        let loved = history.isLoved(t)
        return HStack(spacing: 8) {
            Button { play(t, in: list) } label: {
                HStack(spacing: 14) {
                    MusicArtworkView(url: t.url, side: 54, corner: 12)
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.white.opacity(0.06), lineWidth: 1))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.title)
                            .font(.system(size: 16, weight: .semibold))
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
                            Text(rowSubtitle(t))
                                .font(.system(size: 13))
                                .foregroundColor(LibraryTheme.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if isCurrent { MusicEqualizerBars(playing: player.isPlaying) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu { trackMenu(t) } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white.opacity(0.7))
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Song options")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(isCurrent ? LibraryTheme.accent.opacity(0.1) : Color.clear)
        .contextMenu { trackMenu(t) }
    }

    @ViewBuilder
    private func trackMenu(_ t: MusicTrack) -> some View {
        Button { player.playNext(t) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { player.addToQueue(t) } label: { Label("Add to Queue", systemImage: "text.append") }
        Button { onAddToPlaylist(t) } label: { Label("Add to Playlist", systemImage: "music.note.list") }
        let loved = history.isLoved(t)
        Button { history.toggleLove(t) } label: {
            Label(loved ? "Remove from Loved" : "Love", systemImage: loved ? "heart.slash" : "heart")
        }
        Divider()
        if t.isCloud {
            Button { downloader.download(t) } label: { Label("Download to Library", systemImage: "arrow.down.circle") }
        } else {
            if let onEditTags {
                Button { onEditTags(t) } label: { Label("Edit Tags", systemImage: "tag") }
            }
            ShareLink(item: t.url)
        }
    }

    private func rowSubtitle(_ t: MusicTrack) -> String {
        var parts: [String] = []
        if isArtist {
            if !t.album.isEmpty { parts.append(t.album) }
        } else {
            parts.append(t.artist.isEmpty || (t.isCloud && t.artist == "Google Drive") ? group.subtitle : t.artist)
        }
        if t.duration > 0 { parts.append(musicTime(t.duration)) }
        return parts.isEmpty ? "Unknown Artist" : parts.joined(separator: " · ")
    }

    // MARK: Actions

    private func play(_ t: MusicTrack?, in list: [MusicTrack]) {
        guard let t else { return }
        player.setShuffle(false)
        player.play(t, in: list)
    }

    private func playNextAll(_ list: [MusicTrack]) {
        guard player.current != nil else { play(list.first, in: list); return }
        for t in list.reversed() { player.playNext(t) }
    }

    private func queueAll(_ list: [MusicTrack]) {
        guard player.current != nil else { play(list.first, in: list); return }
        for t in list { player.addToQueue(t) }
    }

    static func durationText(_ seconds: Double) -> String {
        let m = Int((seconds / 60).rounded())
        return m >= 60 ? "\(m / 60) hr \(m % 60) min" : "\(m) min"
    }
}

// MARK: - Up Next

struct MusicQueueSheet: View {
    @ObservedObject private var player = MusicPlayerEngine.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let start = player.currentIndex
        let upcoming = Array(player.queue.enumerated()).filter { $0.offset > start }

        NavigationStack {
            List {
                LibraryHeader(eyebrow: player.shuffle ? "Now Playing · Shuffle" : "Now Playing", title: "Up Next")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

                if let c = player.current {
                    row(c, current: true)
                        .listRowBackground(LibraryRowBackground())
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                }

                if upcoming.isEmpty {
                    Text("Nothing queued. Swipe a song and choose Play Next or Queue.")
                        .font(.subheadline)
                        .foregroundColor(LibraryTheme.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 20)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                ForEach(upcoming, id: \.offset) { item in
                    Button { player.jump(toQueueIndex: item.offset) } label: { row(item.element, current: false) }
                        .buttonStyle(.plain)
                        .listRowBackground(LibraryRowBackground())
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .libraryBackground()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundColor(LibraryTheme.accent)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }

    private func row(_ t: MusicTrack, current: Bool) -> some View {
        HStack(spacing: 14) {
            MusicArtworkView(url: t.url, side: 46, corner: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(current ? LibraryTheme.accentSoft : .white)
                    .lineLimit(1)
                Text(t.artist.isEmpty ? "Unknown Artist" : t.artist)
                    .font(.system(size: 13))
                    .foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if current { MusicEqualizerBars(playing: player.isPlaying) }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - AirPlay

struct MusicAirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = UIColor.white.withAlphaComponent(0.85)
        v.activeTintColor = UIColor(LibraryTheme.accent)
        v.prioritizesVideoDevices = false
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Artist photos + album covers

/// Album: the cover embedded in its songs first (always right); online only when no song has one,
/// and only with a real artist tag. Artist: a photo from the internet, else one of their covers.
/// Online lookups need an exact name match, so a wrong picture is far less likely than none.
enum MusicPosters {
    static var onlineEnabled: Bool { UserDefaults.standard.object(forKey: "music.onlinePosters") as? Bool ?? true }

    static func image(for g: MusicCollectionGroup) async -> UIImage? {
        switch g.ref.kind {
        case .album:
            if let img = await embedded(g) { return img }
            guard onlineEnabled, let artist = g.primaryArtist else { return nil }
            return await MusicPosterStore.shared.album(g.name, artist: artist)
        case .artist:
            if onlineEnabled, let img = await MusicPosterStore.shared.artist(g.name) { return img }
            return await embedded(g)
        }
    }

    /// A few local covers first (no network), then one Drive cover.
    private static func embedded(_ g: MusicCollectionGroup) async -> UIImage? {
        for t in g.tracks.filter({ !$0.isCloud }).prefix(3) {
            if let img = await MusicArtworkStore.shared.image(for: t.url) { return img }
        }
        if let t = g.tracks.first(where: \.isCloud) { return await MusicArtworkStore.shared.image(for: t.url) }
        return nil
    }
}

/// Square (album) or round (artist) poster with a crossfade; icon tile while loading / when none.
struct MusicPosterView: View {
    let group: MusicCollectionGroup
    let side: CGFloat
    var corner: CGFloat = 18

    @AppStorage("music.onlinePosters") private var online = true
    @State private var image: UIImage?
    @State private var loaded = false

    var body: some View {
        Color.clear
            .frame(width: side, height: side)
            .overlay {
                ZStack {
                    LibraryTheme.tile
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .transition(.opacity)
                    } else {
                        Image(systemName: group.ref.kind == .artist ? "person.fill" : "square.stack.fill")
                            .font(.system(size: side * 0.28, weight: .medium))
                            .foregroundColor(LibraryTheme.accentSoft.opacity(loaded ? 0.9 : 0.4))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .task(id: "\(group.ref.kind)|\(group.name)|\(online)") {
                let img = await MusicPosters.image(for: group)
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    image = img
                    loaded = true
                }
            }
    }
}

/// Online artist photos (Deezer) and album covers (iTunes, then Deezer). No API keys.
/// Disk cache: `Library/Caches/.MusicPosters/` — `<hash>.jpg`, or `<hash>.none` (retried after 7 days).
actor MusicPosterStore {
    static let shared = MusicPosterStore()
    private init() {}

    private var cache: [String: UIImage] = [:]
    private var misses: Set<String> = []
    private var inflight: [String: Task<UIImage?, Never>] = [:]
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let maxRequests = 3

    func artist(_ name: String) async -> UIImage? {
        await image(key: "artist|" + MusicPosterNet.norm(name)) { await MusicPosterNet.artist(name) }
    }

    func album(_ album: String, artist: String) async -> UIImage? {
        await image(key: "album|\(MusicPosterNet.norm(album))|\(MusicPosterNet.norm(artist))") {
            await MusicPosterNet.album(album, artist: artist)
        }
    }

    func clear() {
        cache.removeAll()
        misses.removeAll()
        MusicPosterNet.clearDisk()
    }

    private func image(key: String, fetch: @escaping @Sendable () async -> (Data?, Bool)) async -> UIImage? {
        if let i = cache[key] { return i }
        if misses.contains(key) { return nil }
        if let t = inflight[key] { return await t.value }
        let task = Task<UIImage?, Never> { await self.load(key, fetch) }
        inflight[key] = task
        let img = await task.value
        inflight[key] = nil
        return img
    }

    private func load(_ key: String, _ fetch: @Sendable () async -> (Data?, Bool)) async -> UIImage? {
        switch MusicPosterNet.readDisk(key) {
        case .image(let img):
            let ready = await img.byPreparingForDisplay() ?? img
            remember(ready, key)
            return ready
        case .noPoster:
            misses.insert(key)
            return nil
        case .absent:
            break
        }

        await acquire()
        let (data, definitive) = await fetch()
        release()

        if let data, let raw = UIImage(data: data) {
            let target = CGSize(width: 600, height: 600 * raw.size.height / max(raw.size.width, 1))
            let img = await raw.byPreparingThumbnail(ofSize: target) ?? raw
            MusicPosterNet.writeDisk(key, image: img)
            remember(img, key)
            return img
        }
        if definitive {                     // the services answered "nothing": don't ask again for a week
            misses.insert(key)
            MusicPosterNet.writeDisk(key, image: nil)
        }
        return nil
    }

    private func remember(_ img: UIImage, _ key: String) {
        if cache.count > 120 { cache.removeAll() }
        cache[key] = img
    }

    private func acquire() async {
        if running < maxRequests { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }
}

nonisolated enum MusicPosterNet {
    enum DiskEntry { case image(UIImage), noPoster, absent }

    private nonisolated struct DeezerArtists: Decodable {
        nonisolated struct Item: Decodable {
            let name: String
            let picture_xl: String?
            let picture_big: String?
        }
        let data: [Item]
    }

    private nonisolated struct DeezerAlbums: Decodable {
        nonisolated struct Artist: Decodable { let name: String }
        nonisolated struct Item: Decodable {
            let title: String
            let cover_xl: String?
            let cover_big: String?
            let artist: Artist?
        }
        let data: [Item]
    }

    private nonisolated struct ITunesAlbums: Decodable {
        nonisolated struct Item: Decodable {
            let collectionName: String?
            let artistName: String?
            let artworkUrl100: String?
        }
        let results: [Item]
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.httpAdditionalHeaders = ["User-Agent": "Grim/1.0"]
        return URLSession(configuration: c)
    }()

    // MARK: Lookups — (image data, definitive: the service answered)

    static func artist(_ name: String) async -> (Data?, Bool) {
        var (hit, reached) = await deezerArtist(name)
        // "Drake feat. Rihanna" → "Drake"
        let main = primaryArtist(name)
        if hit == nil, main != name {
            let second = await deezerArtist(main)
            hit = second.0
            reached = reached && second.1
        }
        guard let hit else { return (nil, reached) }
        return await download(hit)
    }

    static func album(_ album: String, artist: String) async -> (Data?, Bool) {
        let cleanAlbum = stripEdition(album)
        let main = primaryArtist(artist)
        var reached = false

        let (d, ok) = await get("https://itunes.apple.com/search",
                                [("term", "\(main) \(cleanAlbum)"), ("entity", "album"), ("limit", "10")])
        if let d, let r = try? JSONDecoder().decode(ITunesAlbums.self, from: d) {
            reached = true
            if let hit = r.results.first(where: { albumMatches($0.collectionName ?? "", album)
                                                  && artistMatches($0.artistName ?? "", main) }),
               let s = hit.artworkUrl100?.replacingOccurrences(of: "100x100bb", with: "600x600bb"),
               let u = URL(string: s) {
                let res = await download(u)
                if res.0 != nil { return res }
            }
        }
        _ = ok

        let (d2, _) = await get("https://api.deezer.com/search/album",
                                [("q", "artist:\"\(main)\" album:\"\(cleanAlbum)\""), ("limit", "10")])
        if let d2, let r = try? JSONDecoder().decode(DeezerAlbums.self, from: d2) {
            if let hit = r.data.first(where: { albumMatches($0.title, album) && artistMatches($0.artist?.name ?? "", main) }),
               let s = hit.cover_xl ?? hit.cover_big, let u = URL(string: s) {
                return await download(u)
            }
            return (nil, true)
        }
        return (nil, reached)
    }

    // MARK: Network

    /// (photo URL, the service gave a readable answer — so "no match" is definitive).
    private static func deezerArtist(_ name: String) async -> (URL?, Bool) {
        let (d, _) = await get("https://api.deezer.com/search/artist", [("q", name), ("limit", "8")])
        guard let d, let r = try? JSONDecoder().decode(DeezerArtists.self, from: d) else { return (nil, false) }
        let want = artistKey(name)
        guard let hit = r.data.first(where: { artistKey($0.name) == want }),
              let s = hit.picture_xl ?? hit.picture_big,
              !s.contains("/artist//"),                 // Deezer's blank placeholder
              let u = URL(string: s) else { return (nil, true) }
        return (u, true)
    }

    private static func get(_ base: String, _ query: [(String, String)]) async -> (Data?, Bool) {
        guard var c = URLComponents(string: base) else { return (nil, false) }
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let url = c.url else { return (nil, false) }
        do {
            let (d, r) = try await session.data(from: url)
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { return (nil, true) }
            return (d, true)
        } catch {
            return (nil, false)
        }
    }

    private static func download(_ url: URL) async -> (Data?, Bool) {
        let (d, ok) = await get(url.absoluteString, [])
        guard let d, UIImage(data: d) != nil else { return (nil, ok) }
        return (d, true)
    }

    // MARK: Matching

    /// Case / accent / punctuation-insensitive (Arabic and other scripts keep their letters).
    static func norm(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func artistKey(_ s: String) -> String {
        let n = norm(s)
        return n.hasPrefix("the") && n.count > 5 ? String(n.dropFirst(3)) : n
    }

    private static func primaryArtist(_ s: String) -> String {
        var out = s
        for sep in [" feat.", " feat ", " ft.", " ft ", " featuring ", ",", " x ", " / "] {
            if let r = out.range(of: sep, options: .caseInsensitive) { out = String(out[..<r.lowerBound]) }
        }
        let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? s : t
    }

    /// "Album (Deluxe Edition) [Remastered]" → "Album"
    private static func stripEdition(_ s: String) -> String {
        let t = s.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? s : t
    }

    private static func albumMatches(_ found: String, _ wanted: String) -> Bool {
        let a = norm(stripEdition(found)), b = norm(stripEdition(wanted))
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        return min(a.count, b.count) >= 4 && (a.hasPrefix(b) || b.hasPrefix(a))
    }

    private static func artistMatches(_ found: String, _ wanted: String) -> Bool {
        let a = artistKey(found), b = artistKey(wanted)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || (min(a.count, b.count) >= 3 && (a.contains(b) || b.contains(a)))
    }

    // MARK: Disk

    private static let dir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        var d = base.appendingPathComponent(".MusicPosters", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? d.setResourceValues(v)
        return d
    }()

    private static func file(_ key: String) -> URL {
        let h = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(h)
    }

    static func readDisk(_ key: String) -> DiskEntry {
        let f = file(key)
        if let img = UIImage(contentsOfFile: f.appendingPathExtension("jpg").path) { return .image(img) }
        let none = f.appendingPathExtension("none").path
        if let attrs = try? FileManager.default.attributesOfItem(atPath: none),
           let date = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(date) < 7 * 86_400 {
            return .noPoster
        }
        return .absent
    }

    static func writeDisk(_ key: String, image: UIImage?) {
        let f = file(key)
        if let image, let data = image.jpegData(compressionQuality: 0.85) {
            try? data.write(to: f.appendingPathExtension("jpg"), options: .atomic)
            try? FileManager.default.removeItem(at: f.appendingPathExtension("none"))
        } else if image == nil {
            FileManager.default.createFile(atPath: f.appendingPathExtension("none").path, contents: nil)
        }
    }

    static func clearDisk() {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}
