import SwiftUI
import UIKit

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: UIFont Extension
// MARK: - ═════════════════════════════════════════════════════════════════════

extension UIFont {
    /// Returns a rounded system font (matching SwiftUI's .rounded design)
    static func roundedSystemFont(ofSize size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let systemFont = UIFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = systemFont.fontDescriptor.withDesign(.rounded) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return systemFont
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinDisplayItem
// MARK: - ═════════════════════════════════════════════════════════════════════

struct JellyfinDisplayItem: Identifiable {
    var id: String { jellyfinItem.id }
    let jellyfinItem: JellyfinItem
    let imageURL:     URL?
    var typeLabel:    String {
        jellyfinItem.type.uppercased()
    }
    var subtitle: String {
        if let s = jellyfinItem.parentIndexNumber,
           let e = jellyfinItem.indexNumber {
            return "S\(s) E\(e)"
        }
        return jellyfinItem.year.map { String($0) } ?? ""
    }

    // ── Watch History helpers ────────────────────────────────────────────────

    /// 0...1 playback progress. Nil when there's no in-progress position.
    var progressFraction: Double? {
        if let pct = jellyfinItem.playedPercentage, pct > 0 {
            return min(max(pct / 100.0, 0), 1)
        }
        if let pos = jellyfinItem.playbackPositionTicks, pos > 0,
           let total = jellyfinItem.runtimeTicks, total > 0 {
            return min(max(Double(pos) / Double(total), 0), 1)
        }
        return nil
    }

    /// "23 min left" style label, derived from the resume position.
    var remainingLabel: String? {
        guard let pos = jellyfinItem.playbackPositionTicks,
              let total = jellyfinItem.runtimeTicks,
              total > pos
        else { return nil }

        let minutes = Int((total - pos) / 10_000_000 / 60)
        if minutes < 1  { return "< 1 min left" }
        if minutes < 60 { return "\(minutes) min left" }
        let hours = minutes / 60, mins = minutes % 60
        return mins == 0 ? "\(hours)h left" : "\(hours)h \(mins)m left"
    }

    /// Relative "2 days ago" label for the watch-history list.
    var lastWatchedLabel: String? {
        guard let date = jellyfinItem.lastPlayedDate else { return nil }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: date, relativeTo: Date())
    }

    /// For episodes, "Series Name · S1 E4"; otherwise just the subtitle.
    var historySubtitle: String {
        if let series = jellyfinItem.seriesName, !series.isEmpty {
            return subtitle.isEmpty ? series : "\(series) · \(subtitle)"
        }
        return subtitle
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinClient Extension (unchanged API surface)
// MARK: - ═════════════════════════════════════════════════════════════════════

extension JellyfinClient {
    func recentItems(limit: Int = 25) async throws -> [JellyfinItem] {
        guard let creds = credentials else { throw JellyfinError.authFailed("Not connected.") }

        var components = URLComponents(
            string: "\(creds.serverURL)/Users/\(creds.userId)/Items")!
        components.queryItems = [
            .init(name: "IncludeItemTypes",  value: "Movie,Series"),
            .init(name: "Recursive",         value: "true"),
            .init(name: "Fields",            value: "Overview,CommunityRating,runTimeTicks,ImageTags,PrimaryImageAspectRatio"),
            .init(name: "SortBy",            value: "DateCreated"),
            .init(name: "SortOrder",         value: "Descending"),
            .init(name: "Limit",             value: "\(limit)"),
            .init(name: "ImageTypeLimit",    value: "1"),
            .init(name: "EnableImageTypes",  value: "Primary"),
        ]

        guard let urlString = components.url?.absoluteString else { throw JellyfinError.invalidURL }
        return try await get(urlString: urlString, creds: creds, itemsKey: "Items")
    }

    /// "Continue Watching" — items with an in-progress playback position.
    func resumeItems(limit: Int = 20) async throws -> [JellyfinItem] {
        guard let creds = credentials else { throw JellyfinError.authFailed("Not connected.") }

        var components = URLComponents(
            string: "\(creds.serverURL)/Users/\(creds.userId)/Items/Resume")!
        components.queryItems = [
            .init(name: "Limit",            value: "\(limit)"),
            .init(name: "Recursive",        value: "true"),
            .init(name: "MediaTypes",       value: "Video"),
            .init(name: "Fields",           value: "Overview,CommunityRating,RunTimeTicks,ImageTags,UserData,SeriesName"),
            .init(name: "EnableImageTypes", value: "Primary,Thumb"),
        ]

        guard let urlString = components.url?.absoluteString else { throw JellyfinError.invalidURL }
        return try await get(urlString: urlString, creds: creds, itemsKey: "Items")
    }

    /// Full watch history — items already marked as played, most recently watched first.
    func watchHistory(limit: Int = 100) async throws -> [JellyfinItem] {
        guard let creds = credentials else { throw JellyfinError.authFailed("Not connected.") }

        var components = URLComponents(
            string: "\(creds.serverURL)/Users/\(creds.userId)/Items")!
        components.queryItems = [
            .init(name: "IncludeItemTypes",  value: "Movie,Episode"),
            .init(name: "Recursive",         value: "true"),
            .init(name: "Filters",           value: "IsPlayed"),
            .init(name: "Fields",            value: "Overview,CommunityRating,RunTimeTicks,ImageTags,UserData,SeriesName"),
            .init(name: "SortBy",            value: "DatePlayed"),
            .init(name: "SortOrder",         value: "Descending"),
            .init(name: "Limit",             value: "\(limit)"),
            .init(name: "EnableImageTypes",  value: "Primary,Thumb"),
        ]

        guard let urlString = components.url?.absoluteString else { throw JellyfinError.invalidURL }
        return try await get(urlString: urlString, creds: creds, itemsKey: "Items")
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: Design Tokens  (JF namespace — Jellyfin-specific, maps to DS palette)
// MARK: - ═════════════════════════════════════════════════════════════════════

enum JF {
    // Brand
    static let brand       = UIColor(hex: "#00A4DC")
    static let brandDeep   = UIColor(hex: "#0077B6")
    static let brandPurple = UIColor(hex: "#7B5CFF")
    static let brandPink   = UIColor(hex: "#FF5C8A")
    static let brandGold   = UIColor(hex: "#F5B700")

    // Surfaces
    static let surface  = UIColor { tc in
        tc.userInterfaceStyle == .dark ? UIColor(hex: "#0A0A0F") : UIColor(hex: "#F6F7FB")
    }
    static let elevated = UIColor { tc in
        tc.userInterfaceStyle == .dark ? UIColor(hex: "#14141C") : UIColor(hex: "#FFFFFF")
    }
    static let elevated2 = UIColor { tc in
        tc.userInterfaceStyle == .dark ? UIColor(hex: "#1C1C28") : UIColor(hex: "#EEF1F7")
    }

    // Glass
    static let glass = UIColor { tc in
        tc.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.06)
            : UIColor.white.withAlphaComponent(0.72)
    }

    // Border
    static let stroke = UIColor { tc in
        tc.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor.black.withAlphaComponent(0.06)
    }
    static let strokeStrong = UIColor { tc in
        tc.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.14)
            : UIColor.black.withAlphaComponent(0.10)
    }

    // Text
    static let text1 = UIColor { tc in
        tc.userInterfaceStyle == .dark ? UIColor(hex: "#F2F4F8") : UIColor(hex: "#0B0F17")
    }
    static let text2 = UIColor { tc in
        tc.userInterfaceStyle == .dark ? UIColor(hex: "#9BA3AF") : UIColor(hex: "#5A6473")
    }
    static let text3 = UIColor { tc in
        tc.userInterfaceStyle == .dark ? UIColor(hex: "#5E6672") : UIColor(hex: "#9AA3B0")
    }

    // Semantic
    static let success = UIColor(hex: "#22C55E")
    static let danger  = UIColor(hex: "#EF4444")
    static let warning = UIColor(hex: "#F5B700")
    static let shadow  = UIColor.black.withAlphaComponent(0.18)

    // Corners
    static let cornerXl: CGFloat = 28
    static let cornerLg: CGFloat = 20
    static let cornerMd: CGFloat = 12
    static let cornerSm: CGFloat = 8

    // Spacing scale
    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 28
    }

    // Motion
    enum Motion {
        static let fast: Double = 0.22
        static let normal: Double = 0.35
        static let slow: Double = 0.6
        static let spring         = Animation.spring(response: 0.42, dampingFraction: 0.78)
        static let springSnappy   = Animation.spring(response: 0.30, dampingFraction: 0.70)
        static let easeOut        = Animation.easeOut(duration: 0.35)
        static let easeInOut      = Animation.easeInOut(duration: 0.35)
    }

    // Brand gradient helper
    static func brandGradient(_ start: UIColor = brand,
                              _ end: UIColor = brandDeep) -> LinearGradient {
        LinearGradient(colors: [Color(uiColor: start), Color(uiColor: end)],
                       startPoint: .topLeading,
                       endPoint: .bottomTrailing)
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: ViewModel
// MARK: - ═════════════════════════════════════════════════════════════════════

@MainActor
final class JellyfinMainViewModel: ObservableObject {
    @Published var isConnected: Bool = false
    @Published var credentials: JellyfinCredentials?
    @Published var recentItems: [JellyfinDisplayItem] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var showError = false
    @Published var playerItem: PlayerItem?

    @Published var serverURL = ""
    @Published var username  = ""
    @Published var password  = ""
    @Published var searchText: String = ""
    @Published var isServerURLHidden: Bool = true
    @Published var showDownloads: Bool = false
    @Published var seeAllKind: JellyfinSeeAllKind? = nil

    // MARK: - Watch History
    @Published var continueWatching: [JellyfinDisplayItem] = []
    @Published var watchHistory:     [JellyfinDisplayItem] = []
    @Published var isLoadingHistory  = false
    @Published var showWatchHistory  = false

    // MARK: - Accounts
    @Published var accounts: [JellyfinCredentials] = []
    @Published var showAddAccount = false
    private var accountsObserver: NSObjectProtocol?

    // Proxy into the download manager so SwiftUI views can observe via ViewModel
    var downloads: [String: JellyfinDownload] { JellyfinDownloadManager.shared.downloads }

    func download(_ item: JellyfinDisplayItem) {
        JellyfinDownloadManager.shared.download(item: item.jellyfinItem)
        objectWillChange.send()
    }

    func cancelDownload(_ item: JellyfinDisplayItem) {
        JellyfinDownloadManager.shared.cancel(itemId: item.jellyfinItem.id)
        objectWillChange.send()
    }

    func deleteDownload(_ item: JellyfinDisplayItem) {
        JellyfinDownloadManager.shared.delete(itemId: item.jellyfinItem.id)
        objectWillChange.send()
    }

    func downloadState(for item: JellyfinDisplayItem) -> JellyfinDownload.State? {
        JellyfinDownloadManager.shared.downloads[item.jellyfinItem.id]?.state
    }

    /// Active category filter for the connected library
    enum LibraryFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case movies = "Movies"
        case series = "Series"
        var id: String { rawValue }
    }
    @Published var filter: LibraryFilter = .all

    // MARK: - Folders / Episodes Navigation
    /// When non-nil, the episodes sheet is presented for this series.
    @Published var activeSeries: JellyfinDisplayItem? = nil
    @Published var episodes: [JellyfinDisplayItem] = []
    @Published var isLoadingEpisodes = false

    // MARK: - Episodes Fetch
    func openFolder(_ item: JellyfinDisplayItem) {
        guard item.jellyfinItem.type == "Series" else {
            play(item)
            return
        }
        activeSeries = item
        episodes = []
        Task { await fetchEpisodes(seriesId: item.jellyfinItem.id) }
    }

    func fetchEpisodes(seriesId: String) async {
        guard let creds = JellyfinClient.shared.credentials else { return }
        isLoadingEpisodes = true
        do {
            let fetched = try await JellyfinClient.shared.episodes(seriesId: seriesId)
            let mapped = fetched.map { ep -> JellyfinDisplayItem in
                // Prefer the landscape "Thumb" still for episodes; fall back to Primary poster
                let imgURL: URL?
                if let thumbTag = ep.thumbImageTag {
                    imgURL = ep.imageURL(credentials: creds, tag: thumbTag,
                                         type: "Thumb", width: 500)
                } else {
                    imgURL = ep.imageURL(credentials: creds, tag: ep.primaryImageTag,
                                         type: "Primary", width: 500)
                }
                return JellyfinDisplayItem(jellyfinItem: ep, imageURL: imgURL)
            }
            episodes = mapped
        } catch {
            episodes = []
        }
        isLoadingEpisodes = false
    }

    /// Episodes grouped by season number, sorted ascending.
    var episodesBySeason: [(season: Int, episodes: [JellyfinDisplayItem])] {
        let groups = Dictionary(grouping: episodes) {
            $0.jellyfinItem.parentIndexNumber ?? 0
        }
        return groups.keys.sorted().map { season in
            (season: season, episodes: groups[season] ?? [])
        }
    }

    init() {
        refreshState()
        // Any account added / switched / removed (here or in the add-account sheet).
        accountsObserver = NotificationCenter.default.addObserver(
            forName: JellyfinClient.accountsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.accountsChanged() }
        }
    }

    deinit {
        if let accountsObserver { NotificationCenter.default.removeObserver(accountsObserver) }
    }

    func refreshState() {
        isConnected = JellyfinClient.shared.isConnected
        credentials = JellyfinClient.shared.credentials
        accounts    = JellyfinClient.shared.accounts
        if isConnected {
            Task { await fetchRecentItems() }
            Task { await fetchContinueWatching() }
            Task { await fetchWatchHistory() }
        }
    }

    func connect() async {
        guard !serverURL.isEmpty, !username.isEmpty else { return }
        isLoading = true
        errorMessage = nil
        do {
            let creds = try await JellyfinClient.shared.authenticate(
                serverURL: serverURL,
                username: username,
                password: password
            )
            await MainActor.run {
                self.isConnected = true
                self.credentials = creds
                self.isLoading   = false
                self.serverURL   = ""
                self.username    = ""
                self.password    = ""
            }
            await fetchRecentItems()
        } catch {
            await MainActor.run {
                self.errorMessage = error.localizedDescription
                self.showError    = true
                self.isLoading    = false
            }
        }
    }

    /// Signs out of the active account. Another signed-in account takes over;
    /// with none left, the sign-in form shows.
    func disconnect() {
        JellyfinClient.shared.clearCredentials()
        clearLibrary()
        refreshState()
    }

    func switchAccount(_ id: String) {
        JellyfinClient.shared.switchAccount(to: id)     // accountsChanged() reloads
    }

    func removeAccount(_ id: String) {
        JellyfinClient.shared.removeAccount(id: id)
    }

    private func accountsChanged() {
        if JellyfinClient.shared.credentials?.id != credentials?.id {
            clearLibrary()                               // different user: drop the old shelves
            refreshState()                               // and load the new account's library
        } else {
            accounts = JellyfinClient.shared.accounts
        }
    }

    private func clearLibrary() {
        recentItems = []
        continueWatching = []
        watchHistory = []
        filter = .all
    }

    private func deduplicate(_ items: [JellyfinDisplayItem]) -> [JellyfinDisplayItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.jellyfinItem.id).inserted }
    }

