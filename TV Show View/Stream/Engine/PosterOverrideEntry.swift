//
//  PosterOverrideEntry.swift
//  Grim
//
//  Created by rs on 20/10/2026.
//


//
//  PosterOverrides.swift
//  Custom poster per title (TMDB pick or any image URL), the long-press menu,
//  and the picker sheet. Overrides are keyed by CatalogItem.id, the same id that
//  ContinueEntry and FavoriteEntry use, so one pick covers every screen.
//  Stored in GrimStore (`StoreKey.posters`).
//

import SwiftUI
import UIKit

// MARK: - Store

/// One poster choice. A reset stays as a "removed" record so it syncs; the newest record wins when merging devices.
struct PosterOverrideEntry: Codable, Identifiable, Hashable {
    /// Same as `CatalogItem.id`.
    var id: String
    var url: URL?
    var updated: Date
    var removed: Bool
}

@MainActor
@Observable
final class PosterOverrideStore {
    /// Every record, including removed ones (needed for sync).
    private(set) var records: [String: PosterOverrideEntry] = [:]

    @ObservationIgnored private let store: GrimStore

    init(store: GrimStore = .shared) {
        self.store = store
        if let decoded = store.load([PosterOverrideEntry].self, .posters) {
            records = Self.byID(Self.pruned(decoded))
        } else if let old = UserDefaults.standard.dictionary(forKey: "qrmzi.posterOverrides.v1") as? [String: String] {
            // Very old installs: carry the v1 picks over.
            let now = Date()
            records = old.reduce(into: [:]) { out, pair in
                if let u = URL(string: pair.value) {
                    out[pair.key] = PosterOverrideEntry(id: pair.key, url: u, updated: now, removed: false)
                }
            }
            persist()
        }
    }

    func url(for id: String) -> URL? {
        guard let r = records[id], !r.removed else { return nil }
        return r.url
    }

    func has(_ id: String) -> Bool { url(for: id) != nil }

    func set(_ url: URL, for id: String) {
        records[id] = PosterOverrideEntry(id: id, url: url, updated: Date(), removed: false)
        changed()
    }

    func clear(_ id: String) {
        guard has(id) else { return }
        records[id] = PosterOverrideEntry(id: id, url: nil, updated: Date(), removed: true)
        changed()
    }

    /// The add-on's link changed: keep its records under the new one.
    func moveAddon(from old: String, to new: String) {
        guard let moved = AddonMove.records(records, from: old, to: new, id: \.id, updated: \.updated) else { return }
        records = moved
        persist()
    }

    // MARK: Sync

    /// Copy of every record (resets included), for Drive sync.
    func snapshot() -> [PosterOverrideEntry] { Array(records.values) }

    /// Merges records from another device: per title the most recently changed one wins.
    /// Does not post `streamSyncDirty` (no sync loop).
    func merge(_ remote: [PosterOverrideEntry]) {
        for r in remote {
            if let l = records[r.id], l.updated >= r.updated { continue }
            records[r.id] = r
        }
        records = Self.byID(Self.pruned(Array(records.values)))
        persist()
    }

    // MARK: Internals

    private func changed() {
        persist()
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    private static func byID(_ list: [PosterOverrideEntry]) -> [String: PosterOverrideEntry] {
        Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updated >= b.updated ? a : b })
    }

    /// Reset records older than 180 days are dropped.
    private static func pruned(_ list: [PosterOverrideEntry]) -> [PosterOverrideEntry] {
        let cutoff = Date().addingTimeInterval(-180 * 24 * 60 * 60)
        return list.filter { !($0.removed && $0.updated < cutoff) }
    }

    private func persist() {
        store.save(Array(records.values), .posters)
    }
}

// MARK: - Long-press menu

/// Change / Reset buttons. Used by the modifier below and by menus that already exist (Library, Continue).
struct PosterMenuButtons: View {
    @Environment(StreamingHub.self) private var hub
    let item: CatalogItem

    var body: some View {
        Button { hub.posterEditing = item } label: {
            Label("Change Poster", systemImage: "photo")
        }
        if hub.posters.has(item.id) {
            Button(role: .destructive) {
                withAnimation { hub.posters.clear(item.id) }
            } label: {
                Label("Reset Poster", systemImage: "arrow.uturn.backward")
            }
        }
    }
}

