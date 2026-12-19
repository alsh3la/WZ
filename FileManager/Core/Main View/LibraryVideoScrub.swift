//
//  LibraryVideoScrub.swift
//  Grim — Library tab (grid)
//
//  Scrub Preview: drag sideways across a video card to see frames from the whole video.
//   • Storyboard of 24 frames, generated coarse-to-fine (0, 12, 6, 18, 3 …) so the preview is
//     useful within a fraction of a second, cached on disk (path + size + modified date).
//   • Dark frames (fades, black screens) are retried a little later; the first 2 % and last 3 %
//     are skipped.
//   • The resume point is magnetic (snaps with a haptic), MP4 chapters show as ticks + title.
//   • Let go: the frame stays for a few seconds with "▶ 12:34"; tapping the card then plays
//     from there (LibraryScrubMemory → LibraryView.playVideo → StreamingHub.play(startAt:)).
//   • A thin resume bar sits under every video card.
//  MKV / AVI aren't readable by AVFoundation: those cards keep the plain thumbnail.
// RS

import SwiftUI
import UIKit
import AVFoundation
import CryptoKit

// MARK: - Storyboard (generation + disk cache)

enum LibraryStoryboard {
    static let frameCount = 24
    static let framePixels: CGFloat = 240

    struct Chapter: Codable, Sendable, Hashable {
        let start: Double
        let title: String
    }

    struct Meta: Codable, Sendable {
        let duration: Double
        let times: [Double]
        let chapters: [Chapter]

        /// Index of the frame closest to `seconds`.
        func index(near seconds: Double) -> Int {
            guard !times.isEmpty else { return 0 }
            var best = 0
            var bestDistance = Double.infinity
            for (i, t) in times.enumerated() {
                let d = abs(t - seconds)
                if d < bestDistance { best = i; bestDistance = d }
            }
            return best
        }

        func chapter(at seconds: Double) -> Chapter? {
            chapters.last { $0.start <= seconds }
        }
    }

    /// Coarse first, then the gaps: 0, 12, 6, 18, 3, 9, 15, 21, then the rest.
    static func refinementOrder(_ n: Int) -> [Int] {
        var order: [Int] = []
        var seen = Set<Int>()
        var step = n
        while step >= 1 {
            var i = 0
            while i < n {
                if seen.insert(i).inserted { order.append(i) }
                i += step
            }
            step /= 2
        }
        for i in 0..<n where !seen.contains(i) { order.append(i) }
        return order
    }

    /// Loads from disk, or generates (and saves) the storyboard. Calls back on the main actor as
    /// soon as the meta is known and for every frame. Returns false if the video can't be read.
    static func load(_ url: URL,
                     onMeta: @escaping @MainActor (Meta) -> Void,
                     onFrame: @escaping @MainActor (Int, UIImage) -> Void) async -> Bool {
        let dir = folder(for: url)
        if let cached = await Task.detached(priority: .userInitiated, operation: { readCached(dir) }).value {
            await onMeta(cached.meta)
            for (i, img) in cached.frames { await onFrame(i, img) }
            return true
        }
        return await generate(url, dir: dir, onMeta: onMeta, onFrame: onFrame)
    }

    private static func generate(_ url: URL, dir: URL,
                                 onMeta: @escaping @MainActor (Meta) -> Void,
                                 onFrame: @escaping @MainActor (Int, UIImage) -> Void) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 2,
              let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty
        else { return false }

        let n = frameCount
        let start = max(duration * 0.02, 0.5)
        let end = max(duration * 0.97, start + 0.1)
        let times = (0..<n).map { start + (end - start) * Double($0) / Double(n - 1) }
        let meta = Meta(duration: duration, times: times, chapters: await chapters(of: asset))
        await onMeta(meta)