    func fetchRecentItems() async {
        guard JellyfinClient.shared.isConnected else { return }
        isLoading = true
        do {
            let fetched = try await JellyfinClient.shared.recentItems(limit: 25)
            await MainActor.run {
                if let creds = JellyfinClient.shared.credentials {
                    let mapped = fetched.map { item -> JellyfinDisplayItem in
                        let imgURL = item.imageURL(credentials: creds, tag: item.primaryImageTag, width: 400)
                        return JellyfinDisplayItem(jellyfinItem: item, imageURL: imgURL)
                    }
                    self.recentItems = self.deduplicate(mapped)
                }
                self.isLoading = false
            }
        } catch {
            await MainActor.run { self.isLoading = false }
        }
    }

    // MARK: - Watch History

    /// Builds a display item using a Thumb (landscape) still when available,
    /// falling back to the Primary poster — matches `fetchEpisodes`' image choice.
    private func displayItem(for item: JellyfinItem, creds: JellyfinCredentials) -> JellyfinDisplayItem {
        let imgURL: URL?
        if let thumbTag = item.thumbImageTag {
            imgURL = item.imageURL(credentials: creds, tag: thumbTag, type: "Thumb", width: 500)
        } else {
            imgURL = item.imageURL(credentials: creds, tag: item.primaryImageTag, width: 400)
        }
        return JellyfinDisplayItem(jellyfinItem: item, imageURL: imgURL)
    }

    /// Fetches the "Continue Watching" rail — cheap enough to run on connect/refresh.
    func fetchContinueWatching() async {
        guard JellyfinClient.shared.isConnected,
              let creds = JellyfinClient.shared.credentials
        else { return }
        do {
            let fetched = try await JellyfinClient.shared.resumeItems(limit: 20)
            await MainActor.run {
                let mapped = fetched.map { self.displayItem(for: $0, creds: creds) }
                self.continueWatching = self.deduplicate(mapped)
            }
        } catch {
            await MainActor.run { self.continueWatching = [] }
        }
    }

    /// Fetches the full watch history — called lazily when the History sheet opens.
    func fetchWatchHistory() async {
        guard JellyfinClient.shared.isConnected,
              let creds = JellyfinClient.shared.credentials
        else { return }
        await MainActor.run { self.isLoadingHistory = true }
        do {
            let fetched = try await JellyfinClient.shared.watchHistory(limit: 100)
            await MainActor.run {
                let mapped = fetched.map { self.displayItem(for: $0, creds: creds) }
                self.watchHistory    = self.deduplicate(mapped)
                self.isLoadingHistory = false
            }
        } catch {
            await MainActor.run {
                self.watchHistory     = []
                self.isLoadingHistory = false
            }
        }
    }

    /// Removes an item from "Continue Watching" and history by marking it
    /// unwatched on the server (mirrors Jellyfin's own web client behaviour).
    func removeFromHistory(_ item: JellyfinDisplayItem) {
        let id = item.jellyfinItem.id
        withAnimation(JF.Motion.easeOut) {
            watchHistory.removeAll { $0.id == id }
            continueWatching.removeAll { $0.id == id }
        }
        if let idx = episodes.firstIndex(where: { $0.id == id }) {
            episodes[idx] = JellyfinDisplayItem(
                jellyfinItem: episodes[idx].jellyfinItem.withPlayedState(false),
                imageURL: episodes[idx].imageURL
            )
        }
        Task { await JellyfinClient.shared.markUnplayed(itemId: id) }
    }

    /// Marks an item fully watched without playing it, refreshing local state to match.
    func markWatched(_ item: JellyfinDisplayItem) {
        let id = item.jellyfinItem.id
        continueWatching.removeAll { $0.id == id }
        Task {
            await JellyfinClient.shared.markPlayed(itemId: id)
            await fetchWatchHistory()
        }
    }

    /// Flips watched/unwatched for a single item (episode, movie, …) and
    /// optimistically patches every local array that holds a copy of it —
    /// `episodes`, `continueWatching`, `watchHistory` — so the UI updates
    /// immediately instead of waiting on a re-fetch.
    func toggleWatched(_ item: JellyfinDisplayItem) {
        let id = item.jellyfinItem.id
        let newPlayedState = !item.jellyfinItem.isPlayed
        let patched = JellyfinDisplayItem(
            jellyfinItem: item.jellyfinItem.withPlayedState(newPlayedState),
            imageURL: item.imageURL
        )

        if let idx = episodes.firstIndex(where: { $0.id == id }) {
            episodes[idx] = patched
        }

        if newPlayedState {
            continueWatching.removeAll { $0.id == id }
            if !watchHistory.contains(where: { $0.id == id }) {
                watchHistory.insert(patched, at: 0)
            }
        } else {
            watchHistory.removeAll { $0.id == id }
        }

        Task {
            if newPlayedState {
                await JellyfinClient.shared.markPlayed(itemId: id)
            } else {
                await JellyfinClient.shared.markUnplayed(itemId: id)
            }
        }
    }

    var movies: [JellyfinDisplayItem] {
        deduplicate(recentItems.filter { $0.jellyfinItem.type == "Movie" })
    }
    var series: [JellyfinDisplayItem] {
        deduplicate(recentItems.filter { $0.jellyfinItem.type == "Series" })
    }

    var filteredItems: [JellyfinDisplayItem] {
        let base: [JellyfinDisplayItem]
        switch filter {
        case .all:     base = recentItems
        case .movies:  base = movies
        case .series:  base = series
        }
        guard searchText.isEmpty else {
            return deduplicate(base.filter {
                $0.jellyfinItem.name.localizedCaseInsensitiveContains(searchText)
            })
        }
        return base
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinMainView
// MARK: - ═════════════════════════════════════════════════════════════════════

/// Styles ONLY the navigation bar of the Jellyfin sheet it lives in.
///
/// The old code wrote to `UINavigationBar.appearance()` — a process-wide proxy — so after opening Jellyfin
/// every other navigation bar (e.g. the Editor tab) turned into a solid black bar. This applies the same
/// DS look to the one `UINavigationController` that hosts the Jellyfin view and nothing else.
private struct JFNavBarConfigurator: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ vc: Controller, context: Context) { vc.apply() }

    final class Controller: UIViewController {
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); apply() }
        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); apply() }

        func apply() {
            guard let bar = navigationController?.navigationBar else { return }
            let a = UINavigationBarAppearance()
            a.configureWithOpaqueBackground()
            a.backgroundColor  = DS.bgPrimary
            a.shadowColor      = .clear
            a.titleTextAttributes      = [.foregroundColor: DS.textPrimary]
            a.largeTitleTextAttributes = [
                .foregroundColor: DS.textPrimary,
                .font: UIFont.systemFont(ofSize: 32, weight: .bold),
            ]
            bar.standardAppearance   = a
            bar.scrollEdgeAppearance = a
            bar.compactAppearance    = a
            bar.tintColor            = JF.brand
        }
    }
}

struct JellyfinMainView: View {
    /// `true` when the view lives inside the Watch tab instead of a sheet:
    /// hides the ✕ close button (there is nothing to dismiss).
    var embedded: Bool = false
    /// Extra bottom scroll space so the last row clears the floating tab bar.
    var bottomInset: CGFloat = 0

    @StateObject private var viewModel = JellyfinMainViewModel()
    @Environment(\.dismiss) private var dismiss
    /// The app-wide profile photo (Menu › Settings). Observed, so changing it
    /// there updates the Jellyfin avatar immediately.
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @State private var isURLRevealed: Bool = false
    @State private var showDownloads: Bool = false

    private var profileAvatar: UIImage? { settingsStore.profileImage }

