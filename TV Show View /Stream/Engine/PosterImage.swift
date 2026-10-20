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

struct PosterImage: View {
    let url: URL?
    let title: String

    var body: some View {
        Rectangle()
            .fill(BS.cardFill)
            .overlay { content.allowsHitTesting(false) }   // a scaledToFill image overflows its frame; it must not catch taps
            .clipped()
            .contentShape(Rectangle())
    }

    @ViewBuilder private var content: some View {
        if let url {
            AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFill()
                case .failure: placeholder
                default: Color.white.opacity(0.04)
                }
            }
        } else {
            placeholder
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PosterImage(url: hub.posters.url(for: item.id) ?? item.poster, title: item.name)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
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
