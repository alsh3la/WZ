//
//  GameBrainNewsView.swift
//  Grim
//
//  GameBrain tab of the Game Hub (pushed from GameHubSection.swift).
//
//  Four tabs on one screen:
//    • News      – articles for the games you follow (filter chips per game)
//    • Games     – a card per followed game (GBGameCard), soonest release first
//    • Wishlist  – games saved for later with the same countdown (no news polling)
//    • Discover  – upcoming releases from IGDB, same card as Games, by date or most hyped
//
//  Related files:
//    • GameBrainComponents.swift      – shared styling + cards
//    • GameBrainGameDetailView.swift  – detail screen + backdrop picker
//    • GameBrainGamesSheet.swift      – search / ID lookup / API keys sheet
//

import SwiftUI

private enum GBDiscoverSort { case date, popular }

private struct GBDiscoverSection: Identifiable {
    let id: String
    var games: [GameBrainGame]
}

private func gbShortPlatform(_ name: String) -> String {
    switch name {
    case "PC (Microsoft Windows)": return "PC"
    case "PlayStation 5":          return "PS5"
    case "PlayStation 4":          return "PS4"
    case "Xbox Series X|S":        return "Xbox Series"
    case "Nintendo Switch":        return "Switch"
    case "Nintendo Switch 2":      return "Switch 2"
    default:                       return name
    }
}

private enum GBTab: String, CaseIterable, Identifiable {
    case news = "News"
    case games = "Games"
    case wishlist = "Wishlist"
    case discover = "Discover"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .news:     return "newspaper.fill"
        case .games:    return "gamecontroller.fill"
        case .wishlist: return "heart.fill"
        case .discover: return "sparkles"
        }
    }
}

// MARK: - Main screen

struct GameBrainNewsView: View {
    let bottomInset: CGFloat

    @ObservedObject private var store = GameBrainNewsStore.shared
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @AppStorage("gb_show_background") private var showBackground = true
    @AppStorage("gb_solid_cards") private var solidCards = false

    @Environment(\.dismiss) private var dismiss
    @State private var tab: GBTab = .news
    @State private var filterID: Int?             // nil = all followed games
    @State private var safariItem: RSSSafariItem?
    @State private var showGames = false
    @State private var discoverSort: GBDiscoverSort = .date
    @State private var platformFilter: String?

    private var backgroundImage: UIImage? {
        showBackground && settingsStore.showBackgroundOnGameHub ? settingsStore.backgroundImage : nil
    }