    var body: some View {
        NavigationView {
            ZStack {
                Color(uiColor: JF.surface).ignoresSafeArea()

                if viewModel.isConnected {
                    connectedContent
                        .transition(.asymmetric(
                            insertion:  .opacity.combined(with: .move(edge: .trailing)),
                            removal:    .opacity.combined(with: .move(edge: .leading))))
                } else {
                    connectionForm
                        .transition(.asymmetric(
                            insertion:  .opacity.combined(with: .move(edge: .leading)),
                            removal:    .opacity.combined(with: .move(edge: .trailing))))
                }
            }
            .animation(JF.Motion.easeInOut, value: viewModel.isConnected)
            .navigationTitle(viewModel.isConnected ? "" : "Jellyfin")
            .navigationBarTitleDisplayMode(.inline)
            .background(JFNavBarConfigurator())
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(Color.white, Color(uiColor: JF.elevated2))
                        }
                    }
                }
                if viewModel.isConnected {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            Button {
                                Task { await viewModel.fetchRecentItems() }
                            } label: {
                                Label("Refresh", systemImage: "arrow.clockwise")
                            }
                            Button {
                                showDownloads = true
                            } label: {
                                Label("Downloads", systemImage: "arrow.down.circle")
                            }
                            Button {
                                viewModel.showWatchHistory = true
                                Task { await viewModel.fetchWatchHistory() }
                            } label: {
                                Label("Watch History", systemImage: "clock.arrow.circlepath")
                            }
                            Section("Accounts") {
                                ForEach(viewModel.accounts) { acc in
                                    let title = "\(acc.username) · \(viewModel.isServerURLHidden ? acc.maskedName : acc.hostDisplay)"
                                    Button {
                                        withAnimation(JF.Motion.easeInOut) { viewModel.switchAccount(acc.id) }
                                    } label: {
                                        if acc.id == viewModel.credentials?.id {
                                            Label(title, systemImage: "checkmark")
                                        } else {
                                            Text(title)
                                        }
                                    }
                                }
                                Button {
                                    viewModel.showAddAccount = true
                                } label: {
                                    Label("Add Account", systemImage: "person.crop.circle.badge.plus")
                                }
                            }
                            Button(role: .destructive) {
                                withAnimation(JF.Motion.easeInOut) { viewModel.disconnect() }
                            } label: {
                                Label("Sign Out \(viewModel.credentials?.username ?? "")",
                                      systemImage: "rectangle.portrait.and.arrow.right")
                            }
                        } label: {
                            Group {
                                if let avatar = profileAvatar {
                                    Image(uiImage: avatar)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 32, height: 32)
                                        .clipShape(Circle())
                                        .overlay(
                                            Circle()
                                                .stroke(Color(uiColor: JF.brand).opacity(0.6), lineWidth: 1.5)
                                        )
                                } else {
                                    Image(systemName: "person.crop.circle.fill")
                                        .font(.system(size: 28, weight: .light))
                                        .foregroundColor(Color(uiColor: JF.brand).opacity(0.7))
                                }
                            }
                        }
                    }
                }
            }
            .alert("Connection Error", isPresented: $viewModel.showError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage ?? "Unknown error")
            }
            .onAppear { viewModel.refreshState() }
        }
        .navigationViewStyle(.stack)
        .fullScreenCover(item: $viewModel.playerItem) { playerItem in
            JellyfinPlayerRepresentable(playerItem: playerItem, onFinished: {
                Task {
                    await viewModel.fetchContinueWatching()
                    await viewModel.fetchWatchHistory()
                }
            })
            .ignoresSafeArea()
        }
        .sheet(item: $viewModel.activeSeries) { series in
            JellyfinEpisodesView(series: series, viewModel: viewModel)
        }
        .sheet(isPresented: $showDownloads) {
            JellyfinDownloadsView(onPlay: { url in
                viewModel.playLocalFile(url)
            })
        }
        .sheet(isPresented: $viewModel.showWatchHistory) {
            JellyfinWatchHistoryView(viewModel: viewModel)
        }
        .sheet(item: $viewModel.seeAllKind) { kind in
            JellyfinSeeAllView(kind: kind, viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showAddAccount) {
            // Signing in here adds the account and switches to it; the existing ones stay.
            JellyfinSetupView(embedded: false) {
                viewModel.showAddAccount = false
            }
        }
    }


    // MARK: - Connection Form
    private var connectionForm: some View {
        ZStack {
            // Animated aurora background
            JFAuroraBackground()
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: JF.Spacing.xxl) {

                    // ── Hero ────────────────────────────────────────────────
                    VStack(spacing: JF.Spacing.md) {
                        ZStack {
                            Circle()
                                .fill(
                                    RadialGradient(
                                        colors: [
                                            Color(uiColor: JF.brand).opacity(0.45),
                                            Color(uiColor: JF.brandPurple).opacity(0.18),
                                            Color(uiColor: JF.brand).opacity(0)
                                        ],
                                        center: .center,
                                        startRadius: 4,
                                        endRadius: 90
                                    )
                                )
                                .frame(width: 180, height: 180)
                                .blur(radius: 6)

                            RoundedRectangle(cornerRadius: 28, style: .continuous)
                                .fill(JF.brandGradient(JF.brand, JF.brandDeep))
                                .frame(width: 92, height: 92)
                                .overlay(
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 38, weight: .heavy))
                                        .foregroundColor(.white)
                                        .offset(x: 2)
                                )
                                .shadow(color: Color(uiColor: JF.brand).opacity(0.45),
                                        radius: 22, x: 0, y: 12)
                                .modifier(JFFloatEffect())
                        }
                        .padding(.top, JF.Spacing.sm)

                        VStack(spacing: 6) {
                            Text("Jellyfin")
                                .font(.system(size: 32, weight: .heavy, design: .rounded))
                                .foregroundStyle(
                                    LinearGradient(colors: [
                                        Color(uiColor: JF.text1),
                                        Color(uiColor: JF.text2)
                                    ], startPoint: .top, endPoint: .bottom)
                                )

                            Text("Stream your library anywhere.\nConnect to your server to begin.")
                                .font(.system(size: 13.5))
                                .foregroundColor(Color(uiColor: JF.text2))
                                .multilineTextAlignment(.center)
                                .lineSpacing(3)
                        }
                    }
                    .padding(.top, JF.Spacing.sm)

                    // ── Glass form card ───────────────────────────────────────
                    VStack(spacing: 0) {
                        UIKitFloatingTextField(
                            title: "Server URL",
                            placeholder: "http://192.168.1.10:8096",
                            text: $viewModel.serverURL,
                            keyboardType: .URL,
                            leadingIcon: UIImage(systemName: "server.rack"),
                            returnKeyType: .next,
                            onSubmit: {}
                        )
                        Divider().background(Color(uiColor: JF.stroke))

                        UIKitFloatingTextField(
                            title: "Username",
                            placeholder: "username",
                            text: $viewModel.username,
                            keyboardType: .default,
                            leadingIcon: UIImage(systemName: "person.crop.circle"),
                            returnKeyType: .next,
                            onSubmit: {}
                        )
                        Divider().background(Color(uiColor: JF.stroke))

                        UIKitFloatingTextField(
                            title: "Password",
                            placeholder: "••••••••",
                            text: $viewModel.password,
                            isSecure: true,
                            keyboardType: .default,
                            leadingIcon: UIImage(systemName: "lock.fill"),
                            returnKeyType: .go,
                            onSubmit: { Task { await viewModel.connect() } }
                        )
                    }
                    .background(.ultraThinMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous)
                            .stroke(Color(uiColor: JF.strokeStrong), lineWidth: 1)
                    )
                    .shadow(color: Color(uiColor: JF.shadow).opacity(0.14),
                            radius: 28, x: 0, y: 14)
                    .padding(.horizontal, JF.Spacing.lg)

                    // ── Connect button ────────────────────────────────────────
                    JFShimmerButton {
                        Task { await viewModel.connect() }
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(JF.brandGradient(JF.brand, JF.brandDeep))
                                .frame(height: 54)
                                .shadow(color: Color(uiColor: JF.brand).opacity(0.45),
                                        radius: 16, x: 0, y: 10)

                            if viewModel.isLoading {
                                HStack(spacing: 10) {
                                    ProgressView().tint(.white)
                                    Text("Connecting…")
                                        .font(.system(size: 15.5, weight: .semibold))
                                        .foregroundColor(.white)
                                }
                            } else {
                                HStack(spacing: 8) {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 13, weight: .bold))
                                    Text("Connect to Server")
                                        .font(.system(size: 15.5, weight: .semibold))
                                }
                                .foregroundColor(.white)
                            }
                        }
                    }
                    .disabled(viewModel.isLoading)
                    .padding(.horizontal, JF.Spacing.lg)

                    HStack(spacing: JF.Spacing.xs) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 10))
                        Text("Credentials stored securely on this device only.")
                            .font(.system(size: 11))
                    }
                    .foregroundColor(Color(uiColor: JF.text3))
                    .padding(.top, JF.Spacing.xs)

                    Spacer(minLength: 40)
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - Connected Content
    private var connectedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                serverHeader

                // Search bar
                UIKitSearchBar(text: $viewModel.searchText, placeholder: "Search your library")
                    .padding(.horizontal, JF.Spacing.lg)
                    .padding(.top, JF.Spacing.md)

                // Filter pills (hidden while searching)
                if viewModel.searchText.isEmpty {
                    JFFilterBar(selection: $viewModel.filter)
                        .padding(.horizontal, JF.Spacing.lg)
                        .padding(.top, JF.Spacing.md)
                }

                // Featured hero — only when not searching
                if !viewModel.filteredItems.isEmpty, viewModel.searchText.isEmpty, viewModel.filter == .all {
                    featuredHero
                }

                // Continue Watching — only when not searching
                if !viewModel.continueWatching.isEmpty, viewModel.searchText.isEmpty, viewModel.filter == .all {
                    sectionRow(
                        title: "Continue Watching",
                        subtitle: "\(viewModel.continueWatching.count) in progress",
                        accent: JF.brandGold,
                        items: viewModel.continueWatching,
                        index: 0,
                        showProgress: true,
                        onSeeAll: {
                            viewModel.showWatchHistory = true
                            Task { await viewModel.fetchWatchHistory() }
                        }
                    )
                }

                // Recently Added
                if !viewModel.filteredItems.isEmpty {
                    sectionRow(
                        title: viewModel.searchText.isEmpty ? "Recently Added" : "Results",
                        subtitle: viewModel.isServerURLHidden
                            ? (viewModel.credentials?.maskedName ?? "Jellyfin")
                            : (viewModel.credentials?.hostDisplay ?? viewModel.credentials?.serverURL ?? "Jellyfin"),
                        accent: JF.brand,
                        items: viewModel.filteredItems,
                        index: 0
                    )

                    // Hide / Show IP toggle
                    Button {
                        withAnimation(JF.Motion.springSnappy) {
                            viewModel.isServerURLHidden.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: viewModel.isServerURLHidden ? "eye.slash" : "eye")
                                .font(.system(size: 11, weight: .semibold))
                            Text(viewModel.isServerURLHidden ? "Show Server IP" : "Hide Server IP")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundColor(Color(uiColor: JF.text3))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(uiColor: JF.elevated2))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color(uiColor: JF.stroke), lineWidth: 1))
                    }
                    .padding(.horizontal, JF.Spacing.lg)
                    .padding(.top, JF.Spacing.xs)
                }

                // Movies
                if !viewModel.movies.isEmpty, viewModel.searchText.isEmpty, viewModel.filter != .series {
                    sectionRow(
                        title: "New Movies",
                        subtitle: "\(viewModel.movies.count) items",
                        accent: JF.brandPurple,
                        items: viewModel.movies,
                        index: 1,
                        onSeeAll: { viewModel.seeAllKind = .movies }
                    )
                }

                // Series
                if !viewModel.series.isEmpty, viewModel.searchText.isEmpty, viewModel.filter != .movies {
                    sectionRow(
                        title: "New Series",
                        subtitle: "\(viewModel.series.count) items",
                        accent: JF.brandPink,
                        items: viewModel.series,
                        index: 2,
                        onSeeAll: { viewModel.seeAllKind = .series }
                    )
                }

                // Empty search state
                if !viewModel.searchText.isEmpty && viewModel.filteredItems.isEmpty {
                    VStack(spacing: JF.Spacing.md) {
                        ZStack {
                            Circle()
                                .fill(Color(uiColor: JF.elevated))
                                .frame(width: 84, height: 84)
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 32, weight: .light))
                                .foregroundColor(Color(uiColor: JF.text3))
                        }
                        Text("No matches for \"\(viewModel.searchText)\"")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Color(uiColor: JF.text2))
                        Text("Try a different title or check your spelling.")
                            .font(.system(size: 12))
                            .foregroundColor(Color(uiColor: JF.text3))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                }

                // Skeleton
                if viewModel.isLoading && viewModel.recentItems.isEmpty {
                    VStack(alignment: .leading, spacing: JF.Spacing.md) {
                        skeletonHeader
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: JF.Spacing.md) {
                                ForEach(0..<4, id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: JF.cornerMd)
                                        .fill(Color(uiColor: JF.elevated))
                                        .frame(width: 124, height: 186)
                                        .shimmer()
                                }
                            }
                            .padding(.horizontal, JF.Spacing.lg)
                        }
                    }
                    .padding(.top, 24)
                }

                Spacer(minLength: 60 + bottomInset)
            }
            .refreshable { await viewModel.fetchRecentItems() }
        }
        .scrollIndicators(.hidden)
    }

    // MARK: Server Header Card  (mirrors JellyfinSettingsViewController.setupHeaderCard)
    private var serverHeader: some View {
        ZStack(alignment: .topLeading) {

            // ── Ambient glow blob (JF brand blue, same as Settings headerGlow) ──
            Circle()
                .fill(Color(uiColor: JF.brand).opacity(0.10))
                .frame(width: 140, height: 140)
                .blur(radius: 18)
                .offset(x: -30, y: -30)
                .allowsHitTesting(false)

            VStack(spacing: 0) {

                // ── Top row: icon + identity | divider | status + disconnect ──
                HStack(alignment: .center, spacing: 0) {

                    // Left — server icon + name / url
                    HStack(alignment: .center, spacing: JF.Spacing.md) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(uiColor: JF.brand).opacity(0.20))
                                .frame(width: 52, height: 52)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(Color(uiColor: JF.brand).opacity(0.55), lineWidth: 1)
                                )
                                .shadow(color: Color(uiColor: JF.brand).opacity(0.22),
                                        radius: 10, x: 0, y: 4)
                            Image("Jellyfin")
                                .resizable()
                                .scaledToFit()
                                .frame(width: 30, height: 30)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(viewModel.credentials?.maskedName ?? "Jellyfin")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(Color(uiColor: JF.text1))
                                .lineLimit(1)

                            // ── Tap-to-reveal server URL ──────────────────────
                            Button {
                                withAnimation(JF.Motion.easeOut) { isURLRevealed.toggle() }
                            } label: {
                                if isURLRevealed {
                                    Text(viewModel.credentials?.serverURL ?? "Not connected")
                                        .font(.system(size: 11, design: .monospaced).weight(.regular))
                                        .foregroundColor(Color(uiColor: JF.text2))
                                        .lineLimit(1)
                                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                                } else {
                                    HStack(spacing: 4) {
                                        Image(systemName: "eye.slash.fill")
                                            .font(.system(size: 9, weight: .semibold))
                                        Text("Tap to reveal")
                                            .font(.system(size: 11, weight: .medium))
                                    }
                                    .foregroundColor(Color(uiColor: JF.brand).opacity(0.75))
                                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                                }
                            }
                            .buttonStyle(.plain)
                            // ─────────────────────────────────────────────────
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Vertical divider at ~42% (mirrors cardDivider)
                    Rectangle()
                        .fill(Color(uiColor: JF.stroke))
                        .frame(width: 0.5)
                        .padding(.vertical, 14)

                    // Right — status + disconnect button
                    VStack(alignment: .center, spacing: 4) {
                        // Disconnect button (top-right)
                        HStack {
                            Spacer()
                            Button {
                                withAnimation(JF.Motion.easeInOut) { viewModel.disconnect() }
                            } label: {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(Color(uiColor: JF.danger))
                                    .frame(width: 32, height: 32)
                                    .background(Color(uiColor: JF.elevated))
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .stroke(Color(uiColor: JF.danger).opacity(0.35), lineWidth: 1)
                                    )
                            }
                        }
                        // Status row
                        HStack(spacing: 7) {
                            JFPulsingDot(color: JF.success)
                            Text("Online · \(viewModel.credentials?.username ?? "")")
                                .font(.system(size: 11, design: .monospaced).weight(.medium))
                                .foregroundColor(Color(uiColor: JF.text2))
                                .lineLimit(1)
                        }
                        .offset(y: -2)
                    }
                    .padding(.leading, 14)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(JF.Spacing.lg)

                // ── Full-width bottom divider (mirrors bottomDivider) ──────────
                Rectangle()
                    .fill(Color(uiColor: JF.stroke))
                    .frame(height: 0.5)

                // ── Stat pills row (mirrors JFSettingStatPill row) ────────────
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: JF.Spacing.sm) {
                        JFStatPill(label: "Movies", value: viewModel.movies.count,        accent: JF.brandPurple)
                        JFStatPill(label: "Series", value: viewModel.series.count,        accent: JF.brandPink)
                        JFStatPill(label: "Total",  value: viewModel.recentItems.count,   accent: JF.brand)
                        Button {
                            showDownloads = true
                        } label: {
                            JFStatPill(label: "Downloads",
                                      value: JellyfinDownloadManager.shared.downloads.count,
                                      accent: JF.brandGold)
                        }
                        .buttonStyle(.plain)
                        Button {
                            viewModel.showWatchHistory = true
                            Task { await viewModel.fetchWatchHistory() }
                        } label: {
                            JFStatPill(label: "History",
                                      value: viewModel.watchHistory.count,
                                      accent: JF.brandPurple)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, JF.Spacing.md)
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.94),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .padding(.vertical, 10)
            }
        }
        .background(Color(uiColor: DS.bgCard))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color(uiColor: DS.border), lineWidth: 1)
        )
        .shadow(color: Color(uiColor: JF.shadow).opacity(0.12),
                radius: 24, x: 0, y: 12)
        .padding(.horizontal, JF.Spacing.lg)
        .padding(.top, JF.Spacing.md)
    }

    // MARK: Featured Hero Card
    private var featuredHero: some View {
        let first = viewModel.recentItems[0]
        return ZStack(alignment: .bottomLeading) {
            if let url = first.imageURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .empty:
                        RoundedRectangle(cornerRadius: JF.cornerXl)
                            .fill(Color(uiColor: JF.elevated))
                            .shimmer()
                    case .success(let image):
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(maxWidth: .infinity, maxHeight: 280)
                            .clipped()
                            .overlay(
                                LinearGradient(
                                    stops: [
                                        .init(color: .clear,                                      location: 0.00),
                                        .init(color: .clear,                                      location: 0.28),
                                        .init(color: Color(uiColor: JF.surface).opacity(0.50),   location: 0.60),
                                        .init(color: Color(uiColor: JF.surface).opacity(0.88),   location: 0.82),
                                        .init(color: Color(uiColor: JF.surface),                 location: 1.00),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    case .failure:
                        RoundedRectangle(cornerRadius: JF.cornerXl)
                            .fill(JF.brandGradient(JF.elevated, JF.elevated2))
                    @unknown default:
                        EmptyView()
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 280, maxHeight: 280)
                .clipShape(RoundedRectangle(cornerRadius: JF.cornerXl, style: .continuous))
            }

            // Top-right rating badge
            if let rating = first.jellyfinItem.communityRating {
                HStack(spacing: 3) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10, weight: .black))
                    Text(String(format: "%.1f", rating))
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                }
                .foregroundColor(Color(uiColor: JF.brandGold))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.5))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(14)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles").font(.system(size: 9, weight: .black))
                    Text("JUST ADDED").font(.system(size: 10, weight: .black))
                }
                .foregroundColor(Color(uiColor: JF.brand))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Color(uiColor: JF.brand).opacity(0.18))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color(uiColor: JF.brand).opacity(0.35), lineWidth: 0.5))

                Text(first.jellyfinItem.name)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundColor(Color(uiColor: JF.text1))
                    .lineLimit(2)

                HStack(alignment: .center) {
                    HStack(spacing: 10) {
                        if let year = first.jellyfinItem.year {
                            Label(String(year), systemImage: "calendar")
                        }
                        if first.jellyfinItem.runtimeTicks != nil {
                            Label(first.subtitle, systemImage: "clock")
                        } else if !first.subtitle.isEmpty {
                            Text(first.subtitle)
                        }
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Color(uiColor: JF.text2))

                    Spacer()

                    // Watch Now pill — the primary action for the hero
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text("Watch Now")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(JF.brandGradient())
                    .clipShape(Capsule())
                    .shadow(color: Color(uiColor: JF.brand).opacity(0.45), radius: 10, x: 0, y: 5)
                }
            }
            .padding(JF.Spacing.lg)
        }
        .padding(.horizontal, JF.Spacing.lg)
        .padding(.top, JF.Spacing.xl)
        .onTapGesture { viewModel.openFolder(first) }
    }

    // MARK: Section Row
    @ViewBuilder
    private func sectionRow(
        title: String,
        subtitle: String,
        accent: UIColor,
        items: [JellyfinDisplayItem],
        index: Int,
        showProgress: Bool = false,
        onSeeAll: (() -> Void)? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: JF.Spacing.md) {

            HStack(alignment: .firstTextBaseline) {
                Rectangle()
                    .fill(JF.brandGradient(accent, accent.withAlphaComponent(0.6)))
                    .frame(width: 3, height: 18)
                    .clipShape(Capsule())

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundColor(Color(uiColor: JF.text1))
                    Text(subtitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(uiColor: JF.text3))
                        .textCase(.uppercase)
                        .tracking(0.6)
                }

                Spacer()

                Button {
                    onSeeAll?()
                } label: {
                    HStack(spacing: 4) {
                        Text("See all")
                            .font(.system(size: 12.5, weight: .semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundColor(Color(uiColor: accent))
                }
            }
            .padding(.horizontal, JF.Spacing.lg)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: JF.Spacing.md) {
                    ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                        JellyfinPosterCard(
                            item: item,
                            accent: accent,
                            onPlay: { viewModel.openFolder(item) },
                            onDownload: { viewModel.download(item) },
                            onDeleteDownload: { viewModel.deleteDownload(item) },
                            downloadState: viewModel.downloadState(for: item),
                            progressFraction: showProgress ? item.progressFraction : nil,
                            onRemoveFromHistory: showProgress ? { viewModel.removeFromHistory(item) } : nil
                        )
                        .onTapGesture { viewModel.openFolder(item) }
                        .modifier(JFStaggeredAppear(index: idx, baseDelay: Double(index) * 0.04))
                    }
                }
                .padding(.horizontal, JF.Spacing.lg)
                .padding(.vertical, 2)
            }
        }
        .padding(.top, JF.Spacing.xxl)
        .modifier(JFStaggeredAppear(index: index, baseDelay: Double(index) * 0.10))
    }

    private var skeletonHeader: some View {
        HStack(spacing: JF.Spacing.sm) {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(uiColor: JF.elevated2))
                .frame(width: 140, height: 14)
                .shimmer()
            Spacer()
        }
        .padding(.horizontal, JF.Spacing.lg)
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: Reusable UI Components
// MARK: - ═════════════════════════════════════════════════════════════════════

