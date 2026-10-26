//
//  LibraryThumb.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  LibraryTile.swift
//  Library tab: thumbnails, tile view, custom screen background.
//
//  Part of the Library tab split (FileManager.swift, LibraryTile.swift,
//  LibraryFolderView.swift, LibraryMovePicker.swift).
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

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        Group {
            if let side {
                Color.clear.frame(width: side, height: side)
            } else {
                Color.clear.aspectRatio(1, contentMode: .fit)
            }
        }
        .overlay {
            ZStack {
                Rectangle().fill(entry.tileGradient)
                if let thumb {
                    Image(uiImage: thumb).resizable().scaledToFill()
                    if entry.kind == .video {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .padding(7)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                } else {
                    Image(systemName: entry.icon)
                        .font(.system(size: iconSize, weight: .medium))
                        .foregroundColor(entry.tint)
                }
            }
        }
        .clipShape(shape)
        .overlay {
            // outline only on icon tiles; real artwork / thumbnails stay clean
            if thumb == nil { shape.stroke(entry.tint.opacity(0.22), lineWidth: 1) }
        }
        .task(id: entry.url) {
            if entry.kind == .image {
                thumb = await LibraryThumb.load(entry.url, maxPixel: 360)
            } else if LibraryMediaThumb.supports(entry.url) {
                thumb = await LibraryMediaThumb.load(entry.url, maxPixel: 360)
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
