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
    @Environment(\.streamBottomInset) private var bottomInset   // floating tab bar height
    @Binding var showAddons: Bool
    @State private var discover = DiscoverModel()
    @State private var search = SearchModel()
    @State private var showAPIs = false
    @State private var showTrakt = false   // Trakt settings sheet
    @FocusState private var searchFocused: Bool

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
                .padding(.bottom, 40 + bottomInset)   // last rail scrolls clear of the tab bar
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable {   // pull down: re-check add-on manifests, then reload every rail
                _ = await hub.client.refreshAddons()
                await discover.load(force: true)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: hub.catalogVersion) { await discover.load(force: hub.catalogVersion > 0) }
        .sheet(isPresented: $showAPIs) { OMDBKeySheet() }
        .sheet(isPresented: $showTrakt) {
            NavigationStack { TraktSettingsView(isModal: true) }
        }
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
            HStack(spacing: 10) {
                NavigationLink(value: LibraryRoute()) {
                    headerIcon("heart.fill", tinted: !hub.favorites.entries.isEmpty)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("My Private Library")

                Button { showAddons = true } label: {
                    headerIcon("puzzlepiece.extension.fill", tinted: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add-ons")

                // Trakt: sync, watchlist, history and scrobbling. Tinted once an account is connected.
                Button { showTrakt = true } label: {
                    headerIcon("arrow.triangle.2.circlepath", tinted: TraktAuthManager.shared.isConnected)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Trakt")

                // Same sheet PosterView.swift uses for its API key setup (OMDB, TMDB, TVMaze).
                Button { showAPIs = true } label: {
                    headerIcon("key.fill", tinted: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("API Keys")
            }
        }
        .padding(.horizontal, 16)
    }

    /// Round header button; the library heart picks up the accent color once it has titles.
    private func headerIcon(_ symbol: String, tinted: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .foregroundColor(tinted ? AccentThemeManager.shared.current.soft : BS.secondary)
            .frame(width: 44, height: 44)
            .background(Circle().fill(BS.cardFill))
            .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(BS.tertiary)
            TextField("", text: $search.query, prompt: Text("Search movies and series").foregroundColor(BS.tertiary))
                .foregroundColor(.white)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused($searchFocused)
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
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(searchFocused ? Color.white.opacity(0.4) : BS.cardStroke, lineWidth: 1))
        .animation(.easeOut(duration: 0.18), value: searchFocused)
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
