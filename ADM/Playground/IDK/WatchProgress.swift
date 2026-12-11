//
//  WatchLibrary.swift
//  Grim
//
//  Watch Library: every saved Playground recipe becomes a source you can browse and watch in Grim,
//  with no Worker or Stremio needed.
//
//    Home     Continue Watching · My List · one row per recipe (its catalog) · See All grid
//    Search   one query runs on every recipe that has a search step, results grouped by source
//    Detail   poster, info, genres, description, My List, seasons + episodes with progress
//    Sources  the recipe's streams role; playable media first, web pages open in a browser tab
//    Player   AVPlayer with the stream's headers; position saved every 5 s, resumes where you left off
//
//  Runs recipes through `StremioPreview.liveSource(for:)` (same runner as the Playground preview).
//  Opened from the browser's "…" menu › Watch Library.
//
//  Requires iOS 17+.
//

import SwiftUI
import AVKit

// MARK: - Models

struct WatchProgress: Codable, Identifiable, Hashable {
    /// recipe id + video id
    var id: String { "\(recipeID.uuidString)|\(videoID)" }
    var recipeID: UUID
    /// The catalog item (series / movie) this video belongs to.
    var item: PGCatalogItem
    /// Episode id ("<meta>:<s>:<e>") or the movie's own id.
    var videoID: String
    var label: String
    var position: Double
    var duration: Double
    var updated = Date()

    var fraction: Double { duration > 0 ? min(1, position / duration) : 0 }
    var isFinished: Bool { duration > 0 && position / duration > 0.92 }
}

struct SavedTitle: Codable, Identifiable, Hashable {
    var id: String { "\(recipeID.uuidString)|\(item.id)" }
    var recipeID: UUID
    var item: PGCatalogItem
    var added = Date()
}

/// One catalog item together with the recipe it came from.
struct WatchLibraryEntry: Identifiable, Hashable {
    var id: String { "\(recipeID.uuidString)|\(item.id)" }
    var recipeID: UUID
    var item: PGCatalogItem
}

// MARK: - Store

@MainActor
final class WatchLibraryStore: ObservableObject {
    static let shared = WatchLibraryStore()
    private let d = UserDefaults.standard

    /// Saved recipes that can list something (catalog or search step).
    @Published private(set) var recipes: [Recipe] = []
    @Published private(set) var hiddenRecipes: Set<UUID> { didSet { save(Array(hiddenRecipes), "wl.hidden") } }
    @Published private(set) var progress: [WatchProgress] { didSet { save(progress, "wl.progress") } }
    @Published private(set) var myList: [SavedTitle] { didSet { save(myList, "wl.myList") } }

    private var sources: [UUID: StremioPreviewSource] = [:]

