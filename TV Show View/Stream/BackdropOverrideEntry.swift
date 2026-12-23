//
//  BackdropOverrides.swift
//  Grim
//
//  Custom backdrop per title (TMDB pick or any image URL). Keyed by CatalogItem.id.
//  Used by the title page header and by the player's boot / pause backdrop.
//
//  Records keep a "removed" flag and a timestamp (same shape as PosterOverrideStore). A reset syncs as a
//  "removed" record and the newest record wins when merging devices (StreamContinueBundle.backdrops).
//  Stored in GrimStore (`StoreKey.backdrops`).
//

import SwiftUI
import UIKit

// MARK: - Store

struct BackdropOverrideEntry: Codable, Identifiable, Hashable {
    /// Same as `CatalogItem.id`.
    var id: String
    var url: URL?
    var updated: Date
    var removed: Bool
}

@MainActor
@Observable
final class BackdropOverrideStore {
    private(set) var records: [String: BackdropOverrideEntry] = [:]

    @ObservationIgnored private let store: GrimStore

    init(store: GrimStore = .shared) {
        self.store = store
        if let decoded = store.load([BackdropOverrideEntry].self, .backdrops) {
            records = Self.byID(Self.pruned(decoded))
        }
    }

    func url(for id: String) -> URL? {
        guard let r = records[id], !r.removed else { return nil }
        return r.url
    }

    func has(_ id: String) -> Bool { url(for: id) != nil }

    func set(_ url: URL, for id: String) {
        records[id] = BackdropOverrideEntry(id: id, url: url, updated: Date(), removed: false)
        persist()
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    func clear(_ id: String) {
        guard has(id) else { return }
        records[id] = BackdropOverrideEntry(id: id, url: nil, updated: Date(), removed: true)
        persist()
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    /// The add-on's link changed: keep its records under the new one.
    func moveAddon(from old: String, to new: String) {
        guard let moved = AddonMove.records(records, from: old, to: new, id: \.id, updated: \.updated) else { return }
        records = moved
        persist()
    }

    func snapshot() -> [BackdropOverrideEntry] { Array(records.values) }

    func merge(_ remote: [BackdropOverrideEntry]) {
        for r in remote {
            if let l = records[r.id], l.updated >= r.updated { continue }
            records[r.id] = r
        }
        records = Self.byID(Self.pruned(Array(records.values)))
        persist()
    }

    private static func byID(_ list: [BackdropOverrideEntry]) -> [String: BackdropOverrideEntry] {
        Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updated >= b.updated ? a : b })
    }

    private static func pruned(_ list: [BackdropOverrideEntry]) -> [BackdropOverrideEntry] {
        let cutoff = Date().addingTimeInterval(-180 * 24 * 60 * 60)
        return list.filter { !($0.removed && $0.updated < cutoff) }
    }

    private func persist() {
        store.save(Array(records.values), .backdrops)
    }
}

// MARK: - Picker sheet

struct BackdropPickerSheet: View {
    @Environment(StreamingHub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tmdb = TMDBStore.shared
    let item: CatalogItem
    /// The title the search starts with (the loaded detail's name).
    let title: String

    @State private var query: String
    @State private var hits: [TMDBStore.BackdropHit] = []
    @State private var isSearching = false
    @State private var message: String?
    @State private var urlText = ""
    @State private var urlError: String?
    @State private var keyText = ""

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 12)]

    init(item: CatalogItem, title: String) {
        self.item = item
        self.title = title
        _query = State(initialValue: title)
    }

    private var isSeries: Bool { item.type.lowercased() != "movie" }
    private var current: URL? { hub.backdrops.url(for: item.id) }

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
                AppHeaderTheme.eyebrowText("BACKDROP")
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
            hub.backdrops.clear(item.id)
            dismiss()
        } label: {
            Label("Use the automatic backdrop again", systemImage: "arrow.uturn.backward")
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
                TextField("", text: $urlText, prompt: Text("https://…/backdrop.jpg").foregroundColor(BS.tertiary))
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
                Text("Add your TMDB key to browse backdrops.")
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
                LazyVGrid(columns: columns, spacing: 12) {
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

    private func tile(_ hit: TMDBStore.BackdropHit) -> some View {
        let selected = current != nil && current == hit.fullURL
        return PosterImage(url: hit.thumbURL, title: "")
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? BS.link : BS.cardStroke, lineWidth: selected ? 2 : 1)
            )
            .contentShape(Rectangle())
    }

    private func runSearch() async {
        isSearching = true
        message = nil
        // The IMDb id only applies while the search text is still the title's own name.
        let sameTitle = query.trimmingCharacters(in: .whitespacesAndNewlines) == title.trimmingCharacters(in: .whitespacesAndNewlines)
        let imdb = sameTitle ? (tmdb.imdbOverride(for: item.itemID) ?? OMDBStore.parseIMDbID(item.itemID)) : nil
        let result = await tmdb.searchBackdrops(query, preferSeries: isSeries, imdbID: imdb)
        isSearching = false
        guard !Task.isCancelled else { return }
        hits = result.hits
        message = result.error ?? (result.hits.isEmpty ? "No backdrops found." : nil)
    }

    private func choose(_ url: URL) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        hub.backdrops.set(url, for: item.id)
        dismiss()
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.2)
            .foregroundColor(BS.tertiary)
    }
}
