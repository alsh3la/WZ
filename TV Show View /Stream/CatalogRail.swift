//
//  CatalogRail.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  CatalogRail.swift
//  One horizontal poster rail with a "See All" link.
//

import SwiftUI

struct CatalogRail: View {
    let row: DiscoverModel.Row

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.ref.title)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text("\(row.ref.addonName) · \(row.ref.type.capitalized)")
                        .font(.system(size: 12))
                        .foregroundColor(BS.tertiary)
                        .lineLimit(1)
                }
                Spacer()
                NavigationLink(value: row.ref) {
                    Text("See All")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(BS.link)
                }
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    if row.isLoading && row.items.isEmpty {
                        ForEach(0..<6, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 8) {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(BS.cardFill)
                                    .frame(width: 118, height: 177)
                                    .shimmering()
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                Capsule().fill(BS.cardFill).frame(width: 84, height: 10)
                            }
                            .accessibilityHidden(true)
                        }
                    }
                    ForEach(row.items) { item in
                        NavigationLink(value: item) { PosterCard(item: item, width: 118) }
                            .buttonStyle(CardPressStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}