        let slot = (end - start) / Double(n - 1)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: framePixels, height: framePixels)
        let tolerance = CMTime(seconds: max(slot * 0.45, 0.1), preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = tolerance
        gen.requestedTimeToleranceAfter = tolerance

        var jpegs: [Int: Data] = [:]
        for i in refinementOrder(n) {
            if Task.isCancelled { return false }
            guard var cg = await frame(gen, at: times[i]) else { continue }
            // Fade or black screen: try a little later and keep the brighter one.
            if luminance(cg) < 0.07, let later = await frame(gen, at: min(times[i] + slot * 0.4, duration - 0.1)),
               luminance(later) > luminance(cg) {
                cg = later
            }
            let img = UIImage(cgImage: cg)
            if let data = img.jpegData(compressionQuality: 0.72) { jpegs[i] = data }
            await onFrame(i, img)
        }
        guard !Task.isCancelled, jpegs.count >= n / 2 else { return true }

        let save = jpegs
        await Task.detached(priority: .utility) { write(meta, save, to: dir) }.value
        return true
    }

    private static func frame(_ gen: AVAssetImageGenerator, at seconds: Double) async -> CGImage? {
        try? await gen.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    private static func chapters(of asset: AVURLAsset) async -> [Chapter] {
        guard let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages),
              groups.count >= 2 else { return [] }
        var out: [Chapter] = []
        for (i, g) in groups.enumerated() {
            let start = g.timeRange.start.seconds
            guard start.isFinite else { continue }
            var title: String?
            if let item = AVMetadataItem.metadataItems(from: g.items, filteredByIdentifier: .commonIdentifierTitle).first {
                title = try? await item.load(.stringValue)
            }
            out.append(Chapter(start: start, title: title ?? "Chapter \(i + 1)"))
        }
        return out
    }

    /// Average luminance 0…1 from an 8×8 sample.
    private static func luminance(_ cg: CGImage) -> Double {
        let w = 8, h = 8
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return 1 }
        var sum = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            sum += 0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])
        }
        return sum / Double(w * h) / 255
    }

    // MARK: Disk (Caches/LibraryStoryboards/<hash>/meta.json + 0.jpg …)

    private static var root: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LibraryStoryboards", isDirectory: true)
    }

    private static func folder(for url: URL) -> URL {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let raw = "\(url.path)|\(v?.fileSize ?? 0)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(frameCount)"
        let key = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(key, isDirectory: true)
    }

    private struct Cached: @unchecked Sendable {
        let meta: Meta
        let frames: [(Int, UIImage)]
    }

    private static func readCached(_ dir: URL) -> Cached? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
              let meta = try? JSONDecoder().decode(Meta.self, from: data) else { return nil }
        var frames: [(Int, UIImage)] = []
        for i in refinementOrder(meta.times.count) {
            if let img = UIImage(contentsOfFile: dir.appendingPathComponent("\(i).jpg").path) { frames.append((i, img)) }
        }
        guard !frames.isEmpty else { return nil }
        // Touch the folder so pruning keeps recently used storyboards.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.path)
        return Cached(meta: meta, frames: frames)
    }

    private static func write(_ meta: Meta, _ jpegs: [Int: Data], to dir: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for (i, data) in jpegs { try? data.write(to: dir.appendingPathComponent("\(i).jpg"), options: .atomic) }
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: dir.appendingPathComponent("meta.json"), options: .atomic)
        }
        prune(keep: 120)
    }

    private static func prune(keep: Int) {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]),
              dirs.count > keep else { return }
        let dated = dirs.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (dir, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(dirs.count - keep) {
            try? fm.removeItem(at: dir)
        }
    }

    static func clearDisk() {
        try? FileManager.default.removeItem(at: root)
    }
}

// MARK: - "Play from here" hand-off

/// The moment a card was last scrubbed to. A tap on the card within a few seconds plays from there.
@MainActor
enum LibraryScrubMemory {
    private static var picks: [URL: (time: TimeInterval, at: Date)] = [:]

    static func set(_ url: URL, time: TimeInterval?) {
        picks[url.standardizedFileURL] = time.map { ($0, Date()) }
    }

    /// The scrubbed time if it was picked in the last few seconds (then forgotten).
    static func take(_ url: URL) -> TimeInterval? {
        let key = url.standardizedFileURL
        guard let pick = picks.removeValue(forKey: key), Date().timeIntervalSince(pick.at) < 5 else { return nil }
        return pick.time
    }
}

// MARK: - Model (one per card)

@MainActor
final class LibraryScrubModel: ObservableObject {
    enum Load { case idle, loading, ready, failed }

    @Published private(set) var load: Load = .idle
    @Published private(set) var meta: LibraryStoryboard.Meta?
    @Published private(set) var frames: [UIImage?] = []
    /// 0…1 while scrubbing or holding; nil when idle.
    @Published private(set) var fraction: Double?
    @Published private(set) var holding = false
    /// 0…1 resume point (nil = nothing to resume).
    @Published private(set) var resumeFraction: Double?

