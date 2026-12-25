//
//  LibraryMediaThumbs.swift
//  Thumbnails for video (frame), audio (embedded cover art) and PDF (first page).
//  Memory + disk cache, at most 3 generated at once so a big folder doesn't stall scrolling.
//
//  MKV / AVI aren't readable by AVFoundation. If your target links VLCKit, set
//  `LibraryMediaThumb.externalVideoThumbnailer` once at launch (e.g. with VLCMediaThumbnailer)
//  and those files will get frames too.
//

import SwiftUI
import AVFoundation
import PDFKit
import CryptoKit
import ImageIO

nonisolated enum LibraryMediaThumb {
    /// Optional fallback for containers AVFoundation can't open (mkv, avi). Receives (file, max pixel size).
    nonisolated(unsafe) static var externalVideoThumbnailer: ((URL, CGFloat) async -> UIImage?)?

    nonisolated(unsafe) private static let memory = NSCache<NSString, UIImage>()
    private static let gate = Gate()

    private static let videoExts: Set<String> = ["mp4", "m4v", "mov", "mkv", "avi"]
    private static let audioExts: Set<String> = ["mp3", "m4a", "flac", "wav", "aac"]

    static func supports(_ url: URL) -> Bool {
        let e = url.pathExtension.lowercased()
        return videoExts.contains(e) || audioExts.contains(e) || e == "pdf"
    }

    static func load(_ url: URL, maxPixel: CGFloat) async -> UIImage? {
        let key = cacheKey(url, maxPixel)
        if let m = memory.object(forKey: key as NSString) { return m }
        if let d = diskImage(key) {
            memory.setObject(d, forKey: key as NSString)
            return d
        }
        await gate.enter()
        let img = Task.isCancelled ? nil : await generate(url, maxPixel)
        await gate.leave()
        guard let img else { return nil }
        memory.setObject(img, forKey: key as NSString)
        writeDisk(img, key)
        return img
    }

    // MARK: Generation

    private static func generate(_ url: URL, _ px: CGFloat) async -> UIImage? {
        let e = url.pathExtension.lowercased()
        if e == "pdf" {
            return await Task.detached(priority: .utility) { pdfPage(url, px) }.value
        }
        if videoExts.contains(e) {
            if let frame = await videoFrame(url, px) { return frame }
            if let external = externalVideoThumbnailer { return await external(url, px) }
            return nil
        }
        return await audioArt(url, px)
    }

    private static func videoFrame(_ url: URL, _ px: CGFloat) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let secs = (duration.seconds.isFinite && duration.seconds > 0) ? duration.seconds : 0
        let at = CMTime(seconds: min(max(secs * 0.1, 1), secs / 2), preferredTimescale: 600)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: px, height: px)
        gen.requestedTimeToleranceBefore = .positiveInfinity   // nearest keyframe: much faster
        gen.requestedTimeToleranceAfter = .positiveInfinity
        guard let result = try? await gen.image(at: at) else { return nil }
        return UIImage(cgImage: result.image)
    }

    private static func audioArt(_ url: URL, _ px: CGFloat) async -> UIImage? {
        guard let data = await artData(url), let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(px)
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    private static func artData(_ url: URL) async -> Data? {
        // iOS doesn't show the pictures of FLAC files, so the tag is read directly.
        if let data = MusicTagCodec.embeddedArtwork(url) { return data }
        guard let meta = try? await AVURLAsset(url: url).load(.commonMetadata),
              let item = AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: .commonIdentifierArtwork).first else { return nil }
        return try? await item.load(.dataValue)
    }

    private static func pdfPage(_ url: URL, _ px: CGFloat) -> UIImage? {
        guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else { return nil }
        let b = page.bounds(for: .mediaBox)
        guard b.width > 0, b.height > 0 else { return nil }
        let scale = px / max(b.width, b.height)
        return page.thumbnail(of: CGSize(width: b.width * scale, height: b.height * scale), for: .mediaBox)
    }

    // MARK: Disk cache (Caches/LibraryThumbs, keyed by path + size + modified date)

    private static var cacheDir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LibraryThumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static func cacheKey(_ url: URL, _ px: CGFloat) -> String {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let raw = "\(url.path)|\(v?.fileSize ?? 0)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(Int(px))"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func diskImage(_ key: String) -> UIImage? {
        UIImage(contentsOfFile: cacheDir.appendingPathComponent(key + ".jpg").path)
    }

    private static func writeDisk(_ img: UIImage, _ key: String) {
        try? img.jpegData(compressionQuality: 0.8)?.write(to: cacheDir.appendingPathComponent(key + ".jpg"),
                                                          options: .atomic)
    }

    /// Wipes the thumbnail cache (e.g. from a "Clear cache" button).
    static func clearDiskCache() {
        try? FileManager.default.removeItem(at: cacheDir)
        memory.removeAllObjects()
        LibraryStoryboard.clearDisk()   // Scrub Preview frames (LibraryVideoScrub.swift)
    }
}

/// Lets at most three thumbnail jobs run at once.
private actor Gate {
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if running < 3 { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func leave() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }
}