    private var shownNews: [GameBrainNewsItem] {
        guard let filterID else { return store.latest }
        return store.items(for: filterID)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                header
                tabBar
                switch tab {
                case .news:     newsContent
                case .games:    gamesContent
                case .wishlist: wishlistContent
                case .discover: discoverContent
                }
                statusLine
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, bottomInset + 24)
        }
        .refreshable {
            if tab == .discover {
                await store.refreshDiscover(force: true)
            } else if tab == .wishlist {
                await store.refreshDetails(ids: Set(store.wishlist.map(\.id)), force: true)
            } else {
                await store.refreshAll()
            }
        }
        .background {
            if let image = backgroundImage {
                AppHeaderTheme.backgroundView(image: image)
            } else {
                Color(white: 0.06).ignoresSafeArea()
            }
        }
        .navigationBarBackButtonHidden(true)
        .gbSwipeBack()
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: { GBNavIcon(name: "arrow.left") }
                    .accessibilityLabel("Back")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle(isOn: $showBackground) { Label("Background image", systemImage: "photo") }
                    Toggle(isOn: $solidCards) { Label("Solid cards", systemImage: "rectangle.fill") }
                } label: {
                    GBNavIcon(name: "paintbrush")
                }
                .accessibilityLabel("Appearance")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showGames = true } label: { GBNavIcon(name: "magnifyingglass") }
                    .accessibilityLabel("Find and manage games")
            }
        }
        .navigationDestination(for: GBGameRoute.self) { route in
            GameBrainGameDetailView(gameID: route.id, bottomInset: bottomInset)
        }
        .task { await store.refreshIfDue() }
        .onChange(of: store.trackedGames.map(\.id)) { _, ids in
            if let filterID, !ids.contains(filterID) { self.filterID = nil }
        }
        .onChange(of: tab) { _, new in
            if new == .discover { Task { await store.refreshDiscover() } }
        }
        .onChange(of: store.pendingNewsGameID) { _, id in consumePendingNews(id) }
        .onAppear { consumePendingNews(store.pendingNewsGameID) }
        .sheet(isPresented: $showGames) { GameBrainGamesSheet() }
        .sheet(item: $safariItem) { item in RSSSafariView(url: item.url).ignoresSafeArea() }
    }

    /// A Discover game was just followed: show its news on the News tab.
    private func consumePendingNews(_ id: Int?) {
        guard let id else { return }
        tab = .news
        filterID = id
        store.pendingNewsGameID = nil
    }

    // MARK: Header + tabs

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.5))
                Text("GAME HUB · GAMEBRAIN")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .tracking(1.6)
                    .foregroundColor(.white.opacity(0.45))
            }
            Text("GameBrain")
                .font(.system(size: 28, weight: .bold))
                .foregroundColor(.white)
            Text("\(store.trackedGames.count) followed · \(store.wishlist.count) wishlisted · pull down to refresh")
                .font(.system(size: 12))
                .foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tabBar: some View {
        HStack(spacing: 8) {
            ForEach(GBTab.allCases) { t in
                let on = tab == t
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.snappy(duration: 0.2)) { tab = t }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: t.icon).font(.system(size: 11, weight: .bold))
                        Text(t.rawValue.uppercased())
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .tracking(0.3)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .foregroundColor(on ? .black : .white.opacity(0.55))
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(Capsule().fill(on ? Color.white : Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: News tab

    @ViewBuilder
    private var newsContent: some View {
        if store.hasKey && !store.trackedGames.isEmpty { chips }
        if shownNews.isEmpty {
            emptyState
        } else {
            ForEach(shownNews) { item in
                GBNewsCard(item: item) { safariItem = RSSSafariItem(url: $0) }
            }
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", selected: filterID == nil) { filterID = nil }
                ForEach(store.trackedGames) { game in
                    chip(game.name, selected: filterID == game.id) { filterID = game.id }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.snappy(duration: 0.2)) { action() }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(selected ? .black : .white.opacity(0.85))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    // MARK: Games tab

    @ViewBuilder
    private var gamesContent: some View {
        if !store.hasKey || store.trackedGames.isEmpty {
            emptyState
        } else {
            ForEach(store.sortedByRelease(store.trackedGames)) { game in
                GBGameCard(game: game, newsCount: store.items(for: game.id).count)
            }
        }
    }

    // MARK: Discover tab

    private var discoverList: [GameBrainGame] {
        var list = store.discover.filter {
            switch $0.releaseStatus() {
            case .released, .releasedEarlier: return false
            default: return true
            }
        }
        if let platformFilter { list = list.filter { ($0.platforms ?? []).contains(platformFilter) } }
        func score(_ g: GameBrainGame) -> Int { (g.hypes ?? 0) + (g.follows ?? 0) }
        switch discoverSort {
        case .date:
            list.sort { a, b in
                let da = a.releaseDate ?? .distantFuture, db = b.releaseDate ?? .distantFuture
                if da != db { return da < db }
                return score(a) > score(b)
            }
        case .popular:
            list.sort { score($0) > score($1) }
        }
        return list
    }

    private var discoverPlatforms: [String] {
        var counts: [String: Int] = [:]
        for g in store.discover { for p in g.platforms ?? [] { counts[p, default: 0] += 1 } }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(8).map(\.key)
    }

    /// Consecutive games sharing a release period ("March 2027", "Q4 2026", "2027") under one header.
    private func discoverSections(_ list: [GameBrainGame]) -> [GBDiscoverSection] {
        guard discoverSort == .date else { return [GBDiscoverSection(id: "", games: list)] }
        var out: [GBDiscoverSection] = []
        for g in list {
            let title: String
            switch g.datePrecision ?? .day {
            case .day, .month: title = g.releaseDate?.formatted(.dateTime.month(.wide).year()) ?? "TBA"
            case .quarter, .year: title = g.dateText
            }
            if let last = out.last, last.id == title {
                out[out.count - 1].games.append(g)
            } else {
                out.append(GBDiscoverSection(id: title, games: [g]))
            }
        }
        return out
    }

    @ViewBuilder
    private var discoverContent: some View {
        if !store.hasKey || !store.hasIGDB {
            VStack(spacing: 10) {
                stateIcon("sparkles")
                Text("Connect IGDB")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                Text("Add your free Twitch credentials to see what's coming out, most hyped first.")
                    .font(.system(size: 13)).foregroundColor(.gray)
                    .multilineTextAlignment(.center)
                stateButton(store.hasKey ? "Add IGDB Credentials" : "Add API Key")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 50)
        } else {
            discoverControls
            let list = discoverList
            if list.isEmpty {
                VStack(spacing: 10) {
                    if store.isLoadingDiscover {
                        ProgressView().tint(.white)
                        Text("Loading upcoming releases…")
                            .font(.system(size: 13)).foregroundColor(.gray)
                    } else {
                        stateIcon("sparkles")
                        Text("Nothing to show")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white.opacity(0.85))
                        Text("Pull down to refresh, or clear the platform filter.")
                            .font(.system(size: 13)).foregroundColor(.gray)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
            } else {
                ForEach(discoverSections(list)) { section in
                    if !section.id.isEmpty {
                        Text(section.id.uppercased())
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .tracking(1.6)
                            .foregroundColor(.white.opacity(0.45))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                    }
                    ForEach(section.games) { discoverRow($0) }
                }
            }
        }
    }

    private var discoverControls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                chip("By Date", selected: discoverSort == .date) { discoverSort = .date }
                chip("Most Hyped", selected: discoverSort == .popular) { discoverSort = .popular }
                Spacer(minLength: 0)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("All platforms", selected: platformFilter == nil) { platformFilter = nil }
                    ForEach(discoverPlatforms, id: \.self) { p in
                        chip(gbShortPlatform(p), selected: platformFilter == p) { platformFilter = p }
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func discoverRow(_ game: GameBrainGame) -> some View {
        GBGameCard(game: game, hype: (game.hypes ?? 0) + (game.follows ?? 0))
    }

    /// Poster · title · date · countdown · heart. Used by Wishlist.
    private func compactRow(_ game: GameBrainGame, hype: Int = 0) -> some View {
        HStack(spacing: 10) {
            NavigationLink(value: GBGameRoute(id: game.id)) {
                HStack(spacing: 12) {
                    GBArt(url: gbPoster(game))
                        .frame(width: 56, height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(game.name)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(game.dateText)
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.5))
                            .lineLimit(1)
                        HStack(spacing: 8) {
                            GBCountdownPill(game: game)
                            if hype > 0 {
                                Label("\(hype)", systemImage: "flame.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.white.opacity(0.55))
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            GBHeartButton(game: game)
        }
        .padding(10)
        .background(GBCellFill(radius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    // MARK: Wishlist tab

    @ViewBuilder
    private var wishlistContent: some View {
        if store.wishlist.isEmpty {
            VStack(spacing: 10) {
                stateIcon("heart")
                Text("Your wishlist is empty")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                Text("Tap the heart on any game to track its release date here.")
                    .font(.system(size: 13)).foregroundColor(.gray)
                    .multilineTextAlignment(.center)
                stateButton(store.hasKey ? "Find a Game" : "Add API Key")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 50)
        } else {
            ForEach(store.sortedByRelease(store.wishlist)) { game in
                wishlistRow(game)
            }
        }
    }

    private func wishlistRow(_ game: GameBrainGame) -> some View {
        compactRow(game)
    }

    // MARK: States

    private var emptyState: some View {
        VStack(spacing: 10) {
            if !store.hasKey {
                stateIcon("key.fill")
                Text("Add your GameBrain API key")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                Text("Get a key at gamebrain.co/api, then follow the games you care about.")
                    .font(.system(size: 13)).foregroundColor(.gray)
                    .multilineTextAlignment(.center)
                stateButton("Add API Key")
            } else if store.trackedGames.isEmpty {
                stateIcon("gamecontroller")
                Text("Follow a game")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                Text("Search by name or look up a GameBrain game ID to see its news and release date here.")
                    .font(.system(size: 13)).foregroundColor(.gray)
                    .multilineTextAlignment(.center)
                stateButton("Find a Game")
            } else if store.isRefreshing {
                ProgressView().tint(.white)
                Text("Loading news…")
                    .font(.system(size: 13)).foregroundColor(.gray)
            } else {
                stateIcon("newspaper")
                Text("No news yet")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                Text("Pull down to refresh.")
                    .font(.system(size: 13)).foregroundColor(.gray)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
    }

    private func stateIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 32, weight: .light))
            .foregroundColor(.gray.opacity(0.6))
    }

    private func stateButton(_ title: String) -> some View {
        Button { showGames = true } label: {
            Text(title)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundColor(.black)
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                .background(Capsule().fill(gbAccent))
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }

    @ViewBuilder
    private var statusLine: some View {
        if let error = store.lastError {
            Text(error.localizedDescription)
                .font(.system(size: 11)).foregroundColor(.red.opacity(0.85))
                .multilineTextAlignment(.center)
        } else if tab == .discover, let t = store.discoverUpdated, !store.discover.isEmpty {
            Text("Updated " + t.formatted(date: .abbreviated, time: .shortened))
                .font(.system(size: 11)).foregroundColor(.gray)
        } else if tab == .news, !store.failedNames.isEmpty {
            Text("Couldn't load: " + store.failedNames.joined(separator: ", "))
                .font(.system(size: 11)).foregroundColor(.red.opacity(0.85))
                .multilineTextAlignment(.center)
        } else if tab == .news, let last = store.lastRefresh, !shownNews.isEmpty {
            Text("Updated " + last.formatted(date: .abbreviated, time: .shortened))
                .font(.system(size: 11)).foregroundColor(.gray)
        }
    }
}