    let url: URL
    private var task: Task<Void, Never>?
    private var holdTask: Task<Void, Never>?
    private var lastIndex = -1
    private var inResumeZone = false
    private var lastChapter: LibraryStoryboard.Chapter?
    private let tick = UISelectionFeedbackGenerator()
    private let snap = UIImpactFeedbackGenerator(style: .medium)
    private let soft = UIImpactFeedbackGenerator(style: .soft)

    init(url: URL) { self.url = url }

    var duration: Double? { meta?.duration }
    var seconds: Double? {
        guard let f = fraction, let d = duration else { return nil }
        return f * d
    }

    /// Nearest generated frame to the current position (frames fill in coarse-to-fine).
    var displayFrame: UIImage? {
        guard let s = seconds, let meta, !frames.isEmpty else { return nil }
        let target = meta.index(near: s)
        if let img = frames[target] { return img }
        for d in 1..<frames.count {
            if target - d >= 0, let img = frames[target - d] { return img }
            if target + d < frames.count, let img = frames[target + d] { return img }
        }
        return nil
    }

    var chapterTitle: String? {
        guard let s = seconds else { return nil }
        return meta?.chapter(at: s)?.title
    }

    // MARK: Resume bar

    func refreshResume() {
        let id = LocalMediaPlayback.episodeID(for: url)
        let entry = StreamingHub.shared.engine.progress.entry(for: ProgressStore.key(LocalMediaPlayback.scope, id))
        if let e = entry, !e.watched, e.position >= 10, e.duration > 0 {
            resumeFraction = min(max(e.position / e.duration, 0), 1)
        } else {
            resumeFraction = nil
        }
    }

    // MARK: Gesture

    func begin(at f: Double) {
        holdTask?.cancel()
        holding = false
        tick.prepare(); snap.prepare()
        refreshResume()
        startLoading()
        lastIndex = -1
        inResumeZone = false
        lastChapter = nil
        move(to: f)
    }

    func move(to raw: Double) {
        var f = min(max(raw, 0), 1)

        // Magnetic resume point.
        if let r = resumeFraction, abs(f - r) < 0.025 {
            f = r
            if !inResumeZone { snap.impactOccurred(); inResumeZone = true }
        } else {
            inResumeZone = false
        }
        // Gentle pull towards chapter starts.
        if let d = duration, let meta, !inResumeZone {
            if let c = meta.chapters.first(where: { abs($0.start / d - f) < 0.012 }) { f = c.start / d }
            if let c = meta.chapter(at: f * d), c != lastChapter {
                if lastChapter != nil { soft.impactOccurred(intensity: 0.6) }
                lastChapter = c
            }
        }

        fraction = f
        if let s = seconds, let meta {
            let i = meta.index(near: s)
            if i != lastIndex {
                if lastIndex >= 0 { tick.selectionChanged() }
                lastIndex = i
            }
        }
    }

    func end() {
        guard load != .failed, let s = seconds else { cancelScrub(); return }
        LibraryScrubMemory.set(url, time: s >= 3 ? s : nil)
        holding = true
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self.holding = false
                self.fraction = nil
            }
        }
    }

    func cancelScrub() {
        holdTask?.cancel()
        holding = false
        fraction = nil
        LibraryScrubMemory.set(url, time: nil)
    }

    // MARK: Loading

    private func startLoading() {
        guard task == nil, load != .ready, load != .failed else { return }
        load = .loading
        let url = url
        task = Task { [weak self] in
            let ok = await LibraryStoryboard.load(url, onMeta: { meta in
                guard let self else { return }
                self.meta = meta
                if self.frames.count != meta.times.count { self.frames = Array(repeating: nil, count: meta.times.count) }
            }, onFrame: { i, img in
                guard let self, i < self.frames.count else { return }
                self.frames[i] = img
            })
            guard let self, !Task.isCancelled else { return }
            self.load = ok ? .ready : .failed
            self.task = nil
            if !ok { self.cancelScrub() }
        }
    }

    /// Card left the screen: stop work and free the frames (they come back from disk).
    func release() {
        task?.cancel(); task = nil
        holdTask?.cancel(); holdTask = nil
        if load != .failed { load = .idle }
        frames = []
        meta = nil
        fraction = nil
        holding = false
    }
}

