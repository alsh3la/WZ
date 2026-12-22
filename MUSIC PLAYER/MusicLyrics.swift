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

    /// The line sung at a moment of the song; nil before the first one or without timing.
    func line(at t: Double) -> String? {
        guard synced, let l = lines.last(where: { ($0.time ?? .infinity) <= t }) else { return nil }
        return l.text.isEmpty ? "♪" : l.text
    }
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

    var current: TrackLyrics? { if case .ready(let l) = state { return l } else { return nil } }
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
        .padding(.horizontal, 18)          // room for the letter glow
        .mask(
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.07),
                .init(color: .black, location: 0.9),
                .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        )
        .padding(.horizontal, -18)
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
                        lineView(line, in: l.lines, active: active)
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
            .scrollClipDisabled()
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

    /// 0…1 → how much of this line has been "sung" (drives the colour fill).
    private func fillFraction(for line: MusicLyricLine, in lines: [MusicLyricLine], active: Int) -> Double {
        if active < 0 || line.id > active { return 0 }
        if line.id < active { return 1 }
        guard let start = line.time else { return 1 }
        let next = lines.indices.contains(line.id + 1) ? (lines[line.id + 1].time ?? start + 5) : start + 5
        let span = max(next - start, 0.5)
        // Finish the fill a touch before the next line; long instrumental gaps don't drag it out.
        let estimate = Double(line.text.count) * 0.1 + 1.0
        let dur = span <= 8 ? span * 0.9 : min(span, estimate)
        return min(max((progress.time - start) / max(dur, 0.3), 0), 1)
    }

    private func lineView(_ line: MusicLyricLine, in lines: [MusicLyricLine], active: Int) -> some View {
        let isActive = line.id == active
        let distance = active < 0 ? line.id + 1 : abs(line.id - active)
        let isPast = active >= 0 && line.id < active
        let fill = fillFraction(for: line, in: lines, active: active)
        let rtl = LyricDirection.isRTL(line.text)
        return LyricWordFlow(text: line.text.isEmpty ? "♪" : line.text,
                             fill: fill,
                             isActive: isActive,
                             fillColor: LibraryTheme.accentSoft)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
            .scaleEffect(isActive ? 1 : 0.84, anchor: rtl ? .trailing : .leading)
            .opacity(isActive ? 1 : max(0.16, (isPast ? 0.42 : 0.55) - Double(distance) * 0.08))
            .blur(radius: isActive ? 0 : min(Double(distance), 4) * 0.8)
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
                        .multilineTextAlignment(LyricDirection.isRTL(line.text) ? .trailing : .leading)
                        .frame(maxWidth: .infinity, alignment: LyricDirection.isRTL(line.text) ? .trailing : .leading)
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
        .scrollClipDisabled()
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

// MARK: - Text direction

enum LyricDirection {
    /// True when the first strongly-directional letter is Arabic / Hebrew / Syriac / Thaana etc.
    static func isRTL(_ text: String) -> Bool {
        for u in text.unicodeScalars where u.properties.isAlphabetic {
            switch u.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: return true
            default: return false
            }
        }
        return false
    }
}

// MARK: - Karaoke word fill

/// Wraps words left-to-right like text, but each word is its own view so it can be filled individually.
private struct LyricFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4
    var rtl = false

    private func rows(_ subviews: Subviews, maxWidth: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, usedW: CGFloat = 0
        for v in subviews {
            let sz = v.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > maxWidth + 0.5 { y += rowH + lineSpacing; x = 0; rowH = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            usedW = max(usedW, x - spacing)
        }
        return (frames, CGSize(width: usedW, height: y + rowH))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? .infinity
        let r = rows(subviews, maxWidth: maxW)
        // Report the proposed width so placeSubviews wraps at exactly the same width.
        return CGSize(width: maxW.isFinite ? maxW : r.size.width, height: r.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = rows(subviews, maxWidth: bounds.width)
        for (v, f) in zip(subviews, r.frames) {
            if rtl {
                v.place(at: CGPoint(x: bounds.maxX - f.minX, y: bounds.minY + f.minY), anchor: .topTrailing, proposal: .unspecified)
            } else {
                v.place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), anchor: .topLeading, proposal: .unspecified)
            }
        }
    }
}

private struct LyricWordFlow: View {
    let text: String
    let fill: Double          // 0…1 across the whole line
    let isActive: Bool
    let fillColor: Color

    var body: some View {
        let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let list = words.isEmpty ? [text] : words
        let weights = list.map { Double(max($0.count, 1)) }
        let total = weights.reduce(0, +)
        let pos = fill * total
        let rtl = LyricDirection.isRTL(text)

        let starts = weights.reduce(into: [0.0]) { $0.append(($0.last ?? 0) + $1) }

        return LyricFlowLayout(spacing: 9, lineSpacing: 4, rtl: rtl) {
            ForEach(Array(list.enumerated()), id: \.offset) { i, word in
                let f = min(max((pos - starts[i]) / weights[i], 0), 1)
                LyricWord(text: word, fill: f, isActive: isActive, fillColor: fillColor, rtl: rtl)
            }
        }
    }
}

private struct LyricWord: View {
    let text: String
    let fill: Double          // 0…1 for this word
    let isActive: Bool
    let fillColor: Color
    var rtl = false

    private let edge: CGFloat = 12   // soft leading edge of the sweep
    private var font: Font { .system(size: 28, weight: .bold, design: .rounded) }

    var body: some View {
        Text(text)
            .font(font)
            .foregroundColor(.white.opacity(isActive ? 0.38 : 0.9))
            .overlay(alignment: rtl ? .trailing : .leading) {
                Text(text)
                    .font(font)
                    .foregroundColor(fillColor)
                    .fixedSize()
                    .mask(alignment: rtl ? .trailing : .leading) { sweep }
                    // Glow is applied to the masked letters only, so it hugs the glyphs
                    // (and grows with the sweep) instead of lighting a box behind the line.
                    .shadow(color: fillColor.opacity(isActive ? 0.55 : 0), radius: 10)
                    .shadow(color: fillColor.opacity(isActive ? 0.30 : 0), radius: 3)
            }
            .offset(y: isActive && fill > 0 && fill < 1 ? -1.5 : 0)
            .scaleEffect(isActive && fill > 0 && fill < 1 ? 1.04 : 1, anchor: rtl ? .bottomTrailing : .bottomLeading)
            .animation(.linear(duration: 0.25), value: fill)
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: fill > 0 && fill < 1)
    }

    /// Solid block with a feathered right edge, slid in from the left as `fill` grows.
    private var sweep: some View {
        GeometryReader { g in
            let w = g.size.width + edge
            HStack(spacing: 0) {
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: edge)
            }
            .frame(width: w, height: g.size.height)
            .offset(x: -w + w * fill)
        }
        .scaleEffect(x: rtl ? -1 : 1, y: 1)   // mirror the sweep so RTL words fill right → left
    }
}
