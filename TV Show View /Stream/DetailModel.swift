//
//  DetailModel.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  MediaDetailView.swift
//  Title page: backdrop, meta, action dock (Resume / Favorite / Restart), overview,
//  season picker, episodes. The dock itself lives in DetailActionDock.swift.
//

import SwiftUI
import UIKit

@MainActor
@Observable
final class DetailModel {
    enum Phase {
        case loading
        case loaded(MediaDetail)
        case failed(String)
    }

    private(set) var phase: Phase = .loading

    func load(_ item: CatalogItem, client: QrmziClient) async {
        phase = .loading
        do { phase = .loaded(try await client.detail(for: item)) }
        catch { phase = .failed(error.localizedDescription) }
    }
}

struct MediaDetailView: View {
    let item: CatalogItem
    @Environment(\.dismiss) private var dismiss
    @Environment(StreamingHub.self) private var hub
    @Environment(\.streamBottomInset) private var bottomInset   // floating tab bar height
    @State private var model = DetailModel()
    @State private var selectedSeason: Int?
    @State private var selecting = false
    @State private var selectedIDs: Set<String> = []
    @ObservedObject private var tmdb = TMDBStore.shared
    @State private var importing = false
    @State private var importNote: String?
    @State private var showKeyAlert = false
    @State private var keyText = ""
    @State private var showIMDbAlert = false
    @State private var imdbText = ""
    @State private var pendingIMDb: String?
    @State private var showLayoutAlert = false
    @State private var layoutText = ""
    @State private var layoutVersion = 0

    private var rawDetail: MediaDetail? {
        if case .loaded(let d) = model.phase { return d }
        return nil
    }

    /// Add-on detail with the saved season layout applied (numbers only; ids untouched).
    private var detail: MediaDetail? {
        _ = layoutVersion          // local layout change
        _ = hub.progressVersion    // Drive sync merged a layout from another device
        guard let d = rawDetail else { return nil }
        return SeasonLayoutStore.shared.apply(to: d)
    }

