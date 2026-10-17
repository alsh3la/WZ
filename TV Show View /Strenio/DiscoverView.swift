//
//  DiscoverView.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  DiscoverView.swift
//  Home screen: header, search field, and one poster rail per catalog.
//

import SwiftUI

struct DiscoverView: View {
    @Environment(StreamingHub.self) private var hub
    @Binding var showAddons: Bool
    @State private var discover = DiscoverModel()
    @State private var search = SearchModel()

    var body: some View {
        ZStack {
            AppHeaderTheme.backgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    searchField
                    if search.isActive {
                        SearchResultsView(model: search)
                    } else {
                        if !hub.history.entries.isEmpty { ContinueRail(entries: hub.history.entries) }
                        rails
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: hub.catalogVersion) { await discover.load(force: hub.catalogVersion > 0) }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                AppHeaderTheme.eyebrowText("STREAMING")
                Text("Discover")
                    .font(AppHeaderTheme.largeTitleFont)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            Spacer()
            Button { showAddons = true } label: {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(BS.secondary)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(BS.cardFill))
                    .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add-ons")
        }
        .padding(.horizontal, 16)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(BS.tertiary)
            TextField("", text: $search.query, prompt: Text("Search movies and series").foregroundColor(BS.tertiary))
                .foregroundColor(.white)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !search.query.isEmpty {
                Button { search.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(BS.tertiary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(BS.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var rails: some View {
        if discover.rows.isEmpty && discover.didLoad {
            emptyState
        } else if discover.rows.isEmpty {
            ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 60)
        } else {
            ForEach(discover.rows) { CatalogRail(row: $0) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            BSEmpty(symbol: "puzzlepiece.extension.fill", text: "No add-ons yet, or none have catalogs.")
            Button { showAddons = true } label: {
                Text("Manage Add-ons")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(BS.toggleTint))
            }
            .buttonStyle(.plain)
        }
    }
}
