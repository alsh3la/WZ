//
//  CustomizerSheet.swift
//  Grim
//
//  Created by rs on 26/10/2026.
//


//
//  CustomizerView.swift
//  Grim
//
//  "Customizer" sheet opened from the title page (next to Favorite).
//  Holds the settings that used to sit in the Episodes header:
//  • Thumbnails   – same dropdown as before: Auto (from title) / From IMDb ID…
//  • Season Layout – same alert as before: episodes per season, with Reset
//

import SwiftUI
import UIKit

struct CustomizerSheet: View {
    let item: CatalogItem
    let detail: MediaDetail
    /// Called after the season layout was saved or reset, so the title page can reset its selection.
    let onLayoutChanged: () -> Void

    @Environment(StreamingHub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tmdb = TMDBStore.shared
    @ObservedObject private var tvmaze = TVMazeStore.shared

    @State private var importing = false
    @State private var importNote: String?
    @State private var showKeyAlert = false
    @State private var keyText = ""
    @State private var showIMDbAlert = false
    @State private var imdbText = ""
    @State private var pendingIMDb: String?
    @State private var showLayoutAlert = false
    @State private var layoutText = ""
    @State private var showTVMazeAlert = false
    @State private var tvmazeText = ""
    @State private var tvmazeBusy = false
    @State private var tvmazeNote: String?
    @State private var showBackdropPicker = false

    var body: some View {
        ZStack {
            AppHeaderTheme.backgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    VStack(spacing: 10) {
                        if isSeries {
                            thumbnailsRow
                            layoutRow
                            tvmazeRow
                        }
                        backdropRow
                    }
                    Text("Thumbnails come from TMDB. Season Layout renumbers add-ons that list a show as one long season. TVMaze supplies episode release dates and ratings. Backdrop is the title page and player background.")
                        .font(.system(size: 12))
                        .foregroundColor(BS.tertiary)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .scrollIndicators(.hidden)
        }
        .preferredColorScheme(.dark)
        .task(id: tvmaze.generation) { if isSeries { await tvmaze.load(tvQuery) } }
        .sheet(isPresented: $showBackdropPicker) {
            BackdropPickerSheet(item: item, title: detail.name).environment(hub)
        }
        .alert("TVMaze Match", isPresented: $showTVMazeAlert) {
            TextField("tt1234567 or tvmaze.com link", text: $tvmazeText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Match") { matchTVMaze(tvmazeText) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Fix a wrong match with the show's IMDb ID or its tvmaze.com link.")
        }
        .alert("TMDB API Key", isPresented: $showKeyAlert) {
            TextField("API key or read token", text: $keyText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Save") {
                tmdb.setKey(keyText)
                importThumbnails(detail, imdbID: pendingIMDb)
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
                if let id = OMDBStore.parseIMDbID(imdbText) { importThumbnails(detail, imdbID: id) }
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
            if SeasonLayoutStore.shared.has(detail.id) {
                Button("Reset", role: .destructive) { resetLayout() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Episodes per season, comma separated. Example: 29, 31")
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                AppHeaderTheme.eyebrowText("CUSTOMIZER")
                Text(detail.name)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(2)
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(BS.secondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(BS.cardFill))
                    .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    /// The original Thumbnails dropdown, options unchanged.
    private var thumbnailsRow: some View {
        Menu {
            Button { importThumbnails(detail) } label: {
                Label("Auto (from title)", systemImage: "text.magnifyingglass")
            }
            Button {
                imdbText = tmdb.imdbOverride(for: detail.itemID) ?? OMDBStore.parseIMDbID(detail.itemID) ?? ""
                showIMDbAlert = true
            } label: {
                Label("From IMDb ID…", systemImage: "number")
            }
        } label: {
            rowLabel("photo.on.rectangle.angled", "Thumbnails",
                     importNote ?? "Import episode stills from TMDB") {
                if importing { ProgressView().tint(BS.link) }
                else { Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .semibold)).foregroundColor(BS.tertiary) }
            }
        }
        .disabled(importing)
    }

    private var layoutRow: some View {
        Button {
            layoutText = currentLayoutText()
            showLayoutAlert = true
        } label: {
            let current = currentLayoutText()
            rowLabel("list.number", "Season Layout",
                     SeasonLayoutStore.shared.has(detail.id) ? "Custom: \(current)" : "Automatic: \(current)") {
                Image(systemName: "pencil").font(.system(size: 13, weight: .semibold)).foregroundColor(BS.tertiary)
            }
        }
        .buttonStyle(.plain)
    }

    private var backdropRow: some View {
        Button { showBackdropPicker = true } label: {
            rowLabel("photo.on.rectangle.angled", "Backdrop",
                     hub.backdrops.has(item.id) ? "Custom" : "Automatic: TMDB or the add-on's own") {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundColor(BS.tertiary)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: TVMaze

    private var isSeries: Bool { detail.episodes.count > 1 }

    private var tvQuery: TVMazeQuery { tvmaze.query(showKey: detail.itemID, title: detail.name) }

    private var tvmazeRow: some View {
        Menu {
            Button { refreshTVMaze() } label: {
                Label("Refresh from TVMaze", systemImage: "arrow.clockwise")
            }
            if let imdb = knownIMDbID, !tvmaze.isPinned(for: tvQuery) {
                Button { matchTVMaze(imdb) } label: {
                    Label("Match with \(imdb)", systemImage: "bolt.fill")
                }
            }
            Button {
                tvmazeText = knownIMDbID ?? ""
                showTVMazeAlert = true
            } label: {
                Label("Match by IMDb ID or Link…", systemImage: "number")
            }
            if tvmaze.isPinned(for: tvQuery) {
                Button(role: .destructive) {
                    Task { await tvmaze.clearPin(for: tvQuery) }
                } label: {
                    Label("Use Automatic Match", systemImage: "arrow.uturn.backward")
                }
            }
        } label: {
            rowLabel("tv", "TVMaze", tvmazeSubtitle) {
                if tvmazeBusy { ProgressView().tint(BS.link) }
                else { Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .semibold)).foregroundColor(BS.tertiary) }
            }
        }
        .disabled(!tvmaze.isEnabled || tvmazeBusy)
    }

    /// The IMDb id already known for this show: the one pinned under Thumbnails, else the add-on's own id.
    private var knownIMDbID: String? {
        tmdb.imdbOverride(for: detail.itemID) ?? OMDBStore.parseIMDbID(detail.itemID)
    }

    private var tvmazeSubtitle: String {
        if !tvmaze.isEnabled { return "Off. Turn it on in Discover › API Keys." }
        if let tvmazeNote { return tvmazeNote }
        if tvmazeBusy { return "Loading…" }
        guard let show = tvmaze.show(for: tvQuery) else { return "No match yet. Refresh, or match it by hand." }
        let count = tvmaze.episodes(for: tvQuery).filter { !$0.isSpecial }.count
        var bits = [show.name, "\(count) episodes"]
        if let r = show.ratingValue { bits.append(String(format: "★ %.1f", r)) }
        let how = tvmaze.isPinned(for: tvQuery) ? "Pinned" : (tvQuery.imdbID != nil ? "By IMDb ID" : "By title")
        return "\(how): " + bits.joined(separator: " · ")
    }

    private func flashTVMazeNote(_ text: String) {
        tvmazeNote = text
        Task {
            try? await Task.sleep(for: .seconds(4))
            if tvmazeNote == text { tvmazeNote = nil }
        }
    }

    private func refreshTVMaze() {
        guard !tvmazeBusy else { return }
        tvmazeBusy = true
        Task {
            await tvmaze.reload(tvQuery)
            tvmazeBusy = false
            let ok = tvmaze.show(for: tvQuery) != nil
            flashTVMazeNote(ok ? "Refreshed." : (tvmaze.lastError ?? "No match on TVMaze."))
            UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .warning)
        }
    }

    private func matchTVMaze(_ text: String) {
        guard !tvmazeBusy else { return }
        tvmazeBusy = true
        Task {
            let show = await tvmaze.pin(text, for: tvQuery)
            tvmazeBusy = false
            flashTVMazeNote(show.map { "Matched \($0.name)." } ?? (tvmaze.lastError ?? "Couldn't match that."))
            UINotificationFeedbackGenerator().notificationOccurred(show != nil ? .success : .warning)
        }
    }

    private func rowLabel<T: View>(_ symbol: String, _ title: String, _ subtitle: String,
                                   @ViewBuilder trailing: () -> T) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(BS.link)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(BS.tertiary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            trailing()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(BS.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
        .contentShape(Rectangle())
    }

    // MARK: Season layout

    private func currentLayoutText() -> String {
        let regular = detail.episodes.filter { $0.season != 0 }
        return Dictionary(grouping: regular, by: \.season)
            .sorted { $0.key < $1.key }
            .map { String($0.value.count) }
            .joined(separator: ", ")
    }

    private func saveLayout() {
        let sizes = layoutText
            .split(whereSeparator: { !$0.isNumber })
            .compactMap { Int($0) }
            .filter { $0 > 0 }
        guard !sizes.isEmpty else { return }
        SeasonLayoutStore.shared.set(sizes, for: detail.id)
        afterLayoutChange()
    }

    private func resetLayout() {
        SeasonLayoutStore.shared.clear(detail.id)
        afterLayoutChange()
    }

    private func afterLayoutChange() {
        onLayoutChanged()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: TMDB thumbnails

    /// `imdbID` nil = automatic (clears any pinned ID); a value pins that IMDb ID for this show.
    private func importThumbnails(_ d: MediaDetail, imdbID manual: String? = nil) {
        guard tmdb.hasKey else { pendingIMDb = manual; keyText = ""; showKeyAlert = true; return }
        guard !importing else { return }
        importing = true
        importNote = nil
        let pinChanged = tmdb.imdbOverride(for: d.itemID) != manual
        tmdb.setIMDbOverride(manual, for: d.itemID)
        // TVMaze reuses the same IMDb ID: look the show up with it right away.
        if pinChanged { Task { await tvmaze.rematch(tvQuery) } }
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
}