/// Aurora-style drifting gradient background for the connection form.
struct JFAuroraBackground: View {
    @State private var phase: CGFloat = 0

    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let w = size.width, h = size.height
                let blobs: [(UIColor, CGFloat, CGFloat, CGFloat, CGFloat)] = [
                    (JF.brand,       0.32, 0.18, 220, CGFloat(sin(t * 0.30) * 0.06)),
                    (JF.brandPurple, 0.78, 0.32, 260, CGFloat(cos(t * 0.25) * 0.05)),
                    (JF.brandPink,   0.50, 0.78, 200, CGFloat(sin(t * 0.20 + 1) * 0.05)),
                ]
                for (color, rx, ry, r, dy) in blobs {
                    let cx = w * rx
                    let cy = h * ry + dy * h
                    let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                    let grad = Gradient(colors: [
                        Color(uiColor: color).opacity(0.32),
                        Color(uiColor: color).opacity(0)
                    ])
                    ctx.fill(
                        Path(ellipseIn: rect),
                        with: .radialGradient(grad,
                                              center: .init(x: 0.5, y: 0.5),
                                              startRadius: 0,
                                              endRadius: r)
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Subtle floating animation modifier.
struct JFFloatEffect: ViewModifier {
    @State private var floating = false
    func body(content: Content) -> some View {
        content
            .offset(y: floating ? -6 : 0)
            .onAppear {
                withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) {
                    floating = true
                }
            }
    }
}

/// Button with a moving sheen overlay.
struct JFShimmerButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var phase: CGFloat = -1

    var body: some View {
        Button(action: action) {
            label()
                .overlay(
                    GeometryReader { geo in
                        LinearGradient(
                            colors: [.clear, .white.opacity(0.25), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: geo.size.width * 0.6)
                        .offset(x: phase * geo.size.width * 1.5)
                        .allowsHitTesting(false)
                    }
                )
                .mask(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                )
        }
        .onAppear {
            withAnimation(.linear(duration: 2.2).repeatForever(autoreverses: false)) {
                phase = 1
            }
        }
    }
}

/// Pulsing status dot.
struct JFPulsingDot: View {
    let color: UIColor
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(uiColor: color).opacity(0.35))
                .frame(width: 14, height: 14)
                .scaleEffect(pulse ? 1.25 : 0.85)
                .opacity(pulse ? 0 : 0.7)
            Circle()
                .fill(Color(uiColor: color))
                .frame(width: 7, height: 7)
                .shadow(color: Color(uiColor: color).opacity(0.9), radius: 4)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
    }
}

/// Quick stat pill used in the server header.
struct JFStatPill: View {
    let label: String
    let value: Int
    let accent: UIColor

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color(uiColor: accent))
                .frame(width: 6, height: 6)
            Text("\(value)")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(Color(uiColor: JF.text1))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(Color(uiColor: JF.text3))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(uiColor: JF.elevated2))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color(uiColor: JF.stroke), lineWidth: 1))
        .fixedSize()
    }
}

