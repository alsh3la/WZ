//
//  LibraryThumb.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//
//  Library tab: thumbnails, tile view, custom screen background.
//  Folders draw the Orbit folder icon (LibraryOrbitDesign.swift).
//

import SwiftUI
import ImageIO

// MARK: - Thumbnails

enum LibraryThumb {
    nonisolated(unsafe) private static let cache = NSCache<NSURL, UIImage>()

    static func load(_ url: URL, maxPixel: CGFloat) async -> UIImage? {
        if let c = cache.object(forKey: url as NSURL) { return c }
        let px = Int(maxPixel)
        let img = await Task.detached(priority: .utility) { make(url, px) }.value
        if let img { cache.setObject(img, forKey: url as NSURL) }
        return img
    }

    nonisolated private static func make(_ url: URL, _ maxPixel: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct LibraryTile: View {
    let entry: LibraryEntry
    var side: CGFloat? = nil          // nil = fills available width, square
    var iconSize: CGFloat = 18
    var corner: CGFloat = 10

    @State private var thumb: UIImage?
    @State private var sniffed: LibraryFileType?    // refined by content sniffing (unknown extensions)

    private var fileType: LibraryFileType { sniffed ?? LibraryFileType.quick(entry.url) }

    var body: some View {
        if entry.isDirectory { folderTile } else { fileTile }
    }

    private var frame: some View {
        Group {
            if let side {
                Color.clear.frame(width: side, height: side)
            } else {
                Color.clear.aspectRatio(1, contentMode: .fit)
            }
        }
    }

    private var folderTile: some View {
        frame.overlay {
            GeometryReader { g in
                OrbitFolderIcon(tint: entry.tint, symbol: entry.folderGlyph,
                                side: min(g.size.width, g.size.height))
                    .frame(width: g.size.width, height: g.size.height)
            }
        }
    }

    private var fileTile: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        return frame
            .overlay {
                if let thumb {
                    ZStack {
                        Color.clear
                            .overlay { Image(uiImage: thumb).resizable().scaledToFill() }
                            .clipped()
                        if entry.kind == .video {
                            Image(systemName: "play.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white)
                                .padding(7)
                                .background(Color.black.opacity(0.45), in: Circle())
                        }
                    }
                    .clipShape(shape)
                } else {
                    GeometryReader { g in
                        OrbitTypeIcon(type: fileType, side: min(g.size.width, g.size.height))
                            .frame(width: g.size.width, height: g.size.height)
                    }
                }
            }
            .task(id: entry.url) {
                if entry.kind == .image {
                    thumb = await LibraryThumb.load(entry.url, maxPixel: 360)
                } else if LibraryMediaThumb.supports(entry.url) {
                    thumb = await LibraryMediaThumb.load(entry.url, maxPixel: 360)
                }
                if thumb == nil, LibraryFileType.quick(entry.url) == .binary {
                    let u = entry.url
                    let t = await Task.detached(priority: .utility) { LibraryFileDetector.info(for: u).type }.value
                    if t != .binary { sniffed = t }
                }
            }
    }
}

// MARK: - Background (custom image from Settings)

/// Uses the custom background image chosen in Settings > Appearance when
/// "Show on File Manager" is on; otherwise the normal Library background.
struct LibraryScreenBackground: ViewModifier {
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @AppStorage("settings.showBackgroundOnFileManager") private var showOnFileManager = true

    func body(content: Content) -> some View {
        if showOnFileManager, let image = settingsStore.backgroundImage {
            // Cards and rows turn slightly see-through so the image shows behind them.
            content
                .environment(\.libraryCardOpacity, 0.72)
                .background { AppHeaderTheme.backgroundView(image: image) }
        } else {
            content.background {
                ZStack {
                    LibraryBackground()
                    RadialGradient(colors: [LibraryTheme.accent.opacity(0.22), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: 380)
                }
                .ignoresSafeArea()
            }
        }
    }
}

extension View {
    func libraryScreenBackground() -> some View { modifier(LibraryScreenBackground()) }
}
