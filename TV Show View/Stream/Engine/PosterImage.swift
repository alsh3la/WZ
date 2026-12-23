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
    /// Given for a title's own poster: when `url` is missing or dead, the add-on's current one is used instead.
    let item: CatalogItem?

    @State private var image: UIImage?
    @State private var failed = false
    /// The `url` that `image` was loaded for (it may show the add-on's newer poster).
    @State private var loadedFor: URL?

    init(url: URL?, title: String, item: CatalogItem? = nil) {
        self.url = url
        self.title = title
        self.item = item
        let ready = url.flatMap { PosterMemory.image(for: $0) }
        _image = State(initialValue: ready)
        _loadedFor = State(initialValue: ready == nil ? nil : url)
    }

    private struct LoadKey: Equatable { let url: URL?; let fresh: URL? }
    /// Changes when the title page learns a poster, so a bare card behind it fills in.
    private var loadKey: LoadKey { LoadKey(url: url, fresh: item.flatMap { PosterFinder.shared.known($0.id) }) }

    var body: some View {
        Rectangle()
            .fill(BS.cardFill)
            .overlay { content.allowsHitTesting(false) }   // a scaledToFill image overflows its frame; it must not catch taps
            .clipped()
            .contentShape(Rectangle())
            .accessibilityHidden(true)   // decorative; the title text next to it is what VoiceOver reads
            .task(id: loadKey) { await load() }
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

    /// The card's own link, then the one the title page last saw, then the add-on is asked.
    private func load() async {
        if image != nil, loadedFor == url { return }   // already showing this title's poster
        image = nil
        failed = false
        if let url, await show(url) { return }
        guard !Task.isCancelled else { return }
        failed = true                                  // the letter, until something better is found
        guard let item else { return }
        let known = PosterFinder.shared.known(item.id)
        if let known, known != url, await show(known) { return }
        guard !Task.isCancelled else { return }
        if let found = await PosterFinder.shared.find(item), found != url, found != known, !Task.isCancelled {
            _ = await show(found)
        }
    }

    /// Memory first (instant), then PosterLoader (disk, then network). False when the picture can't be loaded.
    private func show(_ link: URL) async -> Bool {
        if let hit = PosterMemory.image(for: link) {
            image = hit; failed = false; loadedFor = url
            return true
        }
        let loaded = await PosterLoader.load(link.absoluteString)
        guard !Task.isCancelled, let loaded else { return false }
        PosterMemory.store(loaded, for: link)
        loadedFor = url
        withAnimation(.easeOut(duration: 0.25)) { image = loaded; failed = false }
        return true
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
            PosterImage(url: hub.posters.url(for: item.id) ?? item.poster, title: item.name, item: item)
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