    private init() {
        hiddenRecipes = Set(Self.load("wl.hidden") ?? [UUID]())
        progress = Self.load("wl.progress") ?? []
        myList = Self.load("wl.myList") ?? []
        reloadRecipes()
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { d.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: Recipes & sources

    func reloadRecipes() {
        recipes = PlaygroundStore.shared.loadRecipes().filter { r in
            r.steps.contains { $0.role == .catalog || $0.role == .search }
        }
        sources = [:]   // pick up edits made in the Playground
    }

    var visibleRecipes: [Recipe] { recipes.filter { !hiddenRecipes.contains($0.id) } }

    func recipe(_ id: UUID) -> Recipe? { recipes.first { $0.id == id } }

    func source(for id: UUID) -> StremioPreviewSource? {
        if let s = sources[id] { return s }
        guard let r = recipe(id) else { return nil }
        let s = StremioPreview.liveSource(for: r)
        sources[id] = s
        return s
    }

    func setHidden(_ id: UUID, _ hidden: Bool) {
        if hidden { hiddenRecipes.insert(id) } else { hiddenRecipes.remove(id) }
    }

    // MARK: My List

    func isSaved(_ entry: WatchLibraryEntry) -> Bool { myList.contains { $0.id == entry.id } }

    func toggleSaved(_ entry: WatchLibraryEntry) {
        if let i = myList.firstIndex(where: { $0.id == entry.id }) {
            myList.remove(at: i)
        } else {
            myList.insert(SavedTitle(recipeID: entry.recipeID, item: entry.item), at: 0)
        }
    }

    // MARK: Progress

    func progress(recipe: UUID, videoID: String) -> WatchProgress? {
        progress.first { $0.recipeID == recipe && $0.videoID == videoID }
    }

    /// In-progress videos, newest first, one per title (the latest episode watched).
    var continueWatching: [WatchProgress] {
        var seen = Set<String>()
        return progress.sorted { $0.updated > $1.updated }.filter { p in
            guard !p.isFinished, p.position > 20 else { return false }
            return seen.insert("\(p.recipeID)|\(p.item.id)").inserted
        }
    }

    func record(_ p: WatchProgress) {
        var list = progress.filter { $0.id != p.id }
        list.insert(p, at: 0)
        progress = Array(list.prefix(300))
    }

    func removeFromContinue(_ p: WatchProgress) {
        progress.removeAll { $0.recipeID == p.recipeID && $0.item.id == p.item.id && !$0.isFinished }
    }
}

// MARK: - Player

/// Presents AVPlayerViewController and saves the position while it plays.
@MainActor
final class WatchPlayer: NSObject, AVPlayerViewControllerDelegate {
    static let shared = WatchPlayer()
    private var player: AVPlayer?
    private var observer: Any?
    private var current: WatchProgress?
    /// Picture in Picture keeps playing after the player screen closes.
    private var inPictureInPicture = false

    func play(_ stream: StreamItem, progress: WatchProgress) {
        guard let url = URL(string: stream.url),
              let presenter = BrowserViewModel.topViewController() else { return }
        stop()
        inPictureInPicture = false
        var options: [String: Any] = [:]
        if !stream.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = stream.headers }
        let player = AVPlayer(playerItem: AVPlayerItem(asset: AVURLAsset(url: url, options: options)))
        self.player = player
        self.current = progress

        // Resume a few seconds before where it stopped, unless it was finished.
        if progress.position > 20, !progress.isFinished {
            player.seek(to: CMTime(seconds: max(0, progress.position - 5), preferredTimescale: 600))
        }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 600),
                                                  queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.save(time: time) }
        }

        let controller = AVPlayerViewController()
        controller.player = player
        controller.delegate = self
        controller.allowsPictureInPicturePlayback = true
        presenter.present(controller, animated: true) { player.play() }
    }

    private func save(time: CMTime) {
        guard var p = current, let item = player?.currentItem else { return }
        let duration = item.duration.seconds
        guard time.seconds.isFinite, time.seconds > 0 else { return }
        p.position = time.seconds
        if duration.isFinite, duration > 0 { p.duration = duration }
        p.updated = Date()
        current = p
        WatchLibraryStore.shared.record(p)
    }

    func stop() {
        if let player { save(time: player.currentTime()) }
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        player?.pause()
        player = nil
        current = nil
    }

    // MARK: AVPlayerViewControllerDelegate (called on the main thread)

    /// Player screen closed (not cancelled, not into PiP): save the spot and release the player.
    nonisolated func playerViewController(_ playerViewController: AVPlayerViewController,
                                          willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
        coordinator.animate(alongsideTransition: nil) { ctx in
            guard !ctx.isCancelled else { return }
            Task { @MainActor in
                if !WatchPlayer.shared.inPictureInPicture { WatchPlayer.shared.stop() }
            }
        }
    }

    nonisolated func playerViewControllerDidStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        Task { @MainActor in WatchPlayer.shared.inPictureInPicture = true }
    }

    nonisolated func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        Task { @MainActor in
            WatchPlayer.shared.inPictureInPicture = false
            // PiP closed with the player screen gone: we're done.
            if playerViewController.presentingViewController == nil { WatchPlayer.shared.stop() }
        }
    }
}

// MARK: - Shared look

