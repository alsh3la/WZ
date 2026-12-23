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
    /// The old OMDB / TMDB sheet, kept for any non-key settings it holds. Its key fields move to API Manager.
    @State private var showMetadata = false
    @State private var showTrakt = false   // Trakt settings sheet
    @State private var showStorage = false
    @State private var searchOpen = false   // the field slides open from the header's search button
    @FocusState private var searchFocused: Bool

    var body: some View {
        ZStack {
            AppHeaderTheme.backgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    if searchOpen { searchField }
                    if search.isActive {
                        SearchResultsView(model: search)
                    } else {
                        if !hub.history.entries.isEmpty { ContinueRail(entries: hub.history.entries) }
                        TVCalUpcomingRail()   // favorites airing in the next 7 days (Trakt / TVMaze); hidden when empty
                        rails
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 40 + bottomInset)   // last rail scrolls clear of the tab bar
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable {   // pull down: reload rails now; manifests re-check in the background
                let client = hub.client
                Task { @MainActor in
                    if !(await client.refreshAddons()).isEmpty { hub.catalogVersion += 1 }
                }
                await discover.refresh()   // returns when the first rail has content, not when the slowest add-on answers
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: hub.catalogVersion) { await discover.load(force: hub.catalogVersion > 0) }
        .task(id: hub.continueSignature) { await hub.matchContinueWatching() }   // same show twice = one card
        .sheet(isPresented: $showAPIs) { APIManagerSheet(initial: nil) }   // keys live in API Manager (OD-21)
        .sheet(isPresented: $showMetadata) { OMDBKeySheet() }
        .sheet(isPresented: $showTrakt) {
            NavigationStack { TraktSettingsView(isModal: true) }
        }
        .sheet(isPresented: $showStorage) { StorageSettingsView() }   // has its own Done button (BSScreen)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 0) {   // four buttons fit next to the full-size title
            VStack(alignment: .leading, spacing: 4) {
                AppHeaderTheme.eyebrowText("STREAMING")
                Text("Discover")
                    .font(AppHeaderTheme.largeTitleFont)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            Spacer()
            HStack(spacing: 6) {
                Button { toggleSearch() } label: { headerIcon("magnifyingglass", tinted: searchOpen) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(searchOpen ? "Close search" : "Search")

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

                // Trakt and API keys share one menu. Tinted once a Trakt account is connected.
                Menu {
                    Button { showTrakt = true } label: { Label("Trakt", systemImage: "arrow.triangle.2.circlepath") }
                    Button { showAPIs = true } label: { Label("API Keys", systemImage: "key.fill") }
                    Button { showMetadata = true } label: { Label("Metadata", systemImage: "film") }
                    Button { showStorage = true } label: { Label("Storage", systemImage: "internaldrive") }
                } label: {
                    headerIcon("gearshape.fill", tinted: TraktAuthManager.shared.isConnected)
                }
                .accessibilityLabel("Settings")
            }
        }
        .padding(.horizontal, 16)
    }

    /// Opens the field with the keyboard up; closing it also clears the search.
    private func toggleSearch() {
        if searchOpen {
            search.query = ""
            searchFocused = false
            withAnimation(.easeOut(duration: 0.2)) { searchOpen = false }
        } else {
            withAnimation(.easeOut(duration: 0.2)) { searchOpen = true }
            searchFocused = true
        }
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
            if !discover.unreachable.isEmpty { offlineBanner }
            ForEach(discover.rows) { row in
                CatalogRail(row: row) { Task { await discover.retry(row.id) } }
            }
        }
    }

    private var offlineBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark").foregroundColor(.orange)
            Text(discover.unreachable.count == 1
                 ? "\(discover.unreachable[0]) didn't respond"
                 : "\(discover.unreachable.count) add-ons didn't respond")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(1)
            Spacer()
            Button("Retry") { Task { await discover.refresh() } }
                .font(.system(size: 13, weight: .semibold))
            Button("Manage") { showAddons = true }
                .font(.system(size: 13, weight: .semibold))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(BS.cardFill))
        .padding(.horizontal, 16)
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