// MARK: - Horizontal-only pan (doesn't fight the vertical scroll)

struct LibraryHorizontalPan: UIGestureRecognizerRepresentable {
    var enabled: Bool
    var onBegan: (CGPoint) -> Void
    var onChanged: (CGPoint) -> Void
    var onEnded: (_ cancelled: Bool) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.3
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let p = context.converter.localLocation
        switch recognizer.state {
        case .began: onBegan(p)
        case .changed: onChanged(p)
        case .ended: onEnded(false)
        case .cancelled, .failed: onEnded(true)
        default: break
        }
    }
}

// MARK: - Card view

/// The grid card's video preview: the normal thumbnail plus Scrub Preview on top.
struct LibraryScrubbableVideoTile: View {
    let entry: LibraryEntry
    var corner: CGFloat = 16
    var enabled = true

    @StateObject private var model: LibraryScrubModel
    @State private var width: CGFloat = 1

    init(entry: LibraryEntry, corner: CGFloat = 16, enabled: Bool = true) {
        self.entry = entry
        self.corner = corner
        self.enabled = enabled
        _model = StateObject(wrappedValue: LibraryScrubModel(url: entry.url))
    }

    var body: some View {
        LibraryTile(entry: entry, iconSize: 32, corner: corner)
            .overlay { LibraryScrubLayer(model: model, corner: corner).allowsHitTesting(false) }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
            .gesture(LibraryHorizontalPan(
                enabled: enabled && model.load != .failed,
                onBegan: { p in model.begin(at: p.x / width) },
                onChanged: { p in model.move(to: p.x / width) },
                onEnded: { cancelled in cancelled ? model.cancelScrub() : model.end() }
            ))
            .onAppear { model.refreshResume() }
            .onDisappear { model.release() }
    }
}

private struct LibraryScrubLayer: View {
    @ObservedObject var model: LibraryScrubModel
    let corner: CGFloat

    private var active: Bool { model.fraction != nil }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        ZStack(alignment: .bottom) {
            if active {
                if let img = model.displayFrame {
                    Color.clear
                        .overlay { Image(uiImage: img).resizable().scaledToFill() }
                        .clipped()
                } else {
                    Color.black.opacity(0.35)
                    ProgressView().tint(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                if model.holding, let s = model.seconds, s >= 3 {
                    playHint(s).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                scrubBar.padding(.horizontal, 8).padding(.bottom, 8)
            } else if let r = model.resumeFraction {
                resumeBar(r)
            }
        }
        .clipShape(shape)
        .animation(.easeOut(duration: 0.15), value: active)
        .animation(.easeOut(duration: 0.2), value: model.holding)
    }

    private func playHint(_ s: Double) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "play.fill").font(.system(size: 10, weight: .bold))
            Text(LibraryScrubFormat.time(s)).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
        .transition(.scale.combined(with: .opacity))
    }

    private var scrubBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(model.seconds.map(LibraryScrubFormat.time) ?? "–")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if let d = model.duration {
                    Text("/ \(LibraryScrubFormat.time(d))")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.6))
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            if let title = model.chapterTitle {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
            track
        }
    }

    private var track: some View {
        GeometryReader { g in
            let w = g.size.width
            let f = model.fraction ?? 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25))
                Capsule().fill(LibraryTheme.accent).frame(width: max(w * f, 3))
                if let d = model.duration {
                    ForEach(model.meta?.chapters ?? [], id: \.self) { c in
                        Rectangle().fill(Color.black.opacity(0.55))
                            .frame(width: 1.5)
                            .offset(x: w * c.start / d)
                    }
                }
                if let r = model.resumeFraction {
                    Capsule().fill(Color.white)
                        .frame(width: 2, height: 9)
                        .offset(x: w * r - 1)
                }
            }
            .frame(height: 3)
            .frame(maxHeight: .infinity)
        }
        .frame(height: 9)
    }

    private func resumeBar(_ r: Double) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.black.opacity(0.45))
                Rectangle().fill(LibraryTheme.accent).frame(width: g.size.width * r)
            }
        }
        .frame(height: 3)
    }
}

enum LibraryScrubFormat {
    static func time(_ s: Double) -> String {
        let t = Int(max(s, 0).rounded(.down))
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}
