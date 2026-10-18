//
//  PrivateLibraryView.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  PrivateLibraryView.swift
//  "My Private Library": favorite TV shows and movies.
//  • FavoriteEntry      – one saved title (Codable, persisted, synced)
//  • FavoritesStore     – the saved list (UserDefaults), owned by StreamingHub
//  • LibraryRoute       – navigation value pushed from Discover
//  • PrivateLibraryView – poster grid with All / TV Shows / Movies filter
//
//  Drive: favorites travel inside the Stream Continue Watching file
//  (StreamDriveSync.swift). Removals are kept as small "removed" records so a title
//  you removed on one device is not brought back by another device's older copy.
//

import SwiftUI

// MARK: - Model

struct FavoriteEntry: Codable, Identifiable, Hashable {
    /// Same as `CatalogItem.id`.
    var id: String
    var itemID: String
    var type: String
    var name: String
    var poster: URL?
    var addonID: String
    var addonName: String
    var added: Date
    /// Last change (added, re-added or removed). The newest record wins when merging devices.
    var updated: Date
    /// A removed title stays as a record so the removal syncs; it is never shown.
    var removed: Bool

    init(id: String, itemID: String, type: String, name: String, poster: URL?,
         addonID: String, addonName: String, added: Date, updated: Date, removed: Bool = false) {
        self.id = id
        self.itemID = itemID
        self.type = type
        self.name = name
        self.poster = poster
        self.addonID = addonID
        self.addonName = addonName
        self.added = added
        self.updated = updated
        self.removed = removed
    }

    // Tolerant decoding: files saved before `updated` / `removed` existed still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        itemID = try c.decode(String.self, forKey: .itemID)
        type = try c.decode(String.self, forKey: .type)
        name = try c.decode(String.self, forKey: .name)
        poster = try c.decodeIfPresent(URL.self, forKey: .poster)
        addonID = try c.decode(String.self, forKey: .addonID)
        addonName = try c.decode(String.self, forKey: .addonName)
        added = try c.decode(Date.self, forKey: .added)
        updated = try c.decodeIfPresent(Date.self, forKey: .updated) ?? added
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
    }

    var catalogItem: CatalogItem {
        CatalogItem(itemID: itemID, type: type, name: name, poster: poster, addonID: addonID, addonName: addonName)
    }

    var isMovie: Bool { type.lowercased() == "movie" }
    var isShow: Bool { ["series", "tv"].contains(type.lowercased()) }
}

@MainActor
@Observable
final class FavoritesStore {
    /// Every record, including removed ones (needed for sync).
    private(set) var records: [FavoriteEntry] = []

    /// What the Library shows: not removed, newest first.
    var entries: [FavoriteEntry] {
        records.filter { !$0.removed }.sorted { $0.added > $1.added }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    init(defaults: UserDefaults = .standard, key: String = "qrmzi.favorites.v1") {
        self.defaults = defaults
        self.key = key
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([FavoriteEntry].self, from: data) {
            records = Self.pruned(decoded)
        }
    }

    func contains(_ id: String) -> Bool { records.contains { $0.id == id && !$0.removed } }

    func toggle(_ item: CatalogItem) {
        if contains(item.id) { remove(item.id) } else { add(item) }
    }

    func add(_ item: CatalogItem) {
        let now = Date()
        if let i = records.firstIndex(where: { $0.id == item.id }) {
            guard records[i].removed else { return }
            records[i].removed = false          // re-added after a removal
            records[i].added = now
            records[i].updated = now
            records[i].name = item.name
            records[i].poster = item.poster ?? records[i].poster
        } else {
            records.append(
                FavoriteEntry(id: item.id, itemID: item.itemID, type: item.type, name: item.name,
                              poster: item.poster, addonID: item.addonID, addonName: item.addonName,
                              added: now, updated: now)
            )
        }
        persist()
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    func remove(_ id: String) {
        guard let i = records.firstIndex(where: { $0.id == id }), !records[i].removed else { return }
        records[i].removed = true
        records[i].updated = Date()
        persist()
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    /// Copy of every record (removals included), for Drive sync.
    func snapshot() -> [FavoriteEntry] { records }

    /// Merges records from another device: per title the most recently changed one wins,
    /// so adds and removals both follow. Does not post `streamSyncDirty` (no sync loop).
    func merge(_ remote: [FavoriteEntry]) {
        var byID: [String: FavoriteEntry] = [:]
        for e in records { byID[e.id] = e }
        for r in remote {
            if let l = byID[r.id], l.updated >= r.updated { continue }
            byID[r.id] = r
        }
        records = Self.pruned(Array(byID.values))
        persist()
    }

    /// Removed records older than 180 days are dropped.
    private static func pruned(_ list: [FavoriteEntry]) -> [FavoriteEntry] {
        let cutoff = Date().addingTimeInterval(-180 * 24 * 60 * 60)
        return list.filter { !($0.removed && $0.updated < cutoff) }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: key) }
    }
}

// MARK: - Navigation

struct LibraryRoute: Hashable {}

// MARK: - Screen

struct PrivateLibraryView: View {
    @Environment(StreamingHub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @Environment(\.streamBottomInset) private var bottomInset   // floating tab bar height
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case shows = "TV Shows"
        case movies = "Movies"
        var id: String { rawValue }
    }

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 12)]

    private var visible: [FavoriteEntry] {
        let all = hub.favorites.entries
        switch filter {
        case .all: return all
        case .shows: return all.filter(\.isShow)
        case .movies: return all.filter(\.isMovie)
        }
    }

    var body: some View {
        BSScreen(
            eyebrow: "LIBRARY · PRIVATE",
            title: "My Library",
            onBack: { dismiss() }
        ) {
            filterChips
            if visible.isEmpty {
                BSEmpty(symbol: "heart", text: emptyText)
            } else {
                Text("\(visible.count) \(visible.count == 1 ? "title" : "titles")")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(BS.tertiary)
                    .padding(.horizontal, 4)
                grid
            }
            Color.clear.frame(height: bottomInset)   // last row scrolls clear of the tab bar
        }
        .swipeBack()
    }

    private var emptyText: String {
        switch filter {
        case .all: return "No favorites yet. Open a title and tap Add To Favorite."
        case .shows: return "No favorite TV shows yet."
        case .movies: return "No favorite movies yet."
        }
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases) { f in
                    ChipButton(title: f.rawValue, isSelected: filter == f) { filter = f }
                }
            }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(visible) { entry in
                NavigationLink(value: entry.catalogItem) { PosterCard(item: entry.catalogItem) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            withAnimation { hub.favorites.remove(entry.id) }
                        } label: {
                            Label("Remove from Favorites", systemImage: "heart.slash")
                        }
                    }
            }
        }
    }
}