private enum WL {
    static let bg = Color.black
    static let card = Color.white.opacity(0.06)
    static let text = Color.white
    static let secondary = Color.white.opacity(0.55)
    static let accent = Color(red: 0.36, green: 0.82, blue: 0.98)
    static let gradient = LinearGradient(colors: [Color(red: 0.36, green: 0.82, blue: 0.98), Color(red: 0.27, green: 0.55, blue: 1.0)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// Poster with the site's Referer / User-Agent (StremioImageLoader caches).
struct LibraryPoster: View {
    let url: String?
    let recipeID: UUID
    var cornerRadius: CGFloat = 10
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(WL.card)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "film").font(.system(size: 22)).foregroundColor(WL.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: url) {
            guard let url, !url.isEmpty else { image = nil; return }
            let source = WatchLibraryStore.shared.source(for: recipeID)
            image = await StremioImageLoader.shared.image(url, referer: source?.referer, userAgent: source?.userAgent)
        }
        .accessibilityHidden(true)
    }
}

private struct WatchLibraryPosterCard: View {
    let entry: WatchLibraryEntry
    var progress: Double? = nil
    var width: CGFloat = 112

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LibraryPoster(url: entry.item.poster, recipeID: entry.recipeID)
                .frame(width: width, height: width * 1.48)
                .overlay(alignment: .bottom) {
                    if let progress, progress > 0 {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.25))
                                Capsule().fill(WL.gradient).frame(width: g.size.width * progress)
                            }
                        }
                        .frame(height: 3)
                        .padding(6)
                    }
                }
            Text(entry.item.name)
                .font(.footnote.weight(.semibold))
                .foregroundColor(WL.text)
                .lineLimit(2)
                .frame(width: width, alignment: .leading)
            if let year = entry.item.year, !year.isEmpty {
                Text(year).font(.caption2).foregroundColor(WL.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(entry.item.name + (progress.map { ", \(Int($0 * 100)) percent watched" } ?? ""))
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Home

struct WatchLibraryView: View {
    /// Opens a web page (a stream that isn't direct media) in a browser tab.
    let onOpenInBrowser: (URL) -> Void
    @ObservedObject private var store = WatchLibraryStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var submitted = ""
    @State private var showSources = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if store.recipes.isEmpty {
                        emptyState
                    } else if !submitted.isEmpty {
                        WatchLibrarySearchResultsView(query: submitted)
                    } else {
                        if !store.continueWatching.isEmpty { continueRow }
                        if !store.myList.isEmpty { myListRow }
                        ForEach(store.visibleRecipes) { recipe in
                            RecipeRow(recipe: recipe)
                        }
                    }
                }
                .padding(.vertical, 16)
            }
            .background(WL.bg.ignoresSafeArea())
            .navigationTitle("Watch Library")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .searchable(text: $query, prompt: "Search all sources")
            .onSubmit(of: .search) { submitted = query.trimmingCharacters(in: .whitespacesAndNewlines) }
            .onChange(of: query) { _, q in if q.isEmpty { submitted = "" } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { showSources = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("Sources")
                }
            }
            .navigationDestination(for: WatchLibraryEntry.self) { entry in
                LibraryDetailView(entry: entry, onOpenInBrowser: onOpenInBrowser)
            }
            .navigationDestination(for: Recipe.self) { recipe in
                RecipeGridView(recipe: recipe)
            }
            .sheet(isPresented: $showSources) { SourcesSheet() }
            .refreshable { store.reloadRecipes() }
        }
        .tint(WL.accent)
        .preferredColorScheme(.dark)
        .onAppear { store.reloadRecipes() }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "play.tv").font(.system(size: 44)).foregroundStyle(WL.gradient)
            Text("No sources yet").font(.title3.bold()).foregroundColor(WL.text)
            Text("Build a recipe in the Playground with a catalog or search step and save it. Every saved recipe shows up here as a source you can browse and watch.")
                .font(.subheadline).foregroundColor(WL.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .padding(.top, 80)
    }

    private var continueRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            RowHeader(title: "Continue Watching", subtitle: nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(store.continueWatching) { p in
                        let entry = WatchLibraryEntry(recipeID: p.recipeID, item: p.item)
                        NavigationLink(value: entry) {
                            VStack(alignment: .leading, spacing: 2) {
                                WatchLibraryPosterCard(entry: entry, progress: p.fraction)
                                Text(p.label).font(.caption2).foregroundColor(WL.secondary).lineLimit(1).frame(width: 112, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) { store.removeFromContinue(p) } label: {
                                Label("Remove from Continue Watching", systemImage: "xmark")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var myListRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            RowHeader(title: "My List", subtitle: nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(store.myList) { saved in
                        let entry = WatchLibraryEntry(recipeID: saved.recipeID, item: saved.item)
                        NavigationLink(value: entry) { WatchLibraryPosterCard(entry: entry) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

private struct RowHeader: View {
    let title: String
    let subtitle: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.title3.bold()).foregroundColor(WL.text)
            if let subtitle { Text(subtitle).font(.caption).foregroundColor(WL.secondary) }
        }
        .padding(.horizontal, 16)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One recipe's first catalog page as a horizontal row.
private struct RecipeRow: View {
    let recipe: Recipe
    @State private var items: [PGCatalogItem] = []
    @State private var error: String?
    @State private var loading = true

    private var host: String? { recipe.baseURL.flatMap { URL(string: $0)?.host }?.replacingOccurrences(of: "www.", with: "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                RowHeader(title: recipe.name, subtitle: host)
                Spacer()
                if recipe.steps.contains(where: { $0.role == .catalog }) {
                    NavigationLink(value: recipe) {
                        Text("See All").font(.subheadline.weight(.semibold))
                    }
                    .padding(.trailing, 16)
                }
            }
            if loading {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(0..<5, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 10).fill(WL.card).frame(width: 112, height: 166)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .redacted(reason: .placeholder)
            } else if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundColor(.orange)
                    .padding(.horizontal, 16)
                    .onTapGesture { Task { await load() } }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(items, id: \.id) { item in
                            NavigationLink(value: WatchLibraryEntry(recipeID: recipe.id, item: item)) {
                                WatchLibraryPosterCard(entry: WatchLibraryEntry(recipeID: recipe.id, item: item))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
        .task(id: recipe.id) { await load() }
    }

    private func load() async {
        guard let source = WatchLibraryStore.shared.source(for: recipe.id) else { return }
        loading = true
        error = nil
        do {
            if recipe.steps.contains(where: { $0.role == .catalog }) {
                items = try await source.catalog(search: nil, skip: 0)
                if items.isEmpty { error = "Nothing listed right now. Tap to retry." }
            } else {
                error = "Search-only source. Use the search field."
            }
        } catch {
            self.error = ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) + " Tap to retry."
        }
        loading = false
    }
}

/// Full catalog of one recipe, with infinite scroll.
private struct RecipeGridView: View {
    let recipe: Recipe
    @State private var items: [PGCatalogItem] = []
    @State private var loading = false
    @State private var reachedEnd = false
    @State private var error: String?

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12, alignment: .top)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    NavigationLink(value: WatchLibraryEntry(recipeID: recipe.id, item: item)) {
                        WatchLibraryPosterCard(entry: WatchLibraryEntry(recipeID: recipe.id, item: item), width: 104)
                    }
                    .buttonStyle(.plain)
                    .onAppear { if index >= items.count - 6 { Task { await loadMore() } } }
                }
            }
            .padding(16)
            if loading { ProgressView().padding() }
            if let error { Text(error).font(.footnote).foregroundColor(.orange).padding() }
        }
        .background(WL.bg.ignoresSafeArea())
        .navigationTitle(recipe.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { if items.isEmpty { await loadMore() } }
    }

    private func loadMore() async {
        guard !loading, !reachedEnd, let source = WatchLibraryStore.shared.source(for: recipe.id) else { return }
        loading = true
        do {
            let page = try await source.catalog(search: nil, skip: items.count)
            let known = Set(items.map(\.id))
            let fresh = page.filter { !known.contains($0.id) }
            if fresh.isEmpty { reachedEnd = true }
            items += fresh
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            reachedEnd = true
        }
        loading = false
    }
}

/// One query on every visible recipe with a search step, in parallel; results grouped by source.
private struct WatchLibrarySearchResultsView: View {
    let query: String
    @ObservedObject private var store = WatchLibraryStore.shared
    @State private var results: [UUID: [PGCatalogItem]] = [:]
    @State private var errors: [UUID: String] = [:]
    @State private var pending: Set<UUID> = []

    private var searchable: [Recipe] { store.visibleRecipes.filter { r in r.steps.contains { $0.role == .search } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if searchable.isEmpty {
                Text("None of your sources has a search step. Add one in the Playground to search here.")
                    .font(.subheadline).foregroundColor(WL.secondary).padding(.horizontal, 16)
            }
            ForEach(searchable) { recipe in
                VStack(alignment: .leading, spacing: 10) {
                    RowHeader(title: recipe.name, subtitle: subtitle(recipe.id))
                    if let list = results[recipe.id], !list.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(list, id: \.id) { item in
                                    NavigationLink(value: WatchLibraryEntry(recipeID: recipe.id, item: item)) {
                                        WatchLibraryPosterCard(entry: WatchLibraryEntry(recipeID: recipe.id, item: item))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    } else if pending.contains(recipe.id) {
                        ProgressView().padding(.horizontal, 16)
                    }
                }
            }
        }
        .task(id: query) { await search() }
    }

    private func subtitle(_ id: UUID) -> String? {
        if let e = errors[id] { return e }
        if pending.contains(id) { return "Searching…" }
        if let n = results[id]?.count { return n == 0 ? "No results" : "\(n) result\(n == 1 ? "" : "s")" }
        return nil
    }

    private func search() async {
        results = [:]
        errors = [:]
        pending = Set(searchable.map(\.id))
        await withTaskGroup(of: Void.self) { group in
            for recipe in searchable {
                group.addTask { @MainActor in
                    guard let source = WatchLibraryStore.shared.source(for: recipe.id) else { return }
                    do {
                        results[recipe.id] = try await source.catalog(search: query, skip: 0)
                    } catch {
                        errors[recipe.id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    }
                    pending.remove(recipe.id)
                }
            }
        }
    }
}

/// Show / hide recipes in the Library.
private struct SourcesSheet: View {
    @ObservedObject private var store = WatchLibraryStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section(footer: Text("Saved Playground recipes with a catalog or search step. Hidden sources stay in the Playground.")) {
                    ForEach(store.recipes) { r in
                        Toggle(isOn: Binding(get: { !store.hiddenRecipes.contains(r.id) },
                                             set: { store.setHidden(r.id, !$0) })) {
                            VStack(alignment: .leading) {
                                Text(r.name)
                                Text(r.contentType.capitalized).font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Detail

struct LibraryDetailView: View {
    let entry: WatchLibraryEntry
    let onOpenInBrowser: (URL) -> Void
    @ObservedObject private var store = WatchLibraryStore.shared
    @State private var meta: MetaItem?
    @State private var error: String?
    @State private var season = 1
    @State private var expanded = false
    @State private var picking: StreamRequest?

    struct StreamRequest: Identifiable {
        let id = UUID()
        let videoID: String
        let label: String
    }

    private var seasons: [Int] { Array(Set((meta?.episodes ?? []).map(\.season))).sorted() }
    private var episodes: [EpisodeItem] {
        (meta?.episodes ?? []).filter { $0.season == season }.sorted { $0.episode < $1.episode }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                actions
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundColor(.orange)
                        .onTapGesture { Task { await load() } }
                }
                if let d = meta?.description, !d.isEmpty {
                    Text(d)
                        .font(.subheadline).foregroundColor(WL.text.opacity(0.85))
                        .lineLimit(expanded ? nil : 4)
                        .onTapGesture { withAnimation { expanded.toggle() } }
                }
                if let genres = meta?.genres, !genres.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(genres, id: \.self) { g in
                            Text(g).font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Capsule().fill(WL.card))
                        } }
                    }
                }
                if !(meta?.episodes.isEmpty ?? true) { episodeList }
            }
            .padding(16)
        }
        .background(alignment: .top) { backdrop }
        .background(WL.bg.ignoresSafeArea())
        .navigationTitle(meta?.name ?? entry.item.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { if meta == nil { await load() } }
        .sheet(item: $picking) { req in
            StreamPickerSheet(entry: entry, videoID: req.videoID, label: req.label, onOpenInBrowser: onOpenInBrowser)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var backdrop: some View {
        LibraryPoster(url: meta?.background ?? meta?.poster ?? entry.item.poster, recipeID: entry.recipeID, cornerRadius: 0)
            .frame(height: 320)
            .blur(radius: 28)
            .opacity(0.45)
            .overlay(LinearGradient(colors: [.clear, .black], startPoint: .center, endPoint: .bottom))
            .ignoresSafeArea(edges: .top)
            .clipped()
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 14) {
            LibraryPoster(url: meta?.poster ?? entry.item.poster, recipeID: entry.recipeID)
                .frame(width: 120, height: 178)
                .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
            VStack(alignment: .leading, spacing: 6) {
                Text(meta?.name ?? entry.item.name).font(.title2.bold()).foregroundColor(WL.text).lineLimit(3)
                let info = [meta?.releaseInfo ?? entry.item.year, (meta?.type ?? entry.item.type).capitalized,
                            store.recipe(entry.recipeID)?.name]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                Text(info).font(.caption).foregroundColor(WL.secondary)
                if meta == nil && error == nil { ProgressView().padding(.top, 4) }
            }
        }
        .padding(.top, 60)
    }

    private var isSeries: Bool { !(meta?.episodes.isEmpty ?? true) }

    /// Resume the latest episode / the movie, or start the first episode.
    private var primary: (videoID: String, label: String, title: String)? {
        guard let meta else { return nil }
        if isSeries {
            let watched = store.progress.filter { $0.recipeID == entry.recipeID && $0.item.id == entry.item.id }
                .sorted { $0.updated > $1.updated }.first
            if let w = watched, !w.isFinished { return (w.videoID, w.label, "Resume \(w.label)") }
            let all = meta.episodes.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
            if let w = watched, let i = all.firstIndex(where: { $0.id == w.videoID }), i + 1 < all.count {
                let next = all[i + 1]
                return (next.id, "S\(next.season) E\(next.episode)", "Play S\(next.season) E\(next.episode)")
            }
            guard let first = all.first else { return nil }
            return (first.id, "S\(first.season) E\(first.episode)", "Play S\(first.season) E\(first.episode)")
        }
        let p = store.progress(recipe: entry.recipeID, videoID: entry.item.id)
        return (entry.item.id, meta.name, (p.map { !$0.isFinished && $0.position > 20 } ?? false) ? "Resume" : "Play")
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                if let p = primary { picking = StreamRequest(videoID: p.videoID, label: p.label) }
            } label: {
                Label(primary?.title ?? "Play", systemImage: "play.fill")
                    .font(.headline).foregroundColor(.black)
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .background(Capsule().fill(WL.gradient))
            }
            .disabled(primary == nil)
            .opacity(primary == nil ? 0.5 : 1)

            Button { store.toggleSaved(entry) } label: {
                Image(systemName: store.isSaved(entry) ? "checkmark" : "plus")
                    .font(.headline).foregroundColor(WL.text)
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(WL.card))
            }
            .accessibilityLabel(store.isSaved(entry) ? "Remove from My List" : "Add to My List")
        }
    }

    private var episodeList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Episodes").font(.title3.bold())
                Spacer()
                if seasons.count > 1 {
                    Menu {
                        ForEach(seasons, id: \.self) { s in Button("Season \(s)") { season = s } }
                    } label: {
                        Label("Season \(season)", systemImage: "chevron.down").font(.subheadline.weight(.semibold))
                    }
                }
            }
            ForEach(episodes, id: \.id) { ep in
                let p = store.progress(recipe: entry.recipeID, videoID: ep.id)
                Button {
                    picking = StreamRequest(videoID: ep.id, label: "S\(ep.season) E\(ep.episode)")
                } label: {
                    HStack(spacing: 12) {
                        Text("\(ep.episode)").font(.headline.monospacedDigit()).foregroundColor(WL.secondary).frame(width: 30)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ep.title ?? "Episode \(ep.episode)").font(.subheadline.weight(.medium)).foregroundColor(WL.text).lineLimit(2)
                            if let p, p.fraction > 0 {
                                GeometryReader { g in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.white.opacity(0.15))
                                        Capsule().fill(WL.gradient).frame(width: g.size.width * p.fraction)
                                    }
                                }
                                .frame(height: 3)
                            }
                        }
                        Spacer()
                        Image(systemName: p?.isFinished == true ? "checkmark.circle.fill" : "play.circle")
                            .font(.title3).foregroundStyle(p?.isFinished == true ? AnyShapeStyle(Color.green) : AnyShapeStyle(WL.gradient))
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WL.card))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Episode \(ep.episode), \(ep.title ?? "")\(p?.isFinished == true ? ", watched" : "")")
            }
        }
    }

    private func load() async {
        guard let source = store.source(for: entry.recipeID) else {
            error = "This source was deleted from the Playground."
            return
        }
        error = nil
        do {
            let m = try await source.meta(id: entry.item.id)
            meta = m
            // Open on the season of the latest watched episode.
            let last = store.progress.filter { $0.recipeID == entry.recipeID && $0.item.id == entry.item.id }
                .sorted { $0.updated > $1.updated }.first
            let lastSeason = last.flatMap { splitVideoID($0.videoID).season }
            season = lastSeason.flatMap { s in m.episodes.contains { $0.season == s } ? s : nil }
                ?? Array(Set(m.episodes.map(\.season))).sorted().first ?? 1
        } catch {
            self.error = ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) + " Tap to retry."
        }
    }
}

