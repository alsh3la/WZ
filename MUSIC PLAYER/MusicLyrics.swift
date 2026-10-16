//
//  MusicLyrics.swift
//  Lyrics: reader (embedded tags + .lrc sidecar), parser (plain + time-synced),
//  cache, and the animated lyrics view used by Now Playing.
//

import SwiftUI
import AVFoundation

// MARK: - Model

struct MusicLyricLine: Identifiable, Hashable, Sendable {
    let id: Int
    let time: Double?       // nil for plain (unsynced) lyrics
    let text: String
}

struct TrackLyrics: Identifiable, Sendable {
    let id = UUID()
    let lines: [MusicLyricLine]
    let synced: Bool
}

// MARK: - Parser (plain text or LRC, also LRC found inside an embedded USLT frame)

nonisolated enum MusicLyricsParser {
    static func parse(_ raw: String) -> TrackLyrics? {
        let text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard let stamp = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]"#),
              let word = try? NSRegularExpression(pattern: #"<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>"#),
              let tag = try? NSRegularExpression(pattern: #"^\[[A-Za-z]{2,8}:.*\]$"#) else { return nil }

        var offset = 0.0
        var timed: [(time: Double, text: String)] = []
        var plain: [String] = []

        for sub in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(sub).trimmingCharacters(in: .whitespaces)
            let ns = line as NSString
            let full = NSRange(location: 0, length: ns.length)

            // leading [mm:ss.xx] stamps (a line can carry several)
            var stamps: [Double] = []
            var cursor = 0
            for m in stamp.matches(in: line, range: full) {
                guard m.range.location == cursor else { break }
                let min = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let sec = Double(ns.substring(with: m.range(at: 2))) ?? 0
                var frac = 0.0
                if m.range(at: 3).location != NSNotFound {
                    frac = Double("0." + ns.substring(with: m.range(at: 3))) ?? 0
                }
                stamps.append(min * 60 + sec + frac)
                cursor = m.range.location + m.range.length
            }

            if !stamps.isEmpty {
                var body = ns.substring(from: cursor)
                body = word.stringByReplacingMatches(in: body, range: NSRange(location: 0, length: (body as NSString).length),
                                                     withTemplate: "")
                body = body.trimmingCharacters(in: .whitespaces)
                for t in stamps { timed.append((t, body)) }
            } else if tag.firstMatch(in: line, range: full) != nil {
                // [offset:+500] shifts the lyrics; other tags ([ar:], [ti:] …) are dropped
                if line.lowercased().hasPrefix("[offset:") {
                    let v = line.dropFirst(8).dropLast().trimmingCharacters(in: .whitespaces)
                    offset = (Double(v) ?? 0) / 1000
                }
            } else {
                plain.append(line)
            }
        }

        if timed.count >= 2 {
            let sorted = timed.enumerated()
                .sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
                .map { $0.element }
            let lines = sorted.enumerated().map {
                MusicLyricLine(id: $0.offset, time: max(0, $0.element.time - offset), text: $0.element.text)
            }
            return TrackLyrics(lines: lines, synced: true)
        }

        // Plain lyrics: keep stanza breaks, collapse runs of blank lines.
        var out: [String] = []
        for l in plain {
            if l.isEmpty, out.last?.isEmpty != false { continue }
            out.append(l)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        guard !out.isEmpty else { return nil }
        return TrackLyrics(lines: out.enumerated().map { MusicLyricLine(id: $0.offset, time: nil, text: $0.element) },
                           synced: false)
    }
}

// MARK: - Store (sidecar .lrc → disk cache → embedded tags)

actor MusicLyricsStore {
    static let shared = MusicLyricsStore()
    private var cache: [URL: TrackLyrics] = [:]
    private var misses: Set<URL> = []

    /// Called after the tag editor saved: forget memory + disk entries so new lyrics show up.
    func invalidate(_ url: URL) {
        cache[url] = nil
        misses.remove(url)
        let key = ArtworkDisk.key(for: url)
        try? FileManager.default.removeItem(at: ArtworkDisk.dir.appendingPathComponent(key + ".lyr"))
        try? FileManager.default.removeItem(at: ArtworkDisk.dir.appendingPathComponent(key + ".nolyr"))
    }

    func lyrics(for url: URL) async -> TrackLyrics? {
        if let c = cache[url] { return c }
        if misses.contains(url) { return nil }

        // 1) Sidecar "Song.lrc" next to a local file
        if !DriveStream.isStream(url) {
            let side = url.deletingPathExtension().appendingPathExtension("lrc")
            if let s = try? String(contentsOf: side, encoding: .utf8), let l = MusicLyricsParser.parse(s) {
                cache[url] = l
                return l
            }
        }

        // 2) Disk cache (lives next to the artwork cache; "Clear" in Storage wipes both)
        let key = ArtworkDisk.key(for: url)
        let lyr = ArtworkDisk.dir.appendingPathComponent(key + ".lyr")
        let none = ArtworkDisk.dir.appendingPathComponent(key + ".nolyr")
        if let s = try? String(contentsOf: lyr, encoding: .utf8), let l = MusicLyricsParser.parse(s) {
            cache[url] = l
            return l
        }
        if FileManager.default.fileExists(atPath: none.path) { misses.insert(url); return nil }

        // 3) Embedded tags — ID3 / FLAC read directly (AVFoundation doesn't expose FLAC lyrics)
        if !DriveStream.isStream(url),
           let direct = MusicTagCodec.embeddedLyrics(url), let l = MusicLyricsParser.parse(direct) {
            try? direct.write(to: lyr, atomically: true, encoding: .utf8)
            cache[url] = l
            return l
        }
        let (raw, definitive) = await Self.embedded(url)
        if let raw, let l = MusicLyricsParser.parse(raw) {
            try? raw.write(to: lyr, atomically: true, encoding: .utf8)
            cache[url] = l
            return l
        }
        if definitive {
            misses.insert(url)      // network / token failures aren't remembered
            FileManager.default.createFile(atPath: none.path, contents: nil)
        }
        return nil
    }

    /// Returns the raw lyrics string (if any) and whether "nothing found" is final.
    private static func embedded(_ url: URL) async -> (String?, Bool) {
        let isStream = DriveStream.isStream(url)
        let asset = isStream ? await DriveStream.asset(for: url) : AVURLAsset(url: url)

        var items: [AVMetadataItem] = []
        if let m = try? await asset.load(.metadata) { items += m }
        if let formats = try? await asset.load(.availableMetadataFormats) {
            for f in formats {
                if let m = try? await asset.loadMetadata(for: f) { items += m }
            }
        }
        if items.isEmpty { return (nil, !isStream) }

        for item in items {
            let id = item.identifier?.rawValue ?? ""
            let key = (item.key as? String) ?? ""
            let isLyrics = id.contains("USLT") || id.lowercased().contains("lyr")
                || key.uppercased() == "USLT" || key == "©lyr"
                || key.lowercased() == "lyrics" || key.uppercased() == "UNSYNCEDLYRICS"
            guard isLyrics else { continue }

            if let s = try? await item.load(.stringValue),
               !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return (s, true) }
            if let d = try? await item.load(.dataValue), let s = decodeUSLT(d),
               !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return (s, true) }
        }
        return (nil, true)
    }

    /// Raw ID3 USLT frame: encoding(1) language(3) descriptor(\0-terminated) text.
    private static func decodeUSLT(_ d: Data) -> String? {
        let b = [UInt8](d)
        guard b.count > 5 else { return nil }
        let enc = b[0]
        var i = 4
        if enc == 1 || enc == 2 {
            while i + 1 < b.count, !(b[i] == 0 && b[i + 1] == 0) { i += 2 }
            i += 2
        } else {
            while i < b.count, b[i] != 0 { i += 1 }
            i += 1
        }
        guard i < b.count else { return nil }
        let encoding: String.Encoding = enc == 0 ? .isoLatin1 : enc == 1 ? .utf16 : enc == 2 ? .utf16BigEndian : .utf8
        return String(data: Data(b[i...]), encoding: encoding)
    }
}