/// Genre / category filter bar.
struct JFFilterBar: View {
    @Binding var selection: JellyfinMainViewModel.LibraryFilter

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: JF.Spacing.sm) {
                ForEach(JellyfinMainViewModel.LibraryFilter.allCases) { f in
                    let isOn = selection == f
                    Button {
                        withAnimation(JF.Motion.springSnappy) { selection = f }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: icon(for: f))
                                .font(.system(size: 10, weight: .bold))
                            Text(f.rawValue)
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundColor(isOn ? .white : Color(uiColor: JF.text2))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            ZStack {
                                if isOn {
                                    Capsule().fill(JF.brandGradient())
                                } else {
                                    Capsule().fill(Color(uiColor: JF.elevated))
                                }
                            }
                        )
                        .overlay(
                            Capsule().stroke(Color(uiColor: JF.stroke), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func icon(for f: JellyfinMainViewModel.LibraryFilter) -> String {
        switch f {
        case .all:     return "square.grid.2x2.fill"
        case .movies:  return "film.fill"
        case .series:  return "tv.fill"
        }
    }
}

/// Staggered appear (opacity + slide up) based on index.
struct JFStaggeredAppear: ViewModifier {
    let index: Int
    let baseDelay: Double
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)
            .onAppear {
                withAnimation(JF.Motion.easeOut.delay(baseDelay)) { shown = true }
            }
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: UIKit-backed Floating Label Text Field
// MARK: - ═════════════════════════════════════════════════════════════════════

struct UIKitFloatingTextField: UIViewRepresentable {
    let title:        String
    let placeholder:  String
    @Binding var text: String
    var isSecure:      Bool             = false
    var keyboardType:  UIKeyboardType   = .default
    var leadingIcon:   UIImage?         = nil
    var returnKeyType: UIReturnKeyType  = .default
    var onSubmit:      () -> Void       = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, isSecure: isSecure, onSubmit: onSubmit)
    }

    func makeUIView(context: Context) -> JFFloatingTextField {
        let field             = JFFloatingTextField()
        field.titleLabelText  = title
        field.placeholder     = placeholder
        field.text            = text
        field.isSecureTextEntry = isSecure
        field.keyboardType    = keyboardType
        field.leadingIcon     = leadingIcon
        field.returnKeyType   = returnKeyType
        field.delegate        = context.coordinator
        field.tintColor       = JF.brand
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: 64).isActive = true
        context.coordinator.observe(field)
        return field
    }

    func updateUIView(_ uiView: JFFloatingTextField, context: Context) {
        if uiView.text != text { uiView.text = text; uiView.updateFloatingState(force: true) }
        uiView.returnKeyType = returnKeyType
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        @Binding var text: String
        let isSecure:  Bool
        let onSubmit:  () -> Void

        init(text: Binding<String>, isSecure: Bool, onSubmit: @escaping () -> Void) {
            self._text    = text
            self.isSecure = isSecure
            self.onSubmit = onSubmit
        }

        /// Pushes every edit made by the user into the SwiftUI binding.
        /// (KVO via `\.text` crashes: the property isn't `@objc dynamic`.)
        func observe(_ field: JFFloatingTextField) {
            // Synchronous on purpose: an async hop lets a SwiftUI refresh run first
            // and write the stale binding value back over what was just typed.
            field.onTextChange = { [weak self] newText in
                self?.text = newText
            }
        }
        func textFieldShouldReturn(_ tf: UITextField) -> Bool {
            tf.resignFirstResponder(); onSubmit(); return true
        }
    }
}

final class JFFloatingTextField: UIView, UITextInputTraits {
    let container   = UIView()
    let iconView    = UIImageView()
    let titleLabel  = UILabel()
    let textField   = UITextField()
    let underline   = UIView()

    /// Fired on every user edit with the field's current text.
    var onTextChange: ((String) -> Void)?

    var titleLabelText: String = "" { didSet { titleLabel.text = titleLabelText.uppercased() } }
    var placeholder: String = "" { didSet { updatePlaceholder() } }
    var text: String? {
        get { textField.text }
        set { textField.text = newValue; updateFloatingState(force: true) }
    }
    var leadingIcon: UIImage? {
        didSet {
            iconView.image  = leadingIcon?.withRenderingMode(.alwaysTemplate)
            iconView.isHidden = leadingIcon == nil
            updateLayout()
        }
    }
    var isSecureTextEntry: Bool { get { textField.isSecureTextEntry } set { textField.isSecureTextEntry = newValue } }
    var keyboardType: UIKeyboardType   { get { textField.keyboardType }   set { textField.keyboardType = newValue } }
    var returnKeyType: UIReturnKeyType { get { textField.returnKeyType }   set { textField.returnKeyType = newValue } }
    weak var delegate: UITextFieldDelegate? { get { textField.delegate } set { textField.delegate = newValue } }

    private var titleTop:    NSLayoutConstraint!
    private var titleLeading: NSLayoutConstraint!
    private var fieldLeading: NSLayoutConstraint!
    private var fieldTop:    NSLayoutConstraint!

    override init(frame: CGRect) { super.init(frame: frame); setup() }
    required init?(coder: NSCoder) { super.init(coder: coder); setup() }

    /// Gives SwiftUI a definite height. Without it the field collapsed to 0 pt
    /// inside the form card (the height constraint alone isn't picked up by SwiftUI).
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 64)
    }

    private func setup() {
        backgroundColor = .clear

        container.translatesAutoresizingMaskIntoConstraints = false
        addSubview(container)
        // Bottom pinned at 999 (not required): before the first layout pass UIKit
        // briefly gives this view height 0, which would otherwise conflict with the
        // 6 + 6 pt insets and log "Unable to simultaneously satisfy constraints".
        let containerBottom = container.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        containerBottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            containerBottom,
            container.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            container.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor     = JF.text3
        iconView.contentMode   = .scaleAspectFit
        iconView.isHidden      = true
        container.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            iconView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),
        ])

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font      = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = JF.text3
        titleLabel.alpha     = 0
        container.addSubview(titleLabel)

        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.font      = .systemFont(ofSize: 15.5, weight: .medium)
        textField.textColor = JF.text1
        textField.tintColor = JF.brand
        textField.addTarget(self, action: #selector(editingDidChange), for: .editingChanged)
        textField.addTarget(self, action: #selector(editingDidBegin),  for: .editingDidBegin)
        textField.addTarget(self, action: #selector(editingDidEnd),    for: .editingDidEnd)
        container.addSubview(textField)

        underline.translatesAutoresizingMaskIntoConstraints = false
        underline.backgroundColor = JF.stroke
        underline.alpha           = 0
        container.addSubview(underline)

        titleTop    = titleLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 22)
        titleLeading = titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor)
        fieldLeading = textField.leadingAnchor.constraint(equalTo: container.leadingAnchor)
        fieldTop    = textField.topAnchor.constraint(equalTo: container.topAnchor, constant: 22)

        NSLayoutConstraint.activate([
            titleTop, titleLeading,
            fieldLeading, fieldTop,
            textField.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            textField.heightAnchor.constraint(equalToConstant: 22),
            underline.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            underline.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            underline.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            underline.heightAnchor.constraint(equalToConstant: 2),
        ])

        updatePlaceholder()
        updateFloatingState(force: true)
    }

    private func updateLayout() {
        titleLeading.constant = leadingIcon != nil ? 30 : 0
        fieldLeading.constant = leadingIcon != nil ? 30 : 0
    }

    private func updatePlaceholder() {
        let attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: JF.text3,
            .font: UIFont.systemFont(ofSize: 15.5, weight: .medium)
        ]
        textField.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: attrs)
    }

    @objc private func editingDidChange() {
        updateFloatingState()
        onTextChange?(textField.text ?? "")
    }
    @objc private func editingDidBegin() {
        UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseOut) {
            self.underline.alpha = 1
            self.underline.backgroundColor = JF.brand
            self.iconView.tintColor        = JF.brand
            self.updateFloatingState()
        }
    }
    @objc private func editingDidEnd() {
        UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseOut) {
            self.underline.alpha = 0
            self.underline.backgroundColor = JF.stroke
            self.iconView.tintColor        = JF.text3
            self.updateFloatingState()
        }
    }

    func updateFloatingState(force: Bool = false) {
        let shouldFloat = !(textField.text ?? "").isEmpty || textField.isEditing
        let attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: JF.text3,
            .font: UIFont.systemFont(ofSize: 15.5, weight: .medium)
        ]
        let anim = {
            self.titleLabel.alpha   = shouldFloat ? 1 : 0
            self.titleTop.constant  = shouldFloat ? 4 : 22
            self.fieldTop.constant  = shouldFloat ? 24 : 22
            self.textField.font     = .systemFont(ofSize: shouldFloat ? 15 : 15.5, weight: .medium)
            self.textField.attributedPlaceholder = NSAttributedString(string: self.placeholder, attributes: attrs)
            self.container.layoutIfNeeded()
        }
        if force { anim() } else {
            UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut, animations: anim)
        }
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: UIKit-backed Search Bar
// MARK: - ═════════════════════════════════════════════════════════════════════

struct UIKitSearchBar: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String = "Search"

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UISearchBar {
        let bar = UISearchBar()
        bar.placeholder            = placeholder
        bar.text                   = text
        bar.delegate               = context.coordinator
        bar.searchBarStyle         = .minimal
        bar.autocapitalizationType = .none
        bar.autocorrectionType     = .no
        bar.spellCheckingType      = .no
        bar.tintColor              = JF.brand
        bar.translatesAutoresizingMaskIntoConstraints = false

        // Style matches DS tokens (same pattern as JellyfinSettingsViewController tableView)
        if let tf = bar.value(forKey: "searchField") as? UITextField {
            tf.font                = .systemFont(ofSize: 14.5, weight: .medium)
            tf.textColor           = DS.textPrimary
            tf.tintColor           = JF.brand
            tf.backgroundColor     = JF.elevated
            tf.layer.cornerRadius  = 12
            tf.layer.masksToBounds = true
            tf.layer.borderWidth   = 1
            tf.layer.borderColor   = DS.border.cgColor
            tf.leftView?.tintColor = DS.textMuted
        }
        return bar
    }

    func updateUIView(_ uiView: UISearchBar, context: Context) {
        if uiView.text != text { uiView.text = text }
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
        @Binding var text: String
        init(text: Binding<String>) { self._text = text }
        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { text = searchText }
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: Poster Card  (SwiftUI)
// MARK: - ═════════════════════════════════════════════════════════════════════

struct JellyfinPosterCard: View {
    let item:   JellyfinDisplayItem
    var accent: UIColor = JF.brand
    var onPlay: (() -> Void)? = nil
    var onDownload: (() -> Void)? = nil
    var onDeleteDownload: (() -> Void)? = nil
    var downloadState: JellyfinDownload.State? = nil
    /// 0...1 watch progress. When non-nil, a progress bar is drawn along the
    /// bottom edge of the poster (used by Continue Watching rails).
    var progressFraction: Double? = nil
    var onRemoveFromHistory: (() -> Void)? = nil
    @State private var isPressed = false

    var body: some View {
        VStack(alignment: .leading, spacing: JF.Spacing.sm) {
            ZStack(alignment: .bottomLeading) {
                if let imgURL = item.imageURL {
                    AsyncImage(url: imgURL) { phase in
                        switch phase {
                        case .empty:
                            RoundedRectangle(cornerRadius: JF.cornerMd, style: .continuous)
                                .fill(Color(uiColor: JF.elevated))
                                .shimmer()
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        case .failure:
                            RoundedRectangle(cornerRadius: JF.cornerMd, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color(uiColor: JF.elevated),
                                            Color(uiColor: JF.elevated2)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .overlay(
                                    VStack(spacing: 6) {
                                        Image(systemName: "film")
                                            .font(.system(size: 24, weight: .light))
                                        Text(item.typeLabel)
                                            .font(.system(size: 9, weight: .semibold))
                                    }
                                    .foregroundColor(Color(uiColor: JF.text3))
                                )
                        @unknown default:
                            EmptyView()
                        }
                    }
                    .frame(width: 130, height: 195)
                    .clipShape(RoundedRectangle(cornerRadius: JF.cornerMd, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: JF.cornerMd, style: .continuous)
                        .fill(Color(uiColor: JF.elevated))
                        .frame(width: 130, height: 195)
                        .overlay(
                            Image(systemName: "film")
                                .font(.system(size: 24))
                                .foregroundColor(Color(uiColor: JF.text3))
                        )
                }

                // Rating badge (top-right) — gold star + score
                if let rating = item.jellyfinItem.communityRating {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9, weight: .black))
                        Text(String(format: "%.1f", rating))
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                    }
                    .foregroundColor(Color(uiColor: JF.brandGold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(7)
                }

                // Type chip
                Text(item.typeLabel)
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundColor(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        LinearGradient(
                            colors: [Color(uiColor: accent), Color(uiColor: accent).opacity(0.75)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.5))
                    .padding(8)

                // Download state badge (bottom-right)
                downloadBadge
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(7)

                // Watch progress bar (bottom edge) — Continue Watching rails only
                if let progress = progressFraction {
                    VStack {
                        Spacer()
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle()
                                    .fill(Color.black.opacity(0.35))
                                Rectangle()
                                    .fill(Color(uiColor: JF.brand))
                                    .frame(width: geo.size.width * max(0.04, progress))
                            }
                        }
                        .frame(height: 3)
                    }
                    .frame(width: 130, height: 195)
                }

                // Press overlay
                if isPressed {
                    RoundedRectangle(cornerRadius: JF.cornerMd, style: .continuous)
                        .fill(Color.black.opacity(0.35))
                        .frame(width: 130, height: 195)
                        .overlay(
                            Image(systemName: "play.fill")
                                .font(.system(size: 30, weight: .bold))
                                .foregroundColor(.white)
                        )
                }
            }
            .scaleEffect(isPressed ? 0.94 : 1)
            .animation(JF.Motion.springSnappy, value: isPressed)
            .overlay(
                RoundedRectangle(cornerRadius: JF.cornerMd, style: .continuous)
                    .stroke(Color.white.opacity(isPressed ? 0.25 : 0), lineWidth: 1.5)
                    .frame(width: 130, height: 195)
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(item.jellyfinItem.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(uiColor: JF.text1))
                    .lineLimit(2)
                    .frame(width: 130, alignment: .leading)
                    .multilineTextAlignment(.leading)

                Text(item.subtitle)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(Color(uiColor: JF.text2))
                    .frame(width: 130, alignment: .leading)
                    .lineLimit(1)
            }
        }
        .onLongPressGesture(minimumDuration: .infinity, maximumDistance: .infinity, perform: {}, onPressingChanged: { p in
            isPressed = p
        })
        .contextMenu {
            // Play
            Button {
                onPlay?()
            } label: {
                Label("Play", systemImage: "play.fill")
            }

            Divider()

            // Download / in-progress / downloaded
            switch downloadState {
            case .none, .failed:
                Button {
                    onDownload?()
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
            case .queued:
                Button(role: .cancel) { onDeleteDownload?() } label: {
                    Label("Queued – Cancel", systemImage: "hourglass")
                }
            case .downloading:
                Button(role: .cancel) { onDeleteDownload?() } label: {
                    Label("Downloading – Cancel", systemImage: "xmark.circle")
                }
            case .done:
                Button(role: .destructive) { onDeleteDownload?() } label: {
                    Label("Delete Download", systemImage: "trash")
                }
            }

            if let onRemoveFromHistory {
                Divider()
                Button(role: .destructive, action: onRemoveFromHistory) {
                    Label("Remove from Continue Watching", systemImage: "xmark.circle")
                }
            }
        }
    }

    // MARK: Download badge
    @ViewBuilder
    private var downloadBadge: some View {
        switch downloadState {
        case .none: EmptyView()
        case .queued:
            Image(systemName: "hourglass")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.white)
                .padding(5)
                .background(Color(uiColor: JF.brand).opacity(0.85))
                .clipShape(Circle())
        case .downloading(let progress):
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.3), lineWidth: 2)
                    .frame(width: 22, height: 22)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Color(uiColor: JF.brand), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 22, height: 22)
                Image(systemName: "arrow.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.white)
            }
            .padding(3)
            .background(.ultraThinMaterial)
            .clipShape(Circle())
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(Color(uiColor: JF.success))
                .background(Color.black.opacity(0.4).clipShape(Circle()))
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(Color(uiColor: JF.danger))
                .background(Color.black.opacity(0.4).clipShape(Circle()))
        }
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: Shimmer (SwiftUI)
// MARK: - ═════════════════════════════════════════════════════════════════════

