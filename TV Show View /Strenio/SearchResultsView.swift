//
//  SearchResultsView.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  SearchResultsView.swift
//  Poster grid for the search field on Discover.
//

import SwiftUI

struct SearchResultsView: View {
    let model: SearchModel

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 12)]

    var body: some View {
        Group {
            if model.isSearching && model.results.isEmpty {
                ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 40)
            } else if model.results.isEmpty {
                BSEmpty(symbol: "magnifyingglass", text: "No results")
            } else {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(model.results) { item in
                        NavigationLink(value: item) { PosterCard(item: item) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}
