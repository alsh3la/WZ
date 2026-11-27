//
//  MusicPlaylist.swift
//  Grim
//
//  Created by rs on 05/11/2026.
//


//
//  MusicPlaylists.swift
//  Grim
//
//  User playlists for the Music tab: store, inline pages (list + detail), song picker,
//  and the "Add to Playlist" sheet.
//
//  - MusicPlaylistStore      persisted playlists (stable keys, not raw URLs)
//  - MusicPlaylistsPage      all playlists, inline page inside MusicView (create / open / delete)
//  - MusicPlaylistDetailView one playlist: cinematic header, Play / Shuffle / reorder / remove / add songs
//  - MusicSongPickerSheet    multi-select song picker
//  - MusicAddToPlaylistSheet pick a playlist for one song
//

import SwiftUI
import Combine

// MARK: - Model

struct MusicPlaylist: Identifiable, Codable, Hashable {
    struct Entry: Codable, Hashable {
        var key: String     // stable track key (see MusicTrack.playlistKey)
        var title: String   // fallback match if the key no longer resolves
    }

    let id: UUID
    var name: String
    var entries: [Entry]
    var created: Date
}

extension MusicTrack {
    /// Stable across launches: Drive = file id, local = path relative to Documents.
    var playlistKey: String {
        if isCloud { return "drive:" + (driveFileID ?? url.absoluteString) }
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .resolvingSymlinksInPath().path
        let path = url.resolvingSymlinksInPath().path
        if path.hasPrefix(root) {
            return "local:" + String(path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return "local:" + url.lastPathComponent
    }
}

// MARK: - Store

@MainActor
final class MusicPlaylistStore: ObservableObject {
    static let shared = MusicPlaylistStore()

    @Published private(set) var playlists: [MusicPlaylist] = []
    private let key = "music.playlists.v1"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let list = try? JSONDecoder().decode([MusicPlaylist].self, from: data) {
            playlists = list
        }
    }

    func playlist(_ id: UUID) -> MusicPlaylist? { playlists.first { $0.id == id } }

    @discardableResult
    func create(_ name: String, tracks: [MusicTrack] = []) -> MusicPlaylist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var p = MusicPlaylist(id: UUID(),
                              name: trimmed.isEmpty ? "New Playlist" : trimmed,
                              entries: [], created: Date())
        p.entries = Self.entries(for: tracks)
        playlists.insert(p, at: 0)
        save()
        return p
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].name = trimmed
        save()
    }

    func delete(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        save()
    }

    func add(_ tracks: [MusicTrack], to id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        var seen = Set(playlists[i].entries.map(\.key))
        for e in Self.entries(for: tracks) where seen.insert(e.key).inserted {
            playlists[i].entries.append(e)
        }
        save()
    }

    func setEntries(_ entries: [MusicPlaylist.Entry], for id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].entries = entries
        save()
    }

    func contains(_ track: MusicTrack, in id: UUID) -> Bool {
        playlist(id)?.entries.contains { $0.key == track.playlistKey } ?? false
    }

    /// (entry index, track) pairs, in playlist order. Entries that no longer resolve are skipped.
    func rows(for p: MusicPlaylist, in all: [MusicTrack]) -> [(index: Int, track: MusicTrack)] {
        let byKey = Dictionary(all.map { ($0.playlistKey, $0) }, uniquingKeysWith: { a, _ in a })
        func fileName(_ t: MusicTrack) -> String {
            t.url.deletingPathExtension().lastPathComponent.lowercased()
        }
        var byTitle: [String: MusicTrack] = [:]
        for t in all {
            byTitle[t.title.lowercased()] = byTitle[t.title.lowercased()] ?? t
            byTitle[fileName(t)] = byTitle[fileName(t)] ?? t
        }
        var used = Set<URL>()
        var out: [(Int, MusicTrack)] = []
        for (i, e) in p.entries.enumerated() {
            let t = byKey[e.key] ?? byTitle[e.title.lowercased()]
            if let t, used.insert(t.url).inserted { out.append((i, t)) }
        }
        return out
    }

    private static func entries(for tracks: [MusicTrack]) -> [MusicPlaylist.Entry] {
        var seen = Set<String>()
        return tracks.compactMap { t in
            let k = t.playlistKey
            guard seen.insert(k).inserted else { return nil }
            return MusicPlaylist.Entry(key: k, title: t.title)
        }
    }

    // MARK: Drive Sync

    /// JSON for Drive Sync. Entries use stable keys (Drive file id / Documents-relative path),
    /// so the file is portable between devices.
    func exportData() throws -> Data { try JSONEncoder().encode(playlists) }

    /// Union with the Drive copy. Playlists match by id or name (case-insensitive), songs by key.
    /// Local wins on conflict (name, order); nothing local is lost. Only publishes when something changed.
    func merge(from data: Data) throws {
        let remote = try JSONDecoder().decode([MusicPlaylist].self, from: data)
        var local = playlists
        func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

        for r in remote {
            guard let i = local.firstIndex(where: { $0.id == r.id || same($0.name, r.name) }) else {
                local.append(r)
                continue
            }
            var keys = Set(local[i].entries.map(\.key))
            for e in r.entries where keys.insert(e.key).inserted { local[i].entries.append(e) }
        }
        guard local != playlists else { return }
        playlists = local
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(playlists) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: - Shared inline-navigation bits

/// "‹ Label" button used in place of a navigation bar (pages slide inside MusicView).
struct MusicBackButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left").font(.system(size: 14, weight: .bold))
                Text(label).font(.system(size: 15, weight: .semibold))
            }
            .foregroundColor(LibraryTheme.accent)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back to \(label)")
    }
}