struct ShimmerModifier: ViewModifier {
    @State private var phase: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion { return AnyView(content) }
        return AnyView(
            content
                .overlay(
                    GeometryReader { geo in
                        LinearGradient(
                            gradient: Gradient(colors: [.clear, Color.white.opacity(0.18), .clear]),
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: geo.size.width * 1.8)
                        .offset(x: -geo.size.width + phase * geo.size.width * 2)
                        .mask(content)
                    }
                )
                .onAppear {
                    withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) {
                        phase = 1
                    }
                }
        )
    }
}

extension View {
    func shimmer() -> some View { modifier(ShimmerModifier()) }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinStripView (Horizontal Thumbnails - UIKit)
// MARK: - ═════════════════════════════════════════════════════════════════════

final class JellyfinStripView: UIView {

    var onItemTapped:  ((JellyfinDisplayItem) -> Void)?
    var onBrowseTapped: (() -> Void)?

    static let totalHeight: CGFloat = headerHeight + cardHeight + bottomPad
    private static let headerHeight: CGFloat = 50
    private static let cardHeight:   CGFloat = 240
    private static let bottomPad:    CGFloat = 16
    private static let cardWidth:    CGFloat = 124

    private var items: [JellyfinDisplayItem] = []
    private var fetchTask: Task<Void, Never>?
    private let imageCache = NSCache<NSString, UIImage>()

    // MARK: Subviews
    private let accentBar: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.layer.cornerRadius = 2
        v.backgroundColor = JF.brand
        return v
    }()

    private let headerLabel: UILabel = {
        let l = UILabel()
        l.font = .roundedSystemFont(ofSize: 18, weight: .bold)
        l.textColor = JF.text1
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let subtitleLabel: UILabel = {
        let l = UILabel()
        l.font = .systemFont(ofSize: 11, weight: .medium)
        l.textColor = JF.text3
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let browseButton: UIButton = {
        var cfg = UIButton.Configuration.plain()
        cfg.title = "See all"
        cfg.baseForegroundColor = JF.brand
        cfg.contentInsets = .zero
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs; a.font = UIFont.systemFont(ofSize: 12.5, weight: .semibold); return a
        }
        let b = UIButton(configuration: cfg)
        b.translatesAutoresizingMaskIntoConstraints = false
        return b
    }()

    private lazy var collectionView: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection         = .horizontal
        layout.itemSize                = CGSize(width: Self.cardWidth, height: Self.cardHeight)
        layout.minimumLineSpacing      = 12
        layout.sectionInset            = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)

        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor                = .clear
        cv.showsHorizontalScrollIndicator = false
        cv.alwaysBounceHorizontal         = true
        cv.dataSource = self
        cv.delegate   = self
        cv.translatesAutoresizingMaskIntoConstraints = false
        cv.register(JellyfinPosterCell.self, forCellWithReuseIdentifier: JellyfinPosterCell.reuseID)
        return cv
    }()

    // MARK: Init
    override init(frame: CGRect) {
        super.init(frame: frame)
        buildLayout()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func buildLayout() {
        backgroundColor = .clear

        addSubview(accentBar)
        addSubview(headerLabel)
        addSubview(subtitleLabel)
        addSubview(browseButton)
        addSubview(collectionView)

        browseButton.addTarget(self, action: #selector(browseTapped), for: .touchUpInside)

        NSLayoutConstraint.activate([
            accentBar.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            accentBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            accentBar.widthAnchor.constraint(equalToConstant: 3),
            accentBar.heightAnchor.constraint(equalToConstant: 16),

            headerLabel.centerYAnchor.constraint(equalTo: accentBar.centerYAnchor),
            headerLabel.leadingAnchor.constraint(equalTo: accentBar.trailingAnchor, constant: 8),

            subtitleLabel.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 4),
            subtitleLabel.leadingAnchor.constraint(equalTo: headerLabel.leadingAnchor),

            browseButton.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            browseButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),

            collectionView.topAnchor.constraint(equalTo: topAnchor, constant: Self.headerHeight),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.bottomPad),
        ])
    }

    // MARK: API
    func load() {
        guard JellyfinClient.shared.isConnected else {
            isHidden = true
            return
        }
        isHidden = false
        updateHeader()
        fetchTask?.cancel()
        fetchTask = Task { await fetchJellyfinItems() }
    }

    private func updateHeader() {
        let serverName = JellyfinClient.shared.credentials?.serverName ?? "Jellyfin"
        headerLabel.text = "Recently Added"
        subtitleLabel.text = serverName.uppercased()
    }

    // MARK: Fetch
    @MainActor
    private func fetchJellyfinItems() async {
        guard JellyfinClient.shared.isConnected,
              let creds = JellyfinClient.shared.credentials
        else { isHidden = true; return }

        items = []
        collectionView.reloadData()

        do {
            let fetched = try await JellyfinClient.shared.recentItems(limit: 25)
            guard !Task.isCancelled else { return }

            var seen = Set<String>()
            self.items = fetched.prefix(20).compactMap { item in
                guard seen.insert(item.id).inserted else { return nil }
                let imgURL = item.imageURL(credentials: creds, tag: item.primaryImageTag, width: 400)
                return JellyfinDisplayItem(jellyfinItem: item, imageURL: imgURL)
            }

            self.collectionView.reloadData()
        } catch {
            isHidden = true
        }
    }

    private func loadImage(for item: JellyfinDisplayItem, into cell: JellyfinPosterCell, at indexPath: IndexPath) {
        let cacheKey = NSString(string: item.jellyfinItem.id)
        if let cached = imageCache.object(forKey: cacheKey) {
            cell.setPoster(cached)
            return
        }
        guard let url = item.imageURL else { return }

        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data) else { return }
            await MainActor.run { [weak self, weak cell] in
                guard let self else { return }
                self.imageCache.setObject(image, forKey: cacheKey)
                if let cell, self.collectionView.indexPath(for: cell) == indexPath {
                    cell.setPoster(image)
                }
            }
        }
    }

    @objc private func browseTapped() { onBrowseTapped?() }
}

// MARK: - CollectionView DataSource / Delegate
extension JellyfinStripView: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return items.isEmpty ? 8 : items.count
    }

    func collectionView(_ cv: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: JellyfinPosterCell.reuseID, for: indexPath) as! JellyfinPosterCell

        if items.isEmpty {
            cell.configureSkeleton()
        } else {
            let item = items[indexPath.item]
            cell.configure(item: item)
            loadImage(for: item, into: cell, at: indexPath)
        }
        return cell
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard !items.isEmpty else { return }
        let item = items[indexPath.item]

        if let cell = cv.cellForItem(at: indexPath) {
            UIView.animate(withDuration: 0.10, animations: {
                cell.transform = CGAffineTransform(scaleX: 0.93, y: 0.93)
            }) { _ in
                UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 0.6) {
                    cell.transform = .identity
                }
            }
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onItemTapped?(item)
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinPosterCell (Fixed Stretch & Layout - UIKit)
// MARK: - ═════════════════════════════════════════════════════════════════════

final class JellyfinPosterCell: UICollectionViewCell {
    static let reuseID = "JellyfinPosterCell"
    private static let posterH: CGFloat = 186

    private let posterView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode        = .scaleAspectFill
        iv.clipsToBounds      = true
        iv.layer.cornerRadius = JF.cornerMd
        iv.layer.cornerCurve  = .continuous
        iv.backgroundColor    = JF.elevated
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()

