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
    @State private var typeFilter: String?
    @State private var addonFilter: String?

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 12)]

    var body: some View {
        Group {
            if model.isSearching && model.results.isEmpty {
                ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 40)
            } else if model.results.isEmpty {
                BSEmpty(symbol: "magnifyingglass", text: "No results")
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    chips
                    let shown = filtered
                    if shown.isEmpty {
                        BSEmpty(symbol: "line.3.horizontal.decrease.circle", text: "No results for this filter")
                    } else {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(shown) { item in
                                NavigationLink(value: item) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        PosterCard(item: item)
                                        Text(item.addonName)
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundColor(BS.tertiary)
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
        }
    }

    private var types: [String] {
        var seen = Set<String>()
        return model.results.map(\.type).filter { seen.insert($0).inserted }
    }

    private var addons: [String] {
        var seen = Set<String>()
        return model.results.map(\.addonName).filter { seen.insert($0).inserted }
    }

    private var filtered: [CatalogItem] {
        model.results.filter { (typeFilter == nil || $0.type == typeFilter) && (addonFilter == nil || $0.addonName == addonFilter) }
    }

    @ViewBuilder private var chips: some View {
        if types.count > 1 || addons.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ChipButton(title: "All", isSelected: typeFilter == nil && addonFilter == nil) { typeFilter = nil; addonFilter = nil }
                    if types.count > 1 {
                        ForEach(types, id: \.self) { t in
                            ChipButton(title: t.capitalized, isSelected: typeFilter == t) { typeFilter = typeFilter == t ? nil : t }
                        }
                    }
                    if addons.count > 1 {
                        ForEach(addons, id: \.self) { a in
                            ChipButton(title: a, isSelected: addonFilter == a) { addonFilter = addonFilter == a ? nil : a }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}