extension View {
    /// Swipe right from the left edge to go back.
    func musicEdgeSwipeBack(enabled: Bool, _ action: @escaping () -> Void) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onEnded { v in
                    guard enabled, v.startLocation.x < 28,
                          v.translation.width > 80,
                          abs(v.translation.width) > abs(v.translation.height) * 1.5 else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    action()
                }
        )
    }
}

// MARK: - Playlist cover (thumbnail from the songs inside)

/// First song's artwork; a 2x2 mosaic once the playlist has 4+ songs; icon tile when empty.
struct MusicPlaylistCover: View {
    let tracks: [MusicTrack]
    var side: CGFloat = 46
    var corner: CGFloat = 12

    var body: some View {
        Group {
            if tracks.isEmpty {
                LibraryIconTile(symbol: "music.note.list", side: side)
            } else if tracks.count >= 4 {
                let half = side / 2
                VStack(spacing: 0) {
                    HStack(spacing: 0) { tile(tracks[0], half); tile(tracks[1], half) }
                    HStack(spacing: 0) { tile(tracks[2], half); tile(tracks[3], half) }
                }
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            } else {
                MusicArtworkView(url: tracks[0].url, side: side, corner: corner)
            }
        }
        .frame(width: side, height: side)
    }

    private func tile(_ t: MusicTrack, _ size: CGFloat) -> some View {
        MusicArtworkView(url: t.url, side: size, corner: 0, iconSize: size * 0.4)
    }
}

// MARK: - Playlists page (inline)

struct MusicPlaylistsPage: View {
    let allTracks: [MusicTrack]
    let onBack: () -> Void
    let onOpen: (UUID) -> Void