    private let typeBadge: UILabel = {
        let l = UILabel()
        l.font                = .systemFont(ofSize: 9, weight: .heavy)
        l.textAlignment       = .center
        l.layer.cornerRadius  = 4
        l.layer.masksToBounds = true
        l.textColor           = .white
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()
    
    private let typeBadgeGradient: CAGradientLayer = {
        let g = CAGradientLayer()
        g.colors = [JF.brandPurple.cgColor, JF.brand.cgColor]
        g.startPoint = CGPoint(x: 0, y: 0)
        g.endPoint = CGPoint(x: 1, y: 1)
        g.cornerRadius = 4
        return g
    }()

    private let titleLabel: UILabel = {
        let l = UILabel()
        l.font          = .systemFont(ofSize: 12, weight: .semibold)
        l.textColor     = JF.text1
        l.numberOfLines = 2
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let subtitleLabel: UILabel = {
        let l = UILabel()
        l.font      = .systemFont(ofSize: 10.5, weight: .medium)
        l.textColor = JF.text2
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let shimmerLayer: CAGradientLayer = {
        let g = CAGradientLayer()
        g.colors       = [JF.elevated.cgColor, JF.elevated2.cgColor, JF.elevated.cgColor]
        g.locations    = [0, 0.5, 1]
        g.startPoint   = CGPoint(x: 0, y: 0.5)
        g.endPoint     = CGPoint(x: 1, y: 0.5)
        g.cornerRadius = JF.cornerMd
        return g
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)

        contentView.addSubview(posterView)
        contentView.addSubview(typeBadge)
        typeBadge.layer.insertSublayer(typeBadgeGradient, at: 0)
        
        contentView.addSubview(titleLabel)
        contentView.addSubview(subtitleLabel)

        NSLayoutConstraint.activate([
            posterView.topAnchor.constraint(equalTo: contentView.topAnchor),
            posterView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            posterView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            posterView.heightAnchor.constraint(equalToConstant: Self.posterH),

            typeBadge.topAnchor.constraint(equalTo: posterView.topAnchor, constant: 8),
            typeBadge.leadingAnchor.constraint(equalTo: posterView.leadingAnchor, constant: 8),
            typeBadge.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.topAnchor.constraint(equalTo: posterView.bottomAnchor, constant: 8),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subtitleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            subtitleLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        shimmerLayer.frame = posterView.bounds
        typeBadgeGradient.frame = typeBadge.bounds
    }

    func configure(item: JellyfinDisplayItem) {
        titleLabel.text    = item.jellyfinItem.name
        subtitleLabel.text = item.subtitle

        let t = item.jellyfinItem.type
        typeBadge.text = " \(t.prefix(6).uppercased()) "
        typeBadge.isHidden = false
        
        posterView.image = nil
        startShimmer()
    }

    func configureSkeleton() {
        titleLabel.text    = nil
        subtitleLabel.text = nil
        typeBadge.text     = nil
        typeBadge.isHidden = true
        posterView.image   = nil
        startShimmer()
    }

    func setPoster(_ image: UIImage) {
        stopShimmer()
        posterView.alpha = 0
        posterView.image = image
        UIView.animate(withDuration: 0.22) { self.posterView.alpha = 1 }
    }

    private func startShimmer() {
        guard shimmerLayer.superlayer == nil else { return }
        posterView.layer.addSublayer(shimmerLayer)
        let anim         = CABasicAnimation(keyPath: "locations")
        anim.fromValue   = [-0.5, 0, 0.5]
        anim.toValue     = [0.5, 1.0, 1.5]
        anim.duration    = 1.4
        anim.repeatCount = .infinity
        shimmerLayer.add(anim, forKey: "shimmer")
    }

    private func stopShimmer() {
        shimmerLayer.removeAllAnimations()
        shimmerLayer.removeFromSuperlayer()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        posterView.image   = nil
        posterView.alpha   = 1
        titleLabel.text    = nil
        subtitleLabel.text = nil
        typeBadge.text     = nil
        typeBadge.isHidden = true
        stopShimmer()
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinEpisodesView  –  Folder drill-down for TV Series
// MARK: - ═════════════════════════════════════════════════════════════════════

struct JellyfinEpisodesView: View {
    let series: JellyfinDisplayItem
    @ObservedObject var viewModel: JellyfinMainViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ZStack {
                Color(uiColor: JF.surface).ignoresSafeArea()

                if viewModel.isLoadingEpisodes && viewModel.episodes.isEmpty {
                    episodesSkeletonView
                } else if viewModel.episodes.isEmpty && !viewModel.isLoadingEpisodes {
                    emptyState
                } else {
                    episodesList
                }
            }
            .navigationTitle(series.jellyfinItem.name)
            .navigationBarTitleDisplayMode(.inline)
            .background(JFNavBarConfigurator())
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Color.white, Color(uiColor: JF.elevated2))
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if viewModel.isLoadingEpisodes {
                        ProgressView()
                            .tint(Color(uiColor: JF.brand))
                    }
                }
            }
            .onAppear {
                if viewModel.episodes.isEmpty {
                    Task { await viewModel.fetchEpisodes(seriesId: series.jellyfinItem.id) }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: Episodes List grouped by Season
    private var episodesList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Series hero banner
                seriesBanner
                    .padding(.bottom, JF.Spacing.xl)

                // Season groups
                ForEach(Array(viewModel.episodesBySeason.enumerated()), id: \.offset) { idx, group in
                    seasonSection(season: group.season,
                                  episodes: group.episodes,
                                  index: idx)
                }

                Spacer(minLength: 60)
            }
        }
        .scrollIndicators(.hidden)
    }

    // MARK: Series Banner (poster + meta)
    private var seriesBanner: some View {
        HStack(alignment: .top, spacing: JF.Spacing.lg) {
            // Poster thumbnail
            if let url = series.imageURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        RoundedRectangle(cornerRadius: JF.cornerMd, style: .continuous)
                            .fill(Color(uiColor: JF.elevated))
                            .shimmer()
                    }
                }
                .frame(width: 88, height: 132)
                .clipShape(RoundedRectangle(cornerRadius: JF.cornerMd, style: .continuous))
                .shadow(color: Color(uiColor: JF.shadow).opacity(0.28), radius: 12, x: 0, y: 6)
            }

            // Meta
            VStack(alignment: .leading, spacing: JF.Spacing.sm) {
                // "TV SERIES" chip
                Text("TV SERIES")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundColor(Color(uiColor: JF.brandPink))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color(uiColor: JF.brandPink).opacity(0.16))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color(uiColor: JF.brandPink).opacity(0.35), lineWidth: 0.5))

                Text(series.jellyfinItem.name)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundColor(Color(uiColor: JF.text1))
                    .lineLimit(3)

                if let year = series.jellyfinItem.year {
                    Text(String(year))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color(uiColor: JF.text2))
                }

                // Season & episode count summary
                let seasonCount  = viewModel.episodesBySeason.count
                let episodeCount = viewModel.episodes.count
                if episodeCount > 0 {
                    HStack(spacing: JF.Spacing.sm) {
                        Label("\(seasonCount) Season\(seasonCount == 1 ? "" : "s")",
                              systemImage: "tv.fill")
                        Text("·")
                        Label("\(episodeCount) Episodes",
                              systemImage: "play.rectangle.fill")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(uiColor: JF.text3))
                }

                if let overview = series.jellyfinItem.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.system(size: 12))
                        .foregroundColor(Color(uiColor: JF.text2))
                        .lineLimit(3)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, JF.Spacing.lg)
        .padding(.top, JF.Spacing.lg)
    }

    // MARK: Season Section
    @ViewBuilder
    private func seasonSection(season: Int, episodes: [JellyfinDisplayItem], index: Int) -> some View {
        VStack(alignment: .leading, spacing: JF.Spacing.md) {

            // Season header
            HStack(spacing: JF.Spacing.sm) {
                Rectangle()
                    .fill(LinearGradient(colors: [
                        Color(uiColor: JF.brandPink),
                        Color(uiColor: JF.brandPurple)
                    ], startPoint: .top, endPoint: .bottom))
                    .frame(width: 3, height: 20)
                    .clipShape(Capsule())

                VStack(alignment: .leading, spacing: 2) {
                    Text(season == 0 ? "Specials" : "Season \(season)")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundColor(Color(uiColor: JF.text1))
                    Text("\(episodes.count) Episode\(episodes.count == 1 ? "" : "s")")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color(uiColor: JF.text3))
                        .textCase(.uppercase)
                        .tracking(0.5)
                }
                Spacer()
            }
            .padding(.horizontal, JF.Spacing.lg)

            // Episode rows
            VStack(spacing: 1) {
                ForEach(Array(episodes.enumerated()), id: \.offset) { idx, ep in
                    EpisodeRowView(
                        episode: ep,
                        index: idx,
                        onDownload: { viewModel.download(ep) },
                        onDeleteDownload: { viewModel.deleteDownload(ep) },
                        downloadState: viewModel.downloadState(for: ep),
                        onToggleWatched: { viewModel.toggleWatched(ep) }
                    )
                        .onTapGesture {
                            // Dismiss the sheet first so JellyfinMainView's single
                            // fullScreenCover is the only one active when playerItem is set.
                            dismiss()
                            // Small delay lets the sheet dismissal animate before VLC opens.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                viewModel.play(ep)
                            }
                        }
                }
            }
            .background(Color(uiColor: JF.elevated))
            .clipShape(RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous)
                    .stroke(Color(uiColor: JF.stroke), lineWidth: 1)
            )
            .padding(.horizontal, JF.Spacing.lg)
        }
        .padding(.bottom, JF.Spacing.xxl)
        .modifier(JFStaggeredAppear(index: index, baseDelay: Double(index) * 0.06))
    }

    // MARK: Skeleton
    private var episodesSkeletonView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: JF.Spacing.lg) {
                // Banner skeleton
                HStack(alignment: .top, spacing: JF.Spacing.lg) {
                    RoundedRectangle(cornerRadius: JF.cornerMd)
                        .fill(Color(uiColor: JF.elevated))
                        .frame(width: 88, height: 132)
                        .shimmer()
                    VStack(alignment: .leading, spacing: JF.Spacing.sm) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color(uiColor: JF.elevated))
                                .frame(height: 14)
                                .shimmer()
                        }
                    }
                }
                .padding(.horizontal, JF.Spacing.lg)
                .padding(.top, JF.Spacing.lg)

                // Row skeletons
                VStack(spacing: 1) {
                    ForEach(0..<6, id: \.self) { _ in
                        HStack(spacing: JF.Spacing.md) {
                            RoundedRectangle(cornerRadius: JF.cornerSm)
                                .fill(Color(uiColor: JF.elevated2))
                                .frame(width: 96, height: 54)
                                .shimmer()
                            VStack(alignment: .leading, spacing: 6) {
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(Color(uiColor: JF.elevated2))
                                    .frame(height: 12)
                                    .shimmer()
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(Color(uiColor: JF.elevated2))
                                    .frame(width: 80, height: 10)
                                    .shimmer()
                            }
                            Spacer()
                        }
                        .padding(.horizontal, JF.Spacing.md)
                        .padding(.vertical, JF.Spacing.sm)
                        .background(Color(uiColor: JF.elevated))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous)
                        .stroke(Color(uiColor: JF.stroke), lineWidth: 1)
                )
                .padding(.horizontal, JF.Spacing.lg)
            }
        }
        .scrollIndicators(.hidden)
    }

    // MARK: Empty State
    private var emptyState: some View {
        VStack(spacing: JF.Spacing.lg) {
            ZStack {
                Circle()
                    .fill(Color(uiColor: JF.elevated))
                    .frame(width: 84, height: 84)
                Image(systemName: "tv.slash")
                    .font(.system(size: 32, weight: .light))
                    .foregroundColor(Color(uiColor: JF.text3))
            }
            Text("No Episodes Found")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Color(uiColor: JF.text2))
            Text("This series may have no episodes in your library.")
                .font(.system(size: 13))
                .foregroundColor(Color(uiColor: JF.text3))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 40)
    }

}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinWatchHistoryView  –  Continue Watching + full watch history
// MARK: - ═════════════════════════════════════════════════════════════════════