// MARK: - Streams

private struct StreamPickerSheet: View {
    let entry: WatchLibraryEntry
    let videoID: String
    let label: String
    let onOpenInBrowser: (URL) -> Void
    @ObservedObject private var store = WatchLibraryStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var streams: [StreamItem] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    HStack { ProgressView(); Text("Finding sources…").foregroundColor(.secondary) }
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundColor(.orange)
                } else if streams.isEmpty {
                    Text("No sources found for this video.").foregroundColor(.secondary)
                }
                ForEach(streams, id: \.self) { s in
                    Button { open(s) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: s.isDirectMedia ? "play.fill" : "safari")
                                .foregroundStyle(WL.gradient).frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.name ?? s.title ?? URL(string: s.url)?.host ?? "Source")
                                    .foregroundColor(.primary).lineLimit(1)
                                Text([s.quality, s.title, s.isHLS ? "HLS" : nil, s.isDirectMedia ? nil : "Opens in browser"]
                                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundColor(.secondary).lineLimit(2)
                            }
                        }
                    }
                }
            }
            .navigationTitle(label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .task { await load() }
    }

    private func load() async {
        guard let source = store.source(for: entry.recipeID) else { loading = false; return }
        let parts = splitVideoID(videoID)
        do {
            let all = try await source.streams(id: parts.base, season: parts.season, episode: parts.episode)
            streams = all.filter(\.isDirectMedia) + all.filter { !$0.isDirectMedia }
            loading = false
            // One playable source: start it straight away.
            if streams.count == 1, let only = streams.first, only.isDirectMedia { open(only) }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            loading = false
        }
    }

    private func open(_ s: StreamItem) {
        if s.isDirectMedia {
            let previous = store.progress(recipe: entry.recipeID, videoID: videoID)
            let p = previous ?? WatchProgress(recipeID: entry.recipeID, item: entry.item, videoID: videoID,
                                              label: label, position: 0, duration: 0)
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { WatchPlayer.shared.play(s, progress: p) }
        } else if let url = URL(string: s.url) {
            dismiss()
            onOpenInBrowser(url)
        }
    }
}
