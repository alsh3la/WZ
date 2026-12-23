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
    /// Trial designs: a short title of its own, without the add-on line under it.
    var shortTitle: String? = nil
    var onRetry: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(shortTitle ?? row.ref.title)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if shortTitle == nil {
                        Text("\(row.ref.addonName) · \(row.ref.type.capitalized)")
                            .font(.system(size: 12))
                            .foregroundColor(BS.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if row.error != nil, !row.items.isEmpty {   // showing the saved copy
                    Button(action: onRetry) {
                        Label("Saved copy", systemImage: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.orange)
                    }
                    .buttonStyle(.plain)
                }
                NavigationLink(value: row.ref) {
                    Text("See All")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(BS.link)
                }
            }
            .padding(.horizontal, 16)

            if let error = row.error, row.items.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Couldn't load").font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
                        Text("\(row.ref.addonName) · \(error)").font(.system(size: 12)).foregroundColor(BS.tertiary).lineLimit(1)
                    }
                    Spacer()
                    Button(action: onRetry) {
                        Text("Retry")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(Capsule().fill(BS.toggleTint))
                    }
                    .buttonStyle(.plain)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(BS.cardFill))
                .padding(.horizontal, 16)
            } else {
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
                        NavigationLink(value: item) { PosterCard(item: shortTitle == nil ? item : item.displayCopy, width: 118) }
                            .buttonStyle(CardPressStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
            }
        }
    }
}