struct PosterMenuModifier: ViewModifier {
    let item: CatalogItem
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.contextMenu { PosterMenuButtons(item: item) }
        } else {
            content
        }
    }
}

// MARK: - Picker sheet

struct PosterPickerSheet: View {
    @Environment(StreamingHub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tmdb = TMDBStore.shared
    let item: CatalogItem

    @State private var query: String
    @State private var hits: [TMDBStore.PosterHit] = []
    @State private var isSearching = false
    @State private var message: String?
    @State private var urlText = ""
    @State private var urlError: String?
    @State private var keyText = ""

    private let columns = [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: 12)]

    init(item: CatalogItem) {
        self.item = item
        _query = State(initialValue: item.name)
    }

    private var isSeries: Bool { ["series", "tv"].contains(item.type.lowercased()) }
    private var current: URL? { hub.posters.url(for: item.id) }

    var body: some View {
        ZStack {
            AppHeaderTheme.backgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if current != nil { resetRow }
                    urlSection
                    tmdbSection
                }
                .padding(16)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
        .preferredColorScheme(.dark)
        .task(id: tmdb.generation) { if tmdb.hasKey { await runSearch() } }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                AppHeaderTheme.eyebrowText("POSTER")
                Text(item.name)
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

    private var resetRow: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            hub.posters.clear(item.id)
            dismiss()
        } label: {
            Label("Use the add-on's poster again", systemImage: "arrow.uturn.backward")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(BS.link)
        }
        .buttonStyle(.plain)
    }

    // MARK: Direct URL

    private var urlSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Image link")
            HStack(spacing: 8) {
                TextField("", text: $urlText, prompt: Text("https://…/poster.jpg").foregroundColor(BS.tertiary))
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundColor(.white)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .onSubmit(useURL)
                Button("Paste") {
                    if let clip = UIPasteboard.general.string { urlText = clip; urlError = nil }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(BS.link)
                Button("Use", action: useURL)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(urlText.trimmingCharacters(in: .whitespaces).isEmpty ? BS.tertiary : BS.link)
                    .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(BS.cardFill)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
            if let urlError {
                Text(urlError).font(.system(size: 12)).foregroundColor(BS.red)
            }
        }
    }

    private func useURL() {
        let text = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else {
            urlError = "That isn't a valid image link."
            return
        }
        choose(url)
    }

    // MARK: TMDB

    private var tmdbSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Search TMDB")
            if !tmdb.hasKey {
                Text("Add your TMDB key to search posters.")
                    .font(.system(size: 13))
                    .foregroundColor(BS.tertiary)
                HStack(spacing: 8) {
                    TextField("", text: $keyText, prompt: Text("API key or read token").foregroundColor(BS.tertiary))
                        .font(.system(size: 14, design: .monospaced))
                        .foregroundColor(.white)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("Save") { tmdb.setKey(keyText) }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(BS.link)
                        .disabled(keyText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(BS.cardFill)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
            } else {
                searchField
                if isSearching && hits.isEmpty {
                    ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 20)
                } else if let message {
                    Text(message).font(.system(size: 13)).foregroundColor(BS.tertiary)
                }
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(hits) { hit in
                        Button {
                            if let url = hit.fullURL { choose(url) }
                        } label: { tile(hit) }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(BS.tertiary)
            TextField("", text: $query, prompt: Text("Title").foregroundColor(BS.tertiary))
                .foregroundColor(.white)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await runSearch() } }
            if isSearching { ProgressView().tint(.white) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(BS.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
    }

    private func tile(_ hit: TMDBStore.PosterHit) -> some View {
        let selected = current != nil && current == hit.fullURL
        return VStack(alignment: .leading, spacing: 6) {
            PosterImage(url: hit.thumbURL, title: hit.title)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(selected ? BS.link : BS.cardStroke, lineWidth: selected ? 2 : 1)
                )
            Text(hit.title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let year = hit.year {
                Text(year).font(.system(size: 10)).foregroundColor(BS.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    private func runSearch() async {
        isSearching = true
        message = nil
        let result = await tmdb.searchPosters(query, preferSeries: isSeries)
        isSearching = false
        guard !Task.isCancelled else { return }
        hits = result.hits
        message = result.error ?? (result.hits.isEmpty ? "No posters found." : nil)
    }

    private func choose(_ url: URL) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        hub.posters.set(url, for: item.id)
        dismiss()
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.2)
            .foregroundColor(BS.tertiary)
    }
}