struct JellyfinWatchHistoryView: View {
    @ObservedObject var viewModel: JellyfinMainViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ZStack {
                Color(uiColor: JF.surface).ignoresSafeArea()

                if viewModel.isLoadingHistory && viewModel.watchHistory.isEmpty && viewModel.continueWatching.isEmpty {
                    historySkeletonView
                } else if viewModel.watchHistory.isEmpty && viewModel.continueWatching.isEmpty {
                    emptyState
                } else {
                    historyList
                }
            }
            .navigationTitle("Watch History")
            .navigationBarTitleDisplayMode(.inline)
            .background(JFNavBarConfigurator())
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Color.white, Color(uiColor: JF.elevated2))
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if viewModel.isLoadingHistory {
                        ProgressView().tint(Color(uiColor: JF.brand))
                    } else {
                        Button {
                            Task { await viewModel.fetchWatchHistory() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(Color(uiColor: JF.brand))
                        }
                    }
                }
            }
            .onAppear {
                if viewModel.watchHistory.isEmpty {
                    Task { await viewModel.fetchWatchHistory() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: Content

    private var historyList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {

                // Continue Watching rail
                if !viewModel.continueWatching.isEmpty {
                    VStack(alignment: .leading, spacing: JF.Spacing.md) {
                        sectionLabel(title: "Continue Watching", accent: JF.brandGold)

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: JF.Spacing.md) {
                                ForEach(Array(viewModel.continueWatching.enumerated()), id: \.offset) { idx, item in
                                    JellyfinPosterCard(
                                        item: item,
                                        accent: JF.brandGold,
                                        onPlay: { viewModel.play(item) },
                                        onDownload: { viewModel.download(item) },
                                        onDeleteDownload: { viewModel.deleteDownload(item) },
                                        downloadState: viewModel.downloadState(for: item),
                                        progressFraction: item.progressFraction,
                                        onRemoveFromHistory: { viewModel.removeFromHistory(item) }
                                    )
                                    .onTapGesture { resumePlayback(item) }
                                    .modifier(JFStaggeredAppear(index: idx, baseDelay: idx == 0 ? 0 : Double(idx) * 0.04))
                                }
                            }
                            .padding(.horizontal, JF.Spacing.lg)
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(.bottom, JF.Spacing.xxl)
                }

                // Full history list
                if !viewModel.watchHistory.isEmpty {
                    sectionLabel(title: "Recently Watched", accent: JF.brand)
                        .padding(.horizontal, JF.Spacing.lg)
                        .padding(.bottom, JF.Spacing.md)

                    VStack(spacing: 1) {
                        ForEach(Array(viewModel.watchHistory.enumerated()), id: \.offset) { idx, item in
                            HistoryRowView(
                                item: item,
                                onRemove: { viewModel.removeFromHistory(item) }
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { resumePlayback(item) }
                            .contextMenu {
                                Button { resumePlayback(item) } label: {
                                    Label("Play", systemImage: "play.fill")
                                }
                                Button(role: .destructive) {
                                    viewModel.removeFromHistory(item)
                                } label: {
                                    Label("Remove from History", systemImage: "xmark.circle")
                                }
                            }
                        }
                    }
                    .background(Color(uiColor: JF.elevated))
                    .clipShape(RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous)
                            .stroke(Color(uiColor: JF.stroke), lineWidth: 1)
                    )
                    .padding(.horizontal, JF.Spacing.lg)
                }

                Spacer(minLength: 60)
            }
            .padding(.top, JF.Spacing.lg)
        }
        .scrollIndicators(.hidden)
        .refreshable { await viewModel.fetchWatchHistory() }
    }

    private func sectionLabel(title: String, accent: UIColor) -> some View {
        HStack(spacing: JF.Spacing.sm) {
            Rectangle()
                .fill(JF.brandGradient(accent, accent.withAlphaComponent(0.6)))
                .frame(width: 3, height: 18)
                .clipShape(Capsule())
            Text(title)
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundColor(Color(uiColor: JF.text1))
            Spacer()
        }
        .padding(.horizontal, JF.Spacing.lg)
    }

    /// Dismisses the sheet first so `JellyfinMainView`'s single fullScreenCover
    /// is the only one active when `playerItem` is set — same pattern used by
    /// the episode list.
    private func resumePlayback(_ item: JellyfinDisplayItem) {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if item.jellyfinItem.type == "Series" {
                viewModel.openFolder(item)
            } else {
                viewModel.play(item)
            }
        }
    }

    // MARK: Empty / Skeleton

    private var emptyState: some View {
        VStack(spacing: JF.Spacing.md) {
            ZStack {
                Circle()
                    .fill(Color(uiColor: JF.elevated))
                    .frame(width: 84, height: 84)
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 30, weight: .light))
                    .foregroundColor(Color(uiColor: JF.text3))
            }
            Text("No watch history yet")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Color(uiColor: JF.text2))
            Text("Things you watch will show up here so you can pick up where you left off.")
                .font(.system(size: 12))
                .foregroundColor(Color(uiColor: JF.text3))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var historySkeletonView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: JF.Spacing.lg) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: JF.Spacing.md) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: JF.cornerMd)
                                .fill(Color(uiColor: JF.elevated))
                                .frame(width: 130, height: 195)
                                .shimmer()
                        }
                    }
                    .padding(.horizontal, JF.Spacing.lg)
                }
                VStack(spacing: 1) {
                    ForEach(0..<5, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 0)
                            .fill(Color(uiColor: JF.elevated))
                            .frame(height: 70)
                            .shimmer()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: JF.cornerLg, style: .continuous))
                .padding(.horizontal, JF.Spacing.lg)
            }
            .padding(.top, JF.Spacing.lg)
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: HistoryRowView  –  Single row in the full watch-history list
// MARK: - ═════════════════════════════════════════════════════════════════════

struct HistoryRowView: View {
    let item: JellyfinDisplayItem
    var onRemove: (() -> Void)? = nil
    @State private var isPressed = false

    var body: some View {
        HStack(spacing: JF.Spacing.md) {

            // Thumbnail
            ZStack {
                RoundedRectangle(cornerRadius: JF.cornerSm, style: .continuous)
                    .fill(Color(uiColor: JF.elevated2))
                    .frame(width: 96, height: 54)

                if let url = item.imageURL {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        case .empty:
                            Color(uiColor: JF.elevated2).shimmer()
                        default:
                            thumbnailFallback
                        }
                    }
                    .frame(width: 96, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: JF.cornerSm, style: .continuous))
                } else {
                    thumbnailFallback
                }

                if isPressed {
                    RoundedRectangle(cornerRadius: JF.cornerSm, style: .continuous)
                        .fill(Color.black.opacity(0.4))
                    Image(systemName: "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            .frame(width: 96, height: 54)
            .scaleEffect(isPressed ? 0.95 : 1)
            .animation(JF.Motion.springSnappy, value: isPressed)

            // Meta
            VStack(alignment: .leading, spacing: 3) {
                Text(item.jellyfinItem.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color(uiColor: JF.text1))
                    .lineLimit(2)

                if !item.historySubtitle.isEmpty {
                    Text(item.historySubtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color(uiColor: JF.text3))
                        .lineLimit(1)
                }

                if let watched = item.lastWatchedLabel {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 9))
                            .foregroundColor(Color(uiColor: JF.success))
                        Text("Watched \(watched)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(Color(uiColor: JF.text3))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Right-side actions: remove + play
            HStack(spacing: JF.Spacing.sm) {
                if let onRemove {
                    Button(action: onRemove) {
                        Image(systemName: "trash")
                            .font(.system(size: 16, weight: .light))
                            .foregroundColor(Color(uiColor: JF.text3))
                    }
                    .buttonStyle(.plain)
                }

                Image(systemName: "play.circle.fill")
                    .font(.system(size: 22, weight: .light))
                    .foregroundColor(Color(uiColor: JF.brand).opacity(0.7))
            }
            .padding(.trailing, JF.Spacing.sm)
        }
        .padding(.horizontal, JF.Spacing.md)
        .padding(.vertical, JF.Spacing.sm)
        .background(Color(uiColor: isPressed ? JF.elevated2 : JF.elevated))
        .animation(JF.Motion.springSnappy, value: isPressed)
        .onLongPressGesture(minimumDuration: .infinity, maximumDistance: .infinity, perform: {}, onPressingChanged: { p in
            isPressed = p
        })
    }

    private var thumbnailFallback: some View {
        Image(systemName: item.jellyfinItem.type == "Episode" ? "play.rectangle" : "film")
            .font(.system(size: 16, weight: .light))
            .foregroundColor(Color(uiColor: JF.text3))
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: EpisodeRowView  –  Single episode row in the season list
// MARK: - ═════════════════════════════════════════════════════════════════════

struct EpisodeRowView: View {
    let episode: JellyfinDisplayItem
    let index:   Int
    var onDownload: (() -> Void)? = nil
    var onDeleteDownload: (() -> Void)? = nil
    var downloadState: JellyfinDownload.State? = nil
    var onToggleWatched: (() -> Void)? = nil
    @State private var isPressed = false

    private var epNumber: String {
        if let ep = episode.jellyfinItem.indexNumber {
            return "E\(ep)"
        }
        return ""
    }

    private var runtimeString: String? {
        guard let ticks = episode.jellyfinItem.runtimeTicks else { return nil }
        let totalSeconds = Int(ticks / 10_000_000)
        let minutes = totalSeconds / 60
        guard minutes > 0 else { return nil }
        return "\(minutes) min"
    }

    var body: some View {
        HStack(spacing: JF.Spacing.md) {

            // Thumbnail or episode-number fallback
            ZStack {
                RoundedRectangle(cornerRadius: JF.cornerSm, style: .continuous)
                    .fill(Color(uiColor: JF.elevated2))
                    .frame(width: 96, height: 54)

                if let url = episode.imageURL {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        case .empty:
                            Color(uiColor: JF.elevated2).shimmer()
                        default:
                            episodeNumberFallback
                        }
                    }
                    .frame(width: 96, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: JF.cornerSm, style: .continuous))
                    .opacity(episode.jellyfinItem.isPlayed ? 0.5 : 1)
                } else {
                    episodeNumberFallback
                }

                // In-progress watch bar (bottom edge) — only while unwatched
                if !episode.jellyfinItem.isPlayed, let progress = episode.progressFraction {
                    VStack {
                        Spacer()
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.black.opacity(0.35))
                                Rectangle()
                                    .fill(Color(uiColor: JF.brand))
                                    .frame(width: geo.size.width * max(0.04, progress))
                            }
                        }
                        .frame(height: 3)
                    }
                    .frame(width: 96, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: JF.cornerSm, style: .continuous))
                }

                // Watched checkmark badge (top-trailing)
                if episode.jellyfinItem.isPlayed {
                    VStack {
                        HStack {
                            Spacer()
                            ZStack {
                                Circle()
                                    .fill(Color(uiColor: JF.success))
                                    .frame(width: 18, height: 18)
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.white)
                            }
                            .padding(4)
                        }
                        Spacer()
                    }
                    .frame(width: 96, height: 54)
                }

                // Play overlay on press
                if isPressed {
                    RoundedRectangle(cornerRadius: JF.cornerSm, style: .continuous)
                        .fill(Color.black.opacity(0.4))
                    Image(systemName: "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            .frame(width: 96, height: 54)
            .scaleEffect(isPressed ? 0.95 : 1)
            .animation(JF.Motion.springSnappy, value: isPressed)

            // Episode meta
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if !epNumber.isEmpty {
                        Text(epNumber)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(uiColor: JF.brand))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color(uiColor: JF.brand).opacity(0.16))
                            .clipShape(Capsule())
                    }
                    if let rt = runtimeString {
                        HStack(spacing: 3) {
                            Image(systemName: "clock")
                                .font(.system(size: 9))
                            Text(rt)
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(Color(uiColor: JF.text3))
                    }
                    if episode.jellyfinItem.isPlayed {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 9))
                            Text("Watched")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundColor(Color(uiColor: JF.success))
                    }
                }

                Text(episode.jellyfinItem.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color(uiColor: JF.text1))
                    .lineLimit(2)

                if let overview = episode.jellyfinItem.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.system(size: 11))
                        .foregroundColor(Color(uiColor: JF.text3))
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Right-side actions: download + play
            HStack(spacing: JF.Spacing.sm) {
                // Download button / state
                Button {
                    switch downloadState {
                    case .none, .failed: onDownload?()
                    case .queued, .downloading: onDeleteDownload?()
                    case .done: onDeleteDownload?()
                    }
                } label: {
                    episodeDownloadIcon
                }
                .buttonStyle(.plain)

                Image(systemName: "play.circle.fill")
                    .font(.system(size: 22, weight: .light))
                    .foregroundColor(Color(uiColor: JF.brand).opacity(0.7))
            }
            .padding(.trailing, JF.Spacing.sm)
        }
        .padding(.horizontal, JF.Spacing.md)
        .padding(.vertical, JF.Spacing.sm)
        .contentShape(Rectangle())
        .background(Color(uiColor: isPressed ? JF.elevated2 : JF.elevated))
        .animation(JF.Motion.springSnappy, value: isPressed)
        .onLongPressGesture(minimumDuration: .infinity, maximumDistance: .infinity, perform: {}, onPressingChanged: { p in
            isPressed = p
        })
        .contextMenu {
            if let onToggleWatched {
                Button(action: onToggleWatched) {
                    if episode.jellyfinItem.isPlayed {
                        Label("Mark as Unwatched", systemImage: "circle")
                    } else {
                        Label("Mark as Watched", systemImage: "checkmark.circle")
                    }
                }
            }
        }
    }

    private var episodeNumberFallback: some View {
        VStack(spacing: 2) {
            Image(systemName: "play.rectangle")
                .font(.system(size: 14, weight: .light))
                .foregroundColor(Color(uiColor: JF.text3))
            if !epNumber.isEmpty {
                Text(epNumber)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Color(uiColor: JF.text3))
            }
        }
    }

    /// Icon shown in the download button — reflects the current download
    /// state for this episode (idle, queued, downloading w/ progress, done,
    /// or failed).
    @ViewBuilder
    private var episodeDownloadIcon: some View {
        switch downloadState {
        case .none:
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 20, weight: .light))
                .foregroundColor(Color(uiColor: JF.text3))

        case .queued:
            Image(systemName: "clock")
                .font(.system(size: 18, weight: .light))
                .foregroundColor(Color(uiColor: JF.text3))

        case .downloading(let progress):
            ZStack {
                Circle()
                    .stroke(Color(uiColor: JF.elevated2), lineWidth: 2)
                    .frame(width: 20, height: 20)
                Circle()
                    .trim(from: 0, to: max(0.02, progress))
                    .stroke(Color(uiColor: JF.brand),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .frame(width: 20, height: 20)
                    .rotationEffect(.degrees(-90))
                Image(systemName: "stop.fill")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundColor(Color(uiColor: JF.text3))
            }
            .animation(JF.Motion.springSnappy, value: progress)

        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20, weight: .light))
                .foregroundColor(Color(uiColor: JF.brand))

        case .failed:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 20, weight: .light))
                .foregroundColor(.red.opacity(0.85))
        }
    }
}
