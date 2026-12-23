//
//  PrivateLibraryView.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  PrivateLibraryView.swift
//  "My Private Library": favorite TV shows and movies, plus your own collections.
//  • FavoriteEntry      – one saved title (Codable, persisted, synced)
//  • FavoritesStore     – the saved list (GrimStore `StoreKey.favorites`), owned by StreamingHub
//  • LibraryCollection  – a named, user-made group of favorites
//  • CollectionsStore   – the collections (GrimStore `StoreKey.collections`), owned by StreamingHub
//  • LibraryRoute       – navigation value pushed from Discover
//  • PrivateLibraryView – poster grid with All / TV Shows / Movies / your collections
//
//  Drive: favorites travel inside the Stream Continue Watching file
//  (StreamDriveSync.swift). Removals are kept as small "removed" records so a title
//  you removed on one device is not brought back by another device's older copy.
//  Collections ride in the same file (StreamContinueBundle.collections), with the same removal records.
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

    /// Titles that left the Library in the last 180 days, latest first.
    var removedEntries: [FavoriteEntry] {
        records.filter(\.removed).sorted { $0.updated > $1.updated }
    }

    @ObservationIgnored private let store: GrimStore

    init(store: GrimStore = .shared) {
        self.store = store
        if let decoded = store.load([FavoriteEntry].self, .favorites) {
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

    /// The add-on's link changed: keep its titles under the new one.
    func moveAddon(from old: String, to new: String) {
        let byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updated >= b.updated ? a : b })
        guard let moved = AddonMove.records(byID, from: old, to: new, id: \.id, updated: \.updated) else { return }
        records = moved.values.map { e in
            var e = e
            if e.addonID == old { e.addonID = new }
            return e
        }
        persist()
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
        store.save(records, .favorites)
    }
}

// MARK: - Collections

/// A named group of favorites the user builds by hand ("Weekend", "Anime", "Kids"…).
/// Synced like favorites: the newest record wins, and a deleted collection stays as a small
/// "removed" record so the deletion reaches other devices.
struct LibraryCollection: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    /// `FavoriteEntry.id` values, in the order they were added.
    var itemIDs: [String]
    var created: Date
    /// Last change (created, renamed, titles added / removed, deleted).
    var updated: Date
    var removed: Bool

    init(id: String, name: String, itemIDs: [String], created: Date, updated: Date, removed: Bool = false) {
        self.id = id
        self.name = name
        self.itemIDs = itemIDs
        self.created = created
        self.updated = updated
        self.removed = removed
    }

    // Tolerant decoding: collections saved before `updated` / `removed` existed still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        itemIDs = try c.decodeIfPresent([String].self, forKey: .itemIDs) ?? []
        created = try c.decode(Date.self, forKey: .created)
        updated = try c.decodeIfPresent(Date.self, forKey: .updated) ?? created
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
    }
}

@MainActor
@Observable
final class CollectionsStore {
    /// Every record, including deleted ones (needed for sync).
    private(set) var records: [LibraryCollection] = []

    /// What the Library shows: not deleted, in creation order.
    var collections: [LibraryCollection] {
        records.filter { !$0.removed }.sorted { $0.created < $1.created }
    }

    @ObservationIgnored private let store: GrimStore

    static let maxNameLength = 40

    init(store: GrimStore = .shared) {
        self.store = store
        if let decoded = store.load([LibraryCollection].self, .collections) {
            records = Self.pruned(decoded)
        }
    }

    /// Trimmed, single-spaced, capped. Empty means unusable.
    static func clean(_ name: String) -> String {
        let collapsed = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(collapsed.prefix(maxNameLength))
    }

    func collection(_ id: String) -> LibraryCollection? { records.first { $0.id == id && !$0.removed } }

