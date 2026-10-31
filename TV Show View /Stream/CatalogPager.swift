//
//  CatalogPager.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  CatalogGridView.swift
//  Full catalog as an infinite-scrolling poster grid with genre chips.
//

import SwiftUI

@MainActor
@Observable
final class CatalogPager {
    let ref: CatalogRef
    private(set) var items: [CatalogItem] = []
    private(set) var isLoading = false
    private(set) var reachedEnd = false
    private(set) var genre: String?

    private let client: QrmziClient
    @ObservationIgnored private var generation = 0

    init(ref: CatalogRef, client: QrmziClient = .shared) {
        self.ref = ref
        self.client = client
    }

    func loadMore() async {
        guard !isLoading, !reachedEnd else { return }
        isLoading = true
        let token = generation
        let page: [CatalogItem]
        do { page = try await client.items(in: ref, skip: items.count, genre: genre) }
        catch {   // cancelled or failed: not the end of the catalog
            if token == generation { isLoading = false }
            return
        }
        guard token == generation else { return }   // genre changed mid-flight
        let known = Set(items.map(\.id))
        let fresh = page.filter { !known.contains($0.id) }
        items += fresh
        if fresh.isEmpty || !ref.supportsSkip { reachedEnd = true }
        isLoading = false
    }

    func select(genre: String?) async {
        guard genre != self.genre else { return }
        generation += 1
        self.genre = genre
        items = []
        reachedEnd = false
        isLoading = false
        await loadMore()
    }
}

struct CatalogGridView: View {
    let ref: CatalogRef
    @Environment(\.dismiss) private var dismiss
    @Environment(\.streamBottomInset) private var bottomInset   // floating tab bar height
    @State private var pager: CatalogPager

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 12)]

    init(ref: CatalogRef) {
        self.ref = ref
        _pager = State(initialValue: CatalogPager(ref: ref))
    }

    var body: some View {
        BSScreen(
            eyebrow: "\(ref.addonName.uppercased()) · \(ref.type.uppercased())",
            title: ref.title,
            onBack: { dismiss() }
        ) {
            if !ref.genres.isEmpty { genreChips }
            grid
            if pager.isLoading {
                ProgressView().tint(.white).frame(maxWidth: .infinity)
            } else if pager.items.isEmpty {
                BSEmpty(symbol: "film", text: "Nothing here")
            }
            Color.clear.frame(height: bottomInset)   // last row scrolls clear of the tab bar
        }
        .swipeBack()
        .task { if pager.items.isEmpty { await pager.loadMore() } }
    }

    private var genreChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ChipButton(title: "All", isSelected: pager.genre == nil) { Task { await pager.select(genre: nil) } }
                ForEach(ref.genres, id: \.self) { genre in
                    ChipButton(title: genre, isSelected: pager.genre == genre) { Task { await pager.select(genre: genre) } }
                }
            }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(pager.items) { item in
                NavigationLink(value: item) { PosterCard(item: item) }
                    .buttonStyle(CardPressStyle())
                    .onAppear {
                        if item.id == pager.items.last?.id { Task { await pager.loadMore() } }
                    }
            }
        }
    }
}