    @ObservedObject private var store = MusicPlaylistStore.shared
    @State private var showNew = false
    @State private var newName = ""

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    MusicBackButton(label: "Music", action: onBack)
                    Spacer()
                    Button { newName = ""; showNew = true } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(LibraryTheme.accent)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(LibraryTheme.card))
                            .overlay(Circle().stroke(LibraryTheme.stroke, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("New Playlist")
                }
                LibraryHeader(eyebrow: "Listen · Library", title: "Playlists")
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

            if store.playlists.isEmpty {
                VStack(spacing: 10) {
                    LibraryIconTile(symbol: "music.note.list", side: 56)
                    Text("No playlists yet").font(.headline).foregroundColor(.white)
                    Text("Tap + to create one, or long-press a song and choose Add to Playlist")
                        .font(.subheadline).foregroundColor(LibraryTheme.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 60)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            ForEach(store.playlists) { p in
                Button { onOpen(p.id) } label: { row(p) }
                    .buttonStyle(.plain)
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                    .contextMenu {
                        Button(role: .destructive) { store.delete(p.id) } label: {
                            Label("Delete Playlist", systemImage: "trash")
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) { store.delete(p.id) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .libraryBackground()
        .alert("New Playlist", isPresented: $showNew) {
            TextField("Name", text: $newName)
            Button("Create") { onOpen(store.create(newName).id) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func row(_ p: MusicPlaylist) -> some View {
        let tracks = store.rows(for: p, in: allTracks).map(\.track)
        let count = tracks.count
        return HStack(spacing: 14) {
            MusicPlaylistCover(tracks: tracks, side: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(p.name)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.white).lineLimit(1)
                Text("\(count) song\(count == 1 ? "" : "s")")
                    .font(.system(size: 13))
                    .foregroundColor(LibraryTheme.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(LibraryTheme.secondary.opacity(0.6))
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Playlist detail

struct MusicPlaylistDetailView: View {
    let id: UUID
    let allTracks: [MusicTrack]
    let onBack: () -> Void

    @ObservedObject private var store = MusicPlaylistStore.shared
    @ObservedObject private var player = MusicPlayerEngine.shared

    @State private var editMode: EditMode = .inactive
    @State private var showPicker = false
    @State private var showRename = false
    @State private var showDelete = false
    @State private var renameText = ""

    private var playlist: MusicPlaylist? { store.playlist(id) }

    private var rows: [(index: Int, track: MusicTrack)] {
        guard let p = playlist else { return [] }
        return store.rows(for: p, in: allTracks)
    }

    var body: some View {
        let rows = self.rows
        let tracks = rows.map(\.track)

        GeometryReader { geo in
            List {
                // Cinematic header: blurred cover behind, running under the status bar.
                header(tracks, topInset: geo.safeAreaInsets.top)
                    .listRowBackground(MusicHeroBackdrop(url: tracks.first?.url, blur: 26, fadeStart: 0.4))
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())

                if tracks.isEmpty {
                    Text("This playlist is empty — tap + to add songs")
                        .font(.subheadline)
                        .foregroundColor(LibraryTheme.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 20)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                ForEach(tracks) { t in
                    Button { player.setShuffle(false); player.play(t, in: tracks) } label: { trackRow(t) }
                        .buttonStyle(.plain)
                        .listRowBackground(LibraryRowBackground())
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                        .contextMenu {
                            Button { player.playNext(t) } label: { Label("Play Next", systemImage: "text.insert") }
                            Button { player.addToQueue(t) } label: { Label("Add to Queue", systemImage: "text.append") }
                            Button(role: .destructive) { remove(t, rows: rows) } label: {
                                Label("Remove from Playlist", systemImage: "minus.circle")
                            }
                        }
                }
                .onDelete { offsets in apply(rows: rows, removing: offsets) }
                .onMove { from, to in apply(rows: rows, moving: from, to: to) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .ignoresSafeArea(edges: .top)
            .environment(\.editMode, $editMode)
        }
        .libraryBackground()
        .sheet(isPresented: $showPicker) {
            MusicSongPickerSheet(tracks: allTracks, alreadyIn: Set(tracks.map(\.playlistKey))) { picked in
                store.add(picked, to: id)
            }
        }
        .alert("Rename Playlist", isPresented: $showRename) {
            TextField("Name", text: $renameText)
            Button("Save") { store.rename(id, to: renameText) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this playlist?", isPresented: $showDelete, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) { store.delete(id); onBack() }
        }
        .onChange(of: playlist == nil) { _, gone in if gone { onBack() } }
    }

    // MARK: Header

    private func header(_ tracks: [MusicTrack], topInset: CGFloat) -> some View {
        let seconds = tracks.reduce(0) { $0 + $1.duration }
        let summary = "\(tracks.count) song\(tracks.count == 1 ? "" : "s")"
            + (seconds >= 60 ? " · " + MusicCollectionPage.durationText(seconds) : "")

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button(action: onBack) { MusicGlassIcon(symbol: "chevron.left", size: 42) }
                    .buttonStyle(MusicPressStyle())
                    .accessibilityLabel("Back to Playlists")
                Spacer()
                if !tracks.isEmpty {
                    Button {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    } label: {
                        Text(editMode.isEditing ? "Done" : "Edit")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(editMode.isEditing ? .black : .white)
                            .padding(.horizontal, 16)
                            .frame(height: 42)
                            .background {
                                if editMode.isEditing {
                                    Capsule().fill(Color.white)
                                } else {
                                    Capsule().fill(.ultraThinMaterial)
                                        .overlay(Capsule().fill(Color.black.opacity(0.32)))
                                }
                            }
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(MusicPressStyle())
                }
                Menu {
                    Button { renameText = playlist?.name ?? ""; showRename = true } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    Button(role: .destructive) { showDelete = true } label: {
                        Label("Delete Playlist", systemImage: "trash")
                    }
                } label: {
                    MusicGlassIcon(symbol: "ellipsis", size: 42)
                }
                .accessibilityLabel("Playlist options")
            }
            .padding(.top, topInset + 6)

            HStack(alignment: .bottom, spacing: 16) {
                MusicPlaylistCover(tracks: Array(tracks.prefix(4)), side: 132, corner: 22)
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 1))
                    .shadow(color: .black.opacity(0.55), radius: 18, y: 10)

                VStack(alignment: .leading, spacing: 6) {
                    Text("PLAYLIST")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.2)
                        .foregroundColor(LibraryTheme.accentSoft)
                    Text(playlist?.name ?? "Playlist")
                        .font(.system(size: 30, weight: .heavy, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                    Text(summary)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.white.opacity(0.65))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 34)

            HStack(spacing: 12) {
                MusicPlayCapsule {
                    if let f = tracks.first { player.setShuffle(false); player.play(f, in: tracks) }
                }
                .disabled(tracks.isEmpty)
                .opacity(tracks.isEmpty ? 0.5 : 1)

                Button { player.playShuffled(tracks) } label: { MusicGlassSquare(symbol: "shuffle") }
                    .buttonStyle(MusicPressStyle())
                    .disabled(tracks.isEmpty)
                    .opacity(tracks.isEmpty ? 0.5 : 1)
                    .accessibilityLabel("Shuffle")

                Spacer(minLength: 0)

                Button { showPicker = true } label: { MusicGlassSquare(symbol: "plus") }
                    .buttonStyle(MusicPressStyle())
                    .accessibilityLabel("Add Songs")
            }
            .padding(.top, 22)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }

    // MARK: Row

    private func trackRow(_ t: MusicTrack) -> some View {
        let isCurrent = player.current?.id == t.id
        return HStack(spacing: 14) {
            MusicArtworkView(url: t.url, side: 46, corner: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(isCurrent ? LibraryTheme.accentSoft : .white)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if t.isCloud {
                        Image(systemName: "icloud.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(LibraryTheme.accentSoft)
                    }
                    Text(t.isCloud ? t.album : t.subtitle)
                        .font(.system(size: 13))
                        .foregroundColor(LibraryTheme.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if isCurrent {
                Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(LibraryTheme.accent)
                    .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
            }
        }
        .contentShape(Rectangle())
    }

    // MARK: Editing (entry indices are mapped through `rows`, so unresolved entries survive)

    private func remove(_ t: MusicTrack, rows: [(index: Int, track: MusicTrack)]) {
        guard let i = rows.firstIndex(where: { $0.track.id == t.id }) else { return }
        apply(rows: rows, removing: IndexSet(integer: i))
    }

    private func apply(rows: [(index: Int, track: MusicTrack)], removing offsets: IndexSet) {
        guard let p = playlist else { return }
        let drop = Set(offsets.map { rows[$0].index })
        let kept = p.entries.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        store.setEntries(kept, for: id)
    }

    private func apply(rows: [(index: Int, track: MusicTrack)], moving from: IndexSet, to: Int) {
        guard let p = playlist else { return }
        var order = Array(rows.indices)
        order.move(fromOffsets: from, toOffset: to)
        let resolvedIdx = Set(rows.map(\.index))
        let reordered = order.map { p.entries[rows[$0].index] }
        let missing = p.entries.enumerated().filter { !resolvedIdx.contains($0.offset) }.map(\.element)
        store.setEntries(reordered + missing, for: id)
    }
}

// MARK: - Song picker (multi-select)

struct MusicSongPickerSheet: View {
    let tracks: [MusicTrack]
    var alreadyIn: Set<String> = []
    let onDone: ([MusicTrack]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected: [MusicTrack] = []

    private var shown: [MusicTrack] {
        guard !query.isEmpty else { return tracks }
        return tracks.filter {
            $0.title.localizedCaseInsensitiveContains(query)
            || $0.artist.localizedCaseInsensitiveContains(query)
            || $0.album.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                LibraryHeader(eyebrow: "Playlist", title: "Add Songs")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))

                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundColor(LibraryTheme.secondary)
                    TextField("", text: $query, prompt: Text("Search songs, artists").foregroundColor(LibraryTheme.secondary))
                        .foregroundColor(.white)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .libraryCard(corner: 16)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))

                ForEach(shown) { t in
                    let already = alreadyIn.contains(t.playlistKey)
                    let isOn = selected.contains { $0.id == t.id }
                    Button { toggle(t) } label: {
                        HStack(spacing: 14) {
                            MusicArtworkView(url: t.url, side: 46, corner: 12)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(t.title)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundColor(.white).lineLimit(1)
                                Text(t.isCloud ? t.album : t.subtitle)
                                    .font(.system(size: 13))
                                    .foregroundColor(LibraryTheme.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if already {
                                Text("ADDED")
                                    .font(.system(size: 10, weight: .bold)).tracking(0.5)
                                    .foregroundColor(LibraryTheme.secondary)
                            } else {
                                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 22))
                                    .foregroundColor(isOn ? LibraryTheme.accent : LibraryTheme.secondary)
                            }
                        }
                        .opacity(already ? 0.5 : 1)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(already)
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .scrollDismissesKeyboard(.interactively)
            .libraryBackground()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.foregroundColor(LibraryTheme.accent)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selected.isEmpty ? "Done" : "Add \(selected.count)") {
                        onDone(selected)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundColor(LibraryTheme.accent)
                    .disabled(selected.isEmpty)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }

    private func toggle(_ t: MusicTrack) {
        if let i = selected.firstIndex(where: { $0.id == t.id }) { selected.remove(at: i) }
        else { selected.append(t) }
    }
}

// MARK: - Add one song to a playlist

struct MusicAddToPlaylistSheet: View {
    let track: MusicTrack

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = MusicPlaylistStore.shared
    @State private var showNew = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                LibraryHeader(eyebrow: track.title, title: "Add to Playlist")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

                Button { newName = ""; showNew = true } label: {
                    HStack(spacing: 14) {
                        LibraryIconTile(symbol: "plus", side: 46)
                        Text("New Playlist")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(LibraryTheme.accentSoft)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(LibraryRowBackground())
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))

                ForEach(store.playlists) { p in
                    let has = store.contains(track, in: p.id)
                    Button {
                        store.add([track], to: p.id)
                        dismiss()
                    } label: {
                        HStack(spacing: 14) {
                            LibraryIconTile(symbol: "music.note.list", side: 46)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(p.name)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundColor(.white).lineLimit(1)
                                Text("\(p.entries.count) song\(p.entries.count == 1 ? "" : "s")")
                                    .font(.system(size: 13))
                                    .foregroundColor(LibraryTheme.secondary)
                            }
                            Spacer(minLength: 0)
                            if has {
                                Image(systemName: "checkmark.circle.fill").foregroundColor(LibraryTheme.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .libraryBackground()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.foregroundColor(LibraryTheme.accent)
                }
            }
            .alert("New Playlist", isPresented: $showNew) {
                TextField("Name", text: $newName)
                Button("Create") {
                    store.create(newName, tracks: [track])
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }
}
