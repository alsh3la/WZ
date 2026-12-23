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
    @FocusState private var searchFocused: Bool

    // Trial designs (DiscoverDesigns.swift). `.current` is the screen as it always was.
    @AppStorage(DiscoverDesign.storageKey) private var design = DiscoverDesign.current
    @State private var starter = ContinueStarter()
    @State private var searchOpen = false
    @State private var selectedRow: String?
    @State private var stageDeck: String?
    @State private var stageCentered: String?
    @State private var screenHeight: CGFloat = 700

    var body: some View {
        ZStack {
            AppHeaderTheme.backgroundView()
            if design == .stage, !search.isActive { stageBackdrop }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if design == .current { header } else { trialHeader }
                    if design == .current || searchOpen || search.isActive { searchField }
                    if search.isActive {
                        SearchResultsView(model: search)
                    } else if design != .current {
                        trialContent
                    } else {
                        if !hub.history.entries.isEmpty { ContinueRail(entries: hub.history.entries) }
                        TVCalUpcomingRail()   // favorites airing in the next 7 days (Trakt / TVMaze); hidden when empty
                        rails
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 40 + bottomInset + (showsDock ? ContinueDock.height : 0))   // last rail scrolls clear of the tab bar
            }
            .id(design)
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable {   // pull down: reload rails now; manifests re-check in the background
                let client = hub.client
                Task { @MainActor in
                    if !(await client.refreshAddons()).isEmpty { hub.catalogVersion += 1 }
                }
                await discover.refresh()   // returns when the first rail has content, not when the slowest add-on answers
            }
            if showsDock {
                VStack {
                    Spacer()
                    ContinueDock(entries: hub.history.entries, starter: starter)
                        .padding(.bottom, 10 + bottomInset)
                }
                .ignoresSafeArea(.keyboard)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { screenHeight = $0 }
        .onDisappear { starter.cancel() }
        .alert("Couldn't start \(starter.failedName ?? "this title")",
               isPresented: Binding(get: { starter.failedName != nil }, set: { if !$0 { starter.failedName = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Its add-on didn't answer. Tap the poster to open the title and try from there.")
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

                // Trakt and API keys share one menu. Tinted once a Trakt account is connected.
                Menu {
                    settingsItems
                } label: {
                    headerIcon("gearshape.fill", tinted: TraktAuthManager.shared.isConnected)
                }
                .accessibilityLabel("Settings")
            }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var settingsItems: some View {
        Button { showTrakt = true } label: { Label("Trakt", systemImage: "arrow.triangle.2.circlepath") }
        Button { showAPIs = true } label: { Label("API Keys", systemImage: "key.fill") }
        Button { showMetadata = true } label: { Label("Metadata", systemImage: "film") }
        Button { showStorage = true } label: { Label("Storage", systemImage: "internaldrive") }
        Divider()
        Picker(selection: $design) {
            ForEach(DiscoverDesign.allCases) { d in Label(d.title, systemImage: d.symbol).tag(d) }
        } label: {
            Label("Discover Design", systemImage: "paintbrush")
        }
        .pickerStyle(.menu)
    }

    // MARK: Trial designs

    private var showsDock: Bool { design == .wall && !search.isActive && !searchFocused && !hub.history.entries.isEmpty }

    /// Search is an icon, and the add-ons button moves into the settings menu.
    private var trialHeader: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                AppHeaderTheme.eyebrowText("STREAMING")
                Text("Discover")
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            Spacer()
            HStack(spacing: 8) {
                Button { toggleSearch() } label: { headerIcon("magnifyingglass", tinted: searchOpen || search.isActive) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Search")
                NavigationLink(value: LibraryRoute()) {
                    headerIcon("heart.fill", tinted: !hub.favorites.entries.isEmpty)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("My Private Library")
                Menu {
                    Button { showAddons = true } label: { Label("Add-ons", systemImage: "puzzlepiece.extension") }
                    settingsItems
                } label: {
                    headerIcon("ellipsis", tinted: TraktAuthManager.shared.isConnected)
                }
                .accessibilityLabel("Add-ons and settings")
            }
        }
        .padding(.horizontal, 16)
    }

    private func toggleSearch() {
        if searchOpen || search.isActive {
            search.query = ""
            searchFocused = false
            withAnimation(.easeOut(duration: 0.2)) { searchOpen = false }
        } else {
            withAnimation(.easeOut(duration: 0.2)) { searchOpen = true }
            searchFocused = true
        }
    }

    @ViewBuilder private var trialContent: some View {
        let entries = hub.history.entries
        if design == .stage {
            if !entries.isEmpty || discover.rows.contains(where: { !$0.items.isEmpty }) {
                StageView(entries: entries, rows: discover.rows, starter: starter, deckID: $stageDeck,
                          centered: $stageCentered, posterWidth: stagePosterWidth)
            } else {
                rails
            }
        } else {
            if design == .resume, !entries.isEmpty { ResumeHero(entries: entries, starter: starter) }
            TVCalUpcomingRail()
            if discover.rows.isEmpty {
                rails   // loading, or no add-ons yet
            } else {
                if !discover.unreachable.isEmpty { offlineBanner }
                CatalogChips(rows: discover.rows, selected: $selectedRow)
                trialCatalogs
            }
        }
    }

    @ViewBuilder private var trialCatalogs: some View {
        if let row = discover.rows.first(where: { $0.id == selectedRow }) {
            if row.items.isEmpty {
                CatalogRail(row: row) { Task { await discover.retry(row.id) } }   // its loading / error states
            } else {
                PosterGrid(items: row.items, more: row.ref)
            }
        } else if design == .wall, discover.rows.contains(where: { !$0.items.isEmpty }) {
            PosterGrid(items: PosterGrid.merged(discover.rows))
        } else {
            ForEach(discover.rows) { row in
                CatalogRail(row: row, shortTitle: DiscoverText.label(row, among: discover.rows)) {
                    Task { await discover.retry(row.id) }
                }
            }
        }
    }

    /// As big as fits above the title, the button and the tab bar.
    private var stagePosterWidth: CGFloat { min(max((screenHeight - bottomInset - 330) / 1.5, 170), 270) }

    private var stageBackdrop: some View {
        let deck = StageView.deck(stageDeck, entries: hub.history.entries, rows: discover.rows)
        let current = deck.first { $0.id == stageCentered } ?? deck.first
        let url = current.flatMap { hub.posters.url(for: $0.id) ?? $0.poster }
        return BlurredPoster(url: url, title: "", radius: 46, dim: 0.6)
            .id(url)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.35), value: url)
            .ignoresSafeArea()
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
