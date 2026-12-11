//
//  PosterImage.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  PosterCard.swift
//  Poster artwork with a lettered placeholder, and the poster + title card.
//

import SwiftUI
import UIKit

/// Decoded posters kept in memory so a lazy rail that recreates a cell shows the image on its first frame.
enum PosterMemory {
    private static let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 300
        return c
    }()
    static func image(for url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }
    static func store(_ image: UIImage, for url: URL) { cache.setObject(image, forKey: url as NSURL) }
}

struct PosterImage: View {
    let url: URL?
    let title: String

    @State private var image: UIImage?
    @State private var failed = false

    init(url: URL?, title: String) {
        self.url = url
        self.title = title
        _image = State(initialValue: url.flatMap { PosterMemory.image(for: $0) })
    }

    var body: some View {
        Rectangle()
            .fill(BS.cardFill)
            .overlay { content.allowsHitTesting(false) }   // a scaledToFill image overflows its frame; it must not catch taps
            .clipped()
            .contentShape(Rectangle())
            .accessibilityHidden(true)   // decorative; the title text next to it is what VoiceOver reads
            .task(id: url) { await load() }
    }

    @ViewBuilder private var content: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFill()
        } else if url == nil || failed {
            placeholder
        } else {
            Color.white.opacity(0.04).shimmering()
        }
    }

    /// Memory first (instant), then PosterLoader (disk, then network).
    private func load() async {
        guard let url else { image = nil; failed = false; return }
        if let hit = PosterMemory.image(for: url) { image = hit; failed = false; return }
        image = nil
        failed = false
        let loaded = await PosterLoader.load(url.absoluteString)
        guard !Task.isCancelled else { return }
        if let loaded {
            PosterMemory.store(loaded, for: url)
            withAnimation(.easeOut(duration: 0.25)) { image = loaded }
        } else {
            failed = true
        }
    }

    private var placeholder: some View {
        Text(String(title.first ?? "•").uppercased())
            .font(.system(size: 34, weight: .heavy, design: .rounded))
            .foregroundStyle(LinearGradient(colors: AppHeaderTheme.eyebrowGradient,
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

struct PosterCard: View {
    @Environment(StreamingHub.self) private var hub
    let item: CatalogItem
    /// nil fills the available width (grids); a value fixes it (rails).
    var width: CGFloat? = nil
    /// false where the caller builds its own long-press menu (My Library).
    var menu = true
    /// Optional chip drawn flush in the poster's bottom-right corner (My Library's unwatched count).
    var cornerOverlay: AnyView? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PosterImage(url: hub.posters.url(for: item.id) ?? item.poster, title: item.name)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) { cornerOverlay }   // before the clip, so the poster rounds its corner
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
            Text(item.name)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .modifier(PosterMenuModifier(item: item, enabled: menu))
    }
}
