//
//  RelatedTitlesRail.swift
//  Grim
//
//  "More Like This" rail for the movie / series title page: TMDB recommendations (topped up with similar titles).
//  Each card opens the suggested title like any catalog item (same NavigationLink(value:) as Discover),
//  so it gets its own title page, Play button, backdrop and, again, its own suggestions.
//
//  Needs the TMDB key (Discover › API Keys). Without one a short hint is shown instead.
//

import SwiftUI

struct RelatedTitlesRail: View {
    /// The title whose page is open. Suggestions are opened through the same add-on (the client falls back to
    /// any other add-on that serves meta for the id when this one doesn't).
    let item: CatalogItem
    let title: String
    let imdbID: String?
    /// "2014" or "2014–2019"; only the first 4 digits are used, to tell remakes apart.
    let releaseInfo: String?
    /// true: TMDB tv recommendations (series); false: movies.
    var isSeries = false

    @ObservedObject private var tmdb = TMDBStore.shared
    @State private var hits: [TMDBStore.RelatedHit] = []
    @State private var isLoading = false
    @State private var didLoad = false
    @State private var message: String?

    private var year: String? {
        guard let r = releaseInfo, r.count >= 4 else { return nil }
        let y = String(r.prefix(4))
        return y.allSatisfy(\.isNumber) ? y : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("More Like This")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 4)
            content
        }
        .task(id: "\(tmdb.generation)|\(item.id)") { await load() }
    }

    @ViewBuilder private var content: some View {
        if !tmdb.hasKey {
            hint("Add your TMDB key in Discover › API Keys to see related titles.")
        } else if isLoading && hits.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<5, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(BS.cardFill)
                                .frame(width: 110, height: 165)
                                .shimmering()
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            Capsule().fill(BS.cardFill).frame(width: 78, height: 10)
                        }
                        .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.horizontal, -16)
            .scrollDisabled(true)
        } else if hits.isEmpty {
            if let message { hint(message) } else if didLoad { hint("No related titles found.") }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(hits) { hit in
                        NavigationLink(value: catalogItem(for: hit)) { card(hit) }
                            .buttonStyle(CardPressStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.horizontal, -16)   // bleed to the screen edges; the page itself is inset by 16
        }
    }

    /// PosterCard shows the poster + name and brings the long-press "Change Poster" menu with it.
    private func card(_ hit: TMDBStore.RelatedHit) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            PosterCard(item: catalogItem(for: hit), width: 110)
            if let year = hit.year {
                Text(year)
                    .font(.system(size: 11))
                    .foregroundColor(BS.tertiary)
            }
        }
        .frame(width: 110, alignment: .leading)
    }

    private func catalogItem(for hit: TMDBStore.RelatedHit) -> CatalogItem {
        CatalogItem(itemID: hit.imdbID, type: item.type, name: hit.title, poster: hit.posterURL,
                    addonID: item.addonID, addonName: item.addonName)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(BS.tertiary)
            .padding(.horizontal, 4)
    }

    private func load() async {
        guard tmdb.hasKey else { hits = []; message = nil; didLoad = false; return }
        isLoading = true
        message = nil
        let result = await tmdb.related(showKey: item.itemID, title: title, imdbID: imdbID, year: year, isSeries: isSeries)
        guard !Task.isCancelled else { return }
        hits = result.hits
        message = result.error
        isLoading = false
        didLoad = true
    }
}