// MARK: - View model

@MainActor
final class MusicLyricsModel: ObservableObject {
    enum State { case loading, none, ready(TrackLyrics) }
    @Published private(set) var state: State = .none

    var hasLyrics: Bool { if case .ready = state { return true } else { return false } }

    func load(for url: URL?) async {
        guard let url else { state = .none; return }
        state = .loading
        let found = await MusicLyricsStore.shared.lyrics(for: url)
        guard !Task.isCancelled else { return }
        state = found.map { .ready($0) } ?? .none
    }
}

// MARK: - Animated lyrics view

struct MusicLyricsView: View {
    let state: MusicLyricsModel.State
    @ObservedObject var progress: MusicProgress
    let onSeek: (Double) -> Void
    /// Shown on the empty state; nil hides the button (e.g. Drive streams can't be edited).
    var onEditLyrics: (() -> Void)? = nil

    @State private var followPaused = false
    @State private var resumeTask: Task<Void, Never>?
    @State private var plainShown = false

    private let focus = UnitPoint(x: 0.5, y: 0.3)

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView().tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .none:
                emptyState
            case .ready(let l):
                if l.synced { synced(l) } else { plain(l) }
            }
        }
        .mask(
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.07),
                .init(color: .black, location: 0.9),
                .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        )
    }

    // MARK: Synced

    private func activeIndex(_ lines: [MusicLyricLine]) -> Int {
        let t = progress.time + 0.15
        var lo = 0, hi = lines.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if (lines[mid].time ?? .infinity) <= t { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    private func synced(_ l: TrackLyrics) -> some View {
        let active = activeIndex(l.lines)
        return ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    Color.clear.frame(height: 24)
                    ForEach(l.lines) { line in
                        lineView(line, active: active)
                            .id(line.id)
                            .onTapGesture {
                                guard let t = line.time else { return }
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                followPaused = false
                                onSeek(t)
                            }
                    }
                    Color.clear.frame(height: 260)
                }
                .padding(.horizontal, 2)
            }
            .id(l.id)
            .onAppear {
                guard active >= 0 else { return }
                DispatchQueue.main.async { proxy.scrollTo(active, anchor: focus) }
            }
            .onChange(of: active) { _, new in
                guard !followPaused, new >= 0 else { return }
                withAnimation(.spring(response: 0.65, dampingFraction: 0.86)) { proxy.scrollTo(new, anchor: focus) }
            }
            .onChange(of: followPaused) { _, paused in
                guard !paused, active >= 0 else { return }
                withAnimation(.spring(response: 0.65, dampingFraction: 0.86)) { proxy.scrollTo(active, anchor: focus) }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 8).onChanged { _ in pauseFollowing() }
            )
        }
    }

    private func lineView(_ line: MusicLyricLine, active: Int) -> some View {
        let isActive = line.id == active
        let distance = active < 0 ? line.id + 1 : abs(line.id - active)
        let isPast = active >= 0 && line.id < active
        return Text(line.text.isEmpty ? "♪" : line.text)
            .font(.system(size: 28, weight: .bold, design: .rounded))
            .foregroundColor(.white)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .scaleEffect(isActive ? 1 : 0.84, anchor: .leading)
            .opacity(isActive ? 1 : max(0.16, (isPast ? 0.42 : 0.55) - Double(distance) * 0.08))
            .blur(radius: isActive ? 0 : min(Double(distance), 4) * 0.8)
            .shadow(color: .white.opacity(isActive ? 0.35 : 0), radius: 14)
            .animation(.spring(response: 0.55, dampingFraction: 0.82), value: isActive)
            .animation(.easeOut(duration: 0.35), value: distance)
            .contentShape(Rectangle())
    }

    private func pauseFollowing() {
        followPaused = true
        resumeTask?.cancel()
        resumeTask = Task {
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled { followPaused = false }
        }
    }

    // MARK: Plain (not time-synced)

    private func plain(_ l: TrackLyrics) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Not time-synced", systemImage: "text.alignleft")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(LibraryTheme.secondary)
                    .padding(.bottom, 8)

                ForEach(l.lines) { line in
                    Text(line.text.isEmpty ? " " : line.text)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.92))
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .opacity(plainShown ? 1 : 0)
                        .offset(y: plainShown ? 0 : 16)
                        .blur(radius: plainShown ? 0 : 4)
                        .animation(.spring(response: 0.6, dampingFraction: 0.85)
                            .delay(Double(min(line.id, 14)) * 0.04), value: plainShown)
                }
                Color.clear.frame(height: 200)
            }
            .padding(.horizontal, 2)
            .padding(.top, 16)
        }
        .task(id: l.id) {
            plainShown = false
            try? await Task.sleep(for: .milliseconds(40))
            plainShown = true
        }
    }

    // MARK: Empty

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "text.quote")
                .font(.system(size: 34, weight: .light))
                .foregroundColor(LibraryTheme.accentSoft)
            Text("No lyrics for this song")
                .font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
            Text("Embedded lyrics, or a matching .lrc file next to the song, will show up here.")
                .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                .multilineTextAlignment(.center)
            if let onEditLyrics {
                Button(action: onEditLyrics) {
                    Label("Find or Add Lyrics", systemImage: "text.badge.plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 22).padding(.vertical, 11)
                        .background(Capsule().fill(LibraryTheme.accent))
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