    var body: some View {
        ZStack(alignment: .top) {
            AppHeaderTheme.backgroundView()
            backdrop
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Color.clear.frame(height: 190)
                    titleBlock
                    // Until the dock is available (it needs the episode list), the heart is still reachable.
                    if detail == nil { favoritePill }
                    switch model.phase {
                    case .loading: ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 30)
                    case .failed(let message): failure(message)
                    case .loaded: if let d = detail { loaded(d) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40 + bottomInset)   // last episode must scroll clear of the tab bar
            }
            .scrollIndicators(.hidden)
            backButton
            markBar
        }
        .animation(.easeInOut(duration: 0.2), value: selectedIDs.isEmpty)
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .swipeBack()
        .alert("TMDB API Key", isPresented: $showKeyAlert) {
            TextField("API key or read token", text: $keyText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Save") {
                tmdb.setKey(keyText)
                if let d = detail { importThumbnails(d, imdbID: pendingIMDb) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Needed to import episode thumbnails.")
        }
        .alert("IMDb ID", isPresented: $showIMDbAlert) {
            TextField("tt1234567 or IMDb link", text: $imdbText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Import") {
                guard let d = detail else { return }
                if let id = OMDBStore.parseIMDbID(imdbText) { importThumbnails(d, imdbID: id) }
                else { importNote = "That isn't a valid IMDb ID." }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Fetch this show's thumbnails from TMDB using its IMDb ID.")
        }
        .alert("Season Layout", isPresented: $showLayoutAlert) {
            TextField("29, 31", text: $layoutText)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
            Button("Save") { saveLayout() }
            if let d = detail, SeasonLayoutStore.shared.has(d.id) {
                Button("Reset", role: .destructive) { resetLayout(d) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Episodes per season, comma separated. Example: 29, 31")
        }
        .task {
            await model.load(item, client: hub.client)
            if let d = detail, selectedSeason == nil { selectedSeason = hub.target(for: d).episode.season }
            if let d = rawDetail { hub.prefetchBackdrop(for: d) }   // backdrop ready before Play is tapped
        }
    }

    // MARK: Pieces

    private var backdrop: some View {
        PosterImage(url: detail?.background ?? detail?.poster ?? item.poster, title: item.name)
            .frame(height: 360)
            .opacity(0.85)
            .overlay(LinearGradient(colors: [.clear, AppHeaderTheme.backgroundGradient[1]],
                                    startPoint: .center, endPoint: .bottom))
            .ignoresSafeArea(edges: .top)
    }

    private var backButton: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(detail?.name ?? item.name)
                .font(.system(size: 32, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
            let bits = [item.type.capitalized, detail?.releaseInfo] + (detail?.genres.prefix(3).map { Optional($0) } ?? [])
            Text(bits.compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(BS.secondary)
        }
    }

    // MARK: Favorite

    /// Keeps `item.id` (so the Library entry matches the catalog entry) but prefers the
    /// fuller name / poster once the detail has loaded.
    private var favoriteItem: CatalogItem {
        CatalogItem(itemID: item.itemID, type: item.type,
                    name: detail?.name ?? item.name,
                    poster: detail?.poster ?? item.poster,
                    addonID: item.addonID, addonName: item.addonName)
    }

    private func toggleFavorite() {
        hub.favorites.toggle(favoriteItem)
    }

    private var favoritePill: some View {
        FavoritePill(isOn: hub.favorites.contains(item.id), action: toggleFavorite)
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 12) {
            Text(message).font(.system(size: 14)).foregroundColor(BS.red).multilineTextAlignment(.center)
            Button("Try Again") { Task { await model.load(item, client: hub.client) } }
                .foregroundColor(BS.link)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 20)
    }

    @ViewBuilder
    private func loaded(_ d: MediaDetail) -> some View {
        let _ = hub.progressVersion   // refresh Resume after the player closes
        if d.itemID != item.itemID {   // the add-on answered for a different id than we asked for
            Text("The add-on returned “\(d.itemID)” for the requested “\(item.itemID)”.")
                .font(.system(size: 12))
                .foregroundColor(.orange)
        }
        actionDock(d)
        if !d.overview.isEmpty {
            Text(d.overview)
                .font(.system(size: 15))
                .foregroundColor(BS.secondary)
                .lineSpacing(3)
        }
        if d.episodes.count > 1 { episodes(d) }
    }

    // MARK: Action dock

    private func actionDock(_ d: MediaDetail) -> some View {
        let target = hub.target(for: d)
        let ep = target.episode
        let entry = hub.engine.progress.entry(for: ep.id)
        let single = d.episodes.count == 1

        var ratio = 0.0
        if target.resuming, let e = entry, e.duration > 0 { ratio = min(e.position / e.duration, 1) }

        let headline = single
            ? (target.resuming ? "Pick up where you left off" : "Watch now")
            : "S\(ep.season) · E\(ep.number)"

        var bits: [String] = []
        if !single { bits.append(ep.title) }
        if target.resuming, let e = entry, e.duration > e.position {
            bits.append("\(max(Int((e.duration - e.position) / 60), 1)) min left")
        }

        return DetailActionDock(
            resuming: target.resuming,
            headline: headline,
            subline: bits.isEmpty ? nil : bits.joined(separator: " · "),
            ratio: ratio,
            isFavorite: hub.favorites.contains(item.id),
            onPlay: { hub.play(ep, in: d) },
            onRestart: {
                hub.engine.progress.clear(ep.id)   // forget the saved position, then start from 0
                hub.play(ep, in: d)
            },
            onToggleFavorite: toggleFavorite
        )
    }

    private func episodes(_ d: MediaDetail) -> some View {
        let seasons = Array(Set(d.episodes.map(\.season))).sorted { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) }
        let current = selectedSeason ?? seasons.first ?? 1
        let list = d.episodes.filter { $0.season == current }
        return VStack(alignment: .leading, spacing: 12) {
            selectionHeader(list)
            if seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasons, id: \.self) { s in
                            ChipButton(title: s == 0 ? "Specials" : "Season \(s)", isSelected: s == current) { selectedSeason = s }
                        }
                    }
                }
            }
            BSCard {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, ep in
                    if index > 0 { BSDivider() }
                    EpisodeRow(episode: ep, selectionMode: selecting, isSelected: selectedIDs.contains(ep.id), showTitle: d.name) {
                        if selecting { toggleSelection(ep.id) } else { hub.play(ep, in: d) }
                    }
                    .contextMenu {
                        let watched = hub.engine.progress.isWatched(ep.id)
                        Button { setWatched([ep.id], !watched, in: d) } label: {
                            Label(watched ? "Mark as Unwatched" : "Mark as Watched",
                                  systemImage: watched ? "eye.slash" : "checkmark.circle")
                        }
                        Button {
                            if let i = d.episodes.firstIndex(where: { $0.id == ep.id }) {
                                setWatched(d.episodes[...i].map(\.id), true, in: d)
                            }
                        } label: { Label("Mark Up to Here as Watched", systemImage: "checkmark.circle.fill") }
                        Button { startSelecting(with: ep.id) } label: { Label("Select Episodes", systemImage: "checklist") }
                    }
                }
            }
        }
    }

    // MARK: Select & mark watched

    private func selectionHeader(_ list: [Episode]) -> some View {
        let allSelected = !list.isEmpty && list.allSatisfy { selectedIDs.contains($0.id) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                Text(selecting ? (selectedIDs.isEmpty ? "Select episodes" : "\(selectedIDs.count) selected") : "Episodes")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                Spacer()
                if selecting {
                    Button(allSelected ? "None" : "All") {
                        if allSelected { list.forEach { selectedIDs.remove($0.id) } }
                        else { list.forEach { selectedIDs.insert($0.id) } }
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(BS.link)
                } else if let d = detail {
                    Menu {
                        Button { importThumbnails(d) } label: {
                            Label("Auto (from title)", systemImage: "text.magnifyingglass")
                        }
                        Button {
                            imdbText = tmdb.imdbOverride(for: d.itemID) ?? OMDBStore.parseIMDbID(d.itemID) ?? ""
                            showIMDbAlert = true
                        } label: {
                            Label("From IMDb ID…", systemImage: "number")
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if importing { ProgressView().tint(BS.link).scaleEffect(0.7) }
                            else { Image(systemName: "photo.on.rectangle.angled") }
                            Text("Thumbnails")
                        }
                    }
                    .disabled(importing)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(BS.link)
                    Button {
                        layoutText = currentLayoutText(d)
                        showLayoutAlert = true
                    } label: {
                        Image(systemName: "list.number")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(BS.link)
                }
                Button(selecting ? "Done" : "Select") {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation { selecting.toggle() }
                    if !selecting { selectedIDs = [] }
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(BS.link)
            }
            if let importNote {
                Text(importNote).font(.system(size: 12)).foregroundColor(BS.tertiary)
            }
        }
    }

    // MARK: Season layout

    private func currentLayoutText(_ d: MediaDetail) -> String {
        let regular = d.episodes.filter { $0.season != 0 }
        return Dictionary(grouping: regular, by: \.season)
            .sorted { $0.key < $1.key }
            .map { String($0.value.count) }
            .joined(separator: ", ")
    }

    private func saveLayout() {
        guard let d = rawDetail else { return }
        let sizes = layoutText
            .split(whereSeparator: { !$0.isNumber })
            .compactMap { Int($0) }
            .filter { $0 > 0 }
        guard !sizes.isEmpty else { return }
        SeasonLayoutStore.shared.set(sizes, for: d.id)
        afterLayoutChange()
    }

    private func resetLayout(_ d: MediaDetail) {
        SeasonLayoutStore.shared.clear(d.id)
        afterLayoutChange()
    }

    private func afterLayoutChange() {
        selectedSeason = 1
        selectedIDs = []
        layoutVersion += 1
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: TMDB thumbnails

    /// `imdbID` nil = automatic (clears any pinned ID); a value pins that IMDb ID for this show.
    private func importThumbnails(_ d: MediaDetail, imdbID manual: String? = nil) {
        guard tmdb.hasKey else { pendingIMDb = manual; keyText = ""; showKeyAlert = true; return }
        guard !importing else { return }
        importing = true
        importNote = nil
        tmdb.setIMDbOverride(manual, for: d.itemID)
        Task {
            let imdb = OMDBStore.parseIMDbID(d.itemID)
            for s in Set(d.episodes.map(\.season)).sorted() {
                await tmdb.reloadSeason(showKey: d.itemID, title: d.name, imdbID: imdb, season: s)
            }
            let got = d.episodes.filter {
                tmdb.stillURL(showKey: d.itemID, imdbID: imdb, season: $0.season, episode: $0.number) != nil
            }.count
            importing = false
            if got > 0 {
                importNote = "Imported \(got) of \(d.episodes.count) thumbnails" + (manual.map { " (\($0))." } ?? ".")
            } else {
                importNote = tmdb.lastError ?? "No thumbnails found on TMDB for this title."
            }
            UINotificationFeedbackGenerator().notificationOccurred(got > 0 ? .success : .warning)
        }
    }

    private func toggleSelection(_ id: String) {
        UISelectionFeedbackGenerator().selectionChanged()
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }

    private func startSelecting(with id: String) {
        withAnimation { selecting = true }
        selectedIDs = [id]
    }

    private func setWatched(_ ids: [String], _ watched: Bool, in d: MediaDetail) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if watched { hub.engine.progress.markWatched(ids) } else { hub.engine.progress.markUnwatched(ids) }
        hub.progressChanged()
        // Everything watched: nothing left to continue.
        if d.episodes.allSatisfy({ hub.engine.progress.isWatched($0.id) }) { hub.history.remove(item.id) }
    }

    /// Floating action once something is selected: marks watched, or unwatched when all selected already are.
    @ViewBuilder private var markBar: some View {
        if selecting, !selectedIDs.isEmpty, let d = detail {
            let _ = hub.progressVersion
            let ids = Array(selectedIDs)
            let allWatched = ids.allSatisfy { hub.engine.progress.isWatched($0) }
            VStack {
                Spacer()
                Button {
                    setWatched(ids, !allWatched, in: d)
                    withAnimation { selecting = false }
                    selectedIDs = []
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: allWatched ? "eye.slash.fill" : "checkmark.circle.fill")
                        Text(allWatched ? "Mark \(ids.count) as Unwatched" : "Mark \(ids.count) as Watched")
                    }
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(.black)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .background(Capsule().fill(Color.white))
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                }
                .buttonStyle(DockPressStyle())
            }
            .padding(.bottom, 16 + bottomInset)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