    private func existing(named name: String, except id: String? = nil) -> LibraryCollection? {
        records.first { !$0.removed && $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Creates a collection. A name that already exists returns that collection instead (no duplicates).
    @discardableResult
    func create(name: String) -> LibraryCollection? {
        let n = Self.clean(name)
        guard !n.isEmpty else { return nil }
        if let found = existing(named: n) { return found }
        let now = Date()
        let c = LibraryCollection(id: UUID().uuidString, name: n, itemIDs: [], created: now, updated: now)
        records.append(c)
        changed()
        return c
    }

    /// False when the name is empty or another collection already uses it.
    @discardableResult
    func rename(_ id: String, to name: String) -> Bool {
        let n = Self.clean(name)
        guard !n.isEmpty, existing(named: n, except: id) == nil else { return false }
        return mutate(id) { $0.name = n }
    }

    func delete(_ id: String) {
        mutate(id) { $0.removed = true; $0.itemIDs = [] }
    }

    func contains(_ itemID: String, in id: String) -> Bool {
        collection(id)?.itemIDs.contains(itemID) ?? false
    }

    func add(_ itemID: String, to id: String) {
        guard !contains(itemID, in: id) else { return }
        mutate(id) { $0.itemIDs.append(itemID) }
    }

    func remove(_ itemID: String, from id: String) {
        guard contains(itemID, in: id) else { return }
        mutate(id) { $0.itemIDs.removeAll { $0 == itemID } }
    }

    func toggle(_ itemID: String, in id: String) {
        if contains(itemID, in: id) { remove(itemID, from: id) } else { add(itemID, to: id) }
    }

    /// The add-on's link changed: point at the moved favorites.
    func moveAddon(from old: String, to new: String) {
        var changed = false
        for i in records.indices where records[i].itemIDs.contains(where: { $0.hasPrefix(old + "|") }) {
            var seen = Set<String>()
            records[i].itemIDs = records[i].itemIDs
                .map { AddonMove.key($0, from: old, to: new) ?? $0 }
                .filter { seen.insert($0).inserted }
            records[i].updated = Date()
            changed = true
        }
        if changed { persist() }
    }

    // MARK: Sync

    /// Copy of every record (deletions included), for Drive sync.
    func snapshot() -> [LibraryCollection] { records }

    /// Merges records from another device: per collection the most recently changed one wins.
    /// Two collections with the same name made separately on two devices are folded into the older one.
    /// Does not post `streamSyncDirty` unless it had to fold (no sync loop).
    func merge(_ remote: [LibraryCollection]) {
        var byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for r in remote {
            if let l = byID[r.id], l.updated >= r.updated { continue }
            byID[r.id] = r
        }
        var list = Array(byID.values)

        var keeper: [String: Int] = [:]
        var folded = false
        let live = list.indices.filter { !list[$0].removed }.sorted { list[$0].created < list[$1].created }
        for i in live {
            let name = list[i].name.lowercased()
            if let k = keeper[name] {
                for id in list[i].itemIDs where !list[k].itemIDs.contains(id) { list[k].itemIDs.append(id) }
                list[k].updated = Date()
                list[i].removed = true
                list[i].itemIDs = []
                list[i].updated = Date()
                folded = true
            } else {
                keeper[name] = i
            }
        }
        records = Self.pruned(list)
        persist()
        if folded { NotificationCenter.default.post(name: .streamSyncDirty, object: nil) }
    }

    // MARK: Internals

    /// Applies `body` to a live collection, stamps it and saves. False when it doesn't exist.
    @discardableResult
    private func mutate(_ id: String, _ body: (inout LibraryCollection) -> Void) -> Bool {
        guard let i = records.firstIndex(where: { $0.id == id && !$0.removed }) else { return false }
        body(&records[i])
        records[i].updated = Date()
        changed()
        return true
    }

    private func changed() {
        persist()
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    /// Deleted records older than 180 days are dropped.
    private static func pruned(_ list: [LibraryCollection]) -> [LibraryCollection] {
        let cutoff = Date().addingTimeInterval(-180 * 24 * 60 * 60)
        return list.filter { !($0.removed && $0.updated < cutoff) }
    }

    private func persist() {
        store.save(records, .collections)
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
    @State private var editor: NameEditor?
    @State private var draftName = ""
    @State private var deleteTarget: LibraryCollection?
    /// "Clear List" hides older removals here; their records stay, since sync needs them.
    @AppStorage("library.removed.hiddenBefore") private var removedHiddenBefore = 0.0

    enum Filter: Hashable {
        case all, shows, movies
        case collection(String)   // LibraryCollection.id
        case removed              // recently removed titles, to bring back
    }

    /// The name dialog: a new collection (optionally adding one title to it) or a rename.
    private enum NameEditor {
        case create(adding: String?)
        case rename(String)
    }

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 12)]

    /// A deleted collection can't stay selected.
    private var activeFilter: Filter {
        if case .collection(let id) = filter, hub.collections.collection(id) == nil { return .all }
        if filter == .removed, recentlyRemoved.isEmpty { return .all }
        return filter
    }

    private var recentlyRemoved: [FavoriteEntry] {
        hub.favorites.removedEntries.filter { $0.updated.timeIntervalSince1970 > removedHiddenBefore }
    }

    private var visible: [FavoriteEntry] {
        let all = hub.favorites.entries
        switch activeFilter {
        case .all: return all
        case .shows: return all.filter(\.isShow)
        case .movies: return all.filter(\.isMovie)
        case .collection(let id):
            let ids = Set(hub.collections.collection(id)?.itemIDs ?? [])
            return all.filter { ids.contains($0.id) }
        case .removed: return recentlyRemoved
        }
    }

    var body: some View {
        BSScreen(
            eyebrow: "LIBRARY · PRIVATE",
            title: "My Library",
            onBack: { dismiss() }
        ) {
            calendarLink
            downloadsLink
            filterChips
            if visible.isEmpty {
                BSEmpty(symbol: emptySymbol, text: emptyText)
            } else {
                Text("\(visible.count) \(visible.count == 1 ? "title" : "titles")")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(BS.tertiary)
                    .padding(.horizontal, 4)
                if activeFilter == .removed { removedGrid } else { grid }
            }
            Color.clear.frame(height: bottomInset)   // last row scrolls clear of the tab bar
        }
        .swipeBack()
        // TVCalendarRoute is registered in StreamingRootView (so Discover's rail can open it too).
        .navigationDestination(for: DownloadsRoute.self) { _ in DownloadsView() }
        .alert(editorTitle, isPresented: Binding(get: { editor != nil }, set: { if !$0 { editor = nil } })) {
            TextField("Collection name", text: $draftName)
            Button("Save") { commitEditor() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete \"\(deleteTarget?.name ?? "collection")\"?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Collection", role: .destructive) {
                if let target = deleteTarget {
                    if case .collection(target.id) = filter { filter = .all }
                    withAnimation { hub.collections.delete(target.id) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The titles stay in your favorites.")
        }
    }

    private var emptySymbol: String {
        if case .collection = activeFilter { return "folder" }
        return "heart"
    }

    private var emptyText: String {
        switch activeFilter {
        case .all: return "No favorites yet. Open a title and tap Add To Favorite."
        case .shows: return "No favorite TV shows yet."
        case .movies: return "No favorite movies yet."
        case .collection: return "Nothing in this collection yet. Press and hold a title and choose Add to Collection."
        case .removed: return "Nothing was removed."
        }
    }

    // MARK: TV Calendar

    /// Pushes the full-screen TV Calendar (air times from Trakt / TVMaze) for the favorite TV shows.
    private var calendarLink: some View {
        let count = hub.favorites.entries.filter(\.isShow).count
        return NavigationLink(value: TVCalendarRoute()) {
            HStack(spacing: 12) {
                Image(systemName: "calendar")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(BS.link)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("TV Calendar")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                    Text(count == 0 ? "Favorite a TV show to see when it airs"
                                    : "Air times for \(count) favorite \(count == 1 ? "show" : "shows")")
                        .font(.system(size: 12))
                        .foregroundColor(BS.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(BS.tertiary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(BS.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
    }

    // MARK: Downloads

    /// Pushes Downloads (offline episodes and movies).
    private var downloadsLink: some View {
        let manager = DownloadManager.shared
        let ready = manager.records.values.filter { $0.state == .done }.count
        let active = manager.activeCount
        let detail: String = {
            if active > 0 { return "Downloading \(active) · \(ready) ready" }
            if ready > 0 { return "\(ready) ready to watch offline" }
            return "Save episodes and movies to watch offline"
        }()
        return NavigationLink(value: DownloadsRoute()) {
            HStack(spacing: 12) {
                Image(systemName: active > 0 ? "arrow.down.circle.dotted" : "arrow.down.circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(BS.link)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Downloads")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundColor(BS.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(BS.tertiary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(BS.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
    }

    // MARK: Chips

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ChipButton(title: "All", isSelected: activeFilter == .all) { filter = .all }
                ChipButton(title: "TV Shows", isSelected: activeFilter == .shows) { filter = .shows }
                ChipButton(title: "Movies", isSelected: activeFilter == .movies) { filter = .movies }
                ForEach(hub.collections.collections) { c in
                    ChipButton(title: chipTitle(c), isSelected: activeFilter == .collection(c.id)) {
                        filter = .collection(c.id)
                    }
                    .contextMenu {
                        Button { draftName = c.name; editor = .rename(c.id) } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button(role: .destructive) { deleteTarget = c } label: {
                            Label("Delete Collection", systemImage: "trash")
                        }
                    }
                }
                ChipButton(title: "+ New", isSelected: false) { draftName = ""; editor = .create(adding: nil) }
                let gone = recentlyRemoved.count
                if gone > 0 {
                    ChipButton(title: "Removed · \(gone)", isSelected: activeFilter == .removed) { filter = .removed }
                }
            }
        }
    }

    /// Name plus how many of its titles are still in favorites.
    private func chipTitle(_ c: LibraryCollection) -> String {
        let live = Set(hub.favorites.entries.map(\.id))
        let count = c.itemIDs.filter { live.contains($0) }.count
        return count > 0 ? "\(c.name) · \(count)" : c.name
    }

    // MARK: Name dialog

    private var editorTitle: String {
        if case .rename = editor { return "Rename Collection" }
        return "New Collection"
    }

    private func commitEditor() {
        guard let editor else { return }
        switch editor {
        case .create(let adding):
            guard let c = hub.collections.create(name: draftName) else { return }
            if let adding { hub.collections.add(adding, to: c.id) }
            filter = .collection(c.id)
        case .rename(let id):
            hub.collections.rename(id, to: draftName)
        }
    }

    // MARK: Recently removed

    private var removedGrid: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button { withAnimation { removedHiddenBefore = Date().timeIntervalSince1970 } } label: {
                Text("Clear List")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(BS.link)
                    .frame(minHeight: 44)
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.plain)
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(visible) { entry in
                    VStack(spacing: 8) {
                        PosterCard(item: entry.catalogItem, menu: false).opacity(0.6)
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation { hub.favorites.add(entry.catalogItem) }
                        } label: {
                            Text("Restore")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(Capsule().fill(BS.toggleTint))
                        }
                        .buttonStyle(CardPressStyle())
                        .accessibilityLabel("Restore \(entry.name)")
                    }
                }
            }
        }
    }

    // MARK: Grid

    private var grid: some View {
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(visible) { entry in
                NavigationLink(value: entry.catalogItem) {
                    PosterCard(item: entry.catalogItem, menu: false,
                               cornerOverlay: entry.isShow ? AnyView(UnwatchedBadge(item: entry.catalogItem)) : nil)
                }
                    .buttonStyle(.plain)
                    .contextMenu { menu(for: entry) }
            }
        }
    }

    @ViewBuilder private func menu(for entry: FavoriteEntry) -> some View {
        PosterMenuButtons(item: entry.catalogItem)

        Menu {
            ForEach(hub.collections.collections) { c in
                Button {
                    withAnimation { hub.collections.toggle(entry.id, in: c.id) }
                } label: {
                    Label(c.name, systemImage: hub.collections.contains(entry.id, in: c.id) ? "checkmark" : "folder")
                }
            }
            Button {
                draftName = ""
                editor = .create(adding: entry.id)
            } label: {
                Label("New Collection…", systemImage: "folder.badge.plus")
            }
        } label: {
            Label("Add to Collection", systemImage: "folder.badge.plus")
        }

        if case .collection(let id) = activeFilter, let c = hub.collections.collection(id) {
            Button {
                withAnimation { hub.collections.remove(entry.id, from: id) }
            } label: {
                Label("Remove from \(c.name)", systemImage: "folder.badge.minus")
            }
        }

        Button(role: .destructive) {
            withAnimation { hub.favorites.remove(entry.id) }
        } label: {
            Label("Remove from Favorites", systemImage: "heart.slash")
        }
    }
}


// MARK: - Unwatched badge

/// Titles' episode lists, kept for the session so scrolling the grid doesn't reload them.
@MainActor
private enum LibraryDetailCache {
    static var details: [String: MediaDetail] = [:]
}

/// Number of unwatched episodes on a favorite's poster. Shown only when the show has progress
/// (at least one episode watched or partly watched) and something is still left. Specials and added
/// (filler) rows are not counted.
///
/// Fix: the `.task` used to hang off a `Group` whose content is empty until the detail has loaded.
/// SwiftUI does not run `.task` / `.onAppear` on an empty view, so the detail was never fetched and the
/// badge never appeared. The task now sits on an always-present (invisible) anchor view.
private struct UnwatchedBadge: View {
    @Environment(StreamingHub.self) private var hub
    let item: CatalogItem
    @State private var detail: MediaDetail?

    private var count: Int? {
        guard let d = detail, d.episodes.count > 1 else { return nil }
        let store = hub.engine.progress
        let regular = d.episodes.filter { !$0.isFiller && $0.season != 0 }
        var started = false
        var left = 0
        for ep in regular {
            let key = ProgressStore.key(d.addonID, ep.id)
            if let e = store.entry(for: key), e.watched || e.position >= 10 { started = true }
            if !store.isWatched(key) { left += 1 }
        }
        return started && left > 0 ? left : nil
    }

    var body: some View {
        let _ = hub.progressVersion   // re-read after the player closes or episodes are marked
        ZStack {
            // Always in the hierarchy, so the task below always runs.
            Color.clear.frame(width: 1, height: 1)
            if let n = count {
                Text("\(n)")
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.black)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 20, minHeight: 18)
                    .background(UnevenRoundedRectangle(topLeadingRadius: 9, bottomLeadingRadius: 0,
                                                       bottomTrailingRadius: 0, topTrailingRadius: 0, style: .continuous)
                        .fill(BS.link))
                    .accessibilityLabel("\(n) unwatched episodes")
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: count)
        .task(id: item.id) {
            if let hit = LibraryDetailCache.details[item.id] { detail = hit; return }
            guard let loaded = try? await hub.client.detail(for: item) else { return }
            LibraryDetailCache.details[item.id] = loaded
            PosterFinder.shared.learn(loaded.poster, for: item.id)
            detail = loaded
        }
    }
}
