//
//  CarPlaylists.swift
//  Menu tab: Car > Playlists.
//
//  Makes and edits the playlists on the car's USB. Bluetooth+ writes them as .m3u8 files (Playlists.java there),
//  the same kind that the PC tool makes.
//

import SwiftUI

// MARK: - Model

struct CarSong: Identifiable, Hashable {
    let place: String
    let title: String
    let artist: String
    var id: String { place }
}

struct CarPlaylist: Identifiable {
    /// The file on the car, or nil for a list that isn't saved yet.
    var place: String?
    var name = ""
    var songs: [CarSong] = []
    /// How many songs of the list aren't on the car anymore.
    var lost = 0
    var id: String { place ?? "" }
}

@MainActor
final class CarPlaylistStore: ObservableObject {
    @Published private(set) var lists: [CarPlaylist]?
    @Published private(set) var songs: [CarSong] = []
    @Published var problem: String?

    private struct Answer: Decodable {
        struct Song: Decodable { let at: String; let t: String; let a: String }
        struct List: Decodable { let n: String; let at: String; let songs: [Int]; let lost: Int }
        let songs: [Song]
        let lists: [List]
    }

    func load() async {
        do {
            let data = try await CarLink.shared.send("GET", "/playlists", [:], timeout: 60)
            let answer = try JSONDecoder().decode(Answer.self, from: data)
            let all = answer.songs.map { CarSong(place: $0.at, title: $0.t, artist: $0.a) }
            songs = all
            lists = answer.lists.map { list in
                CarPlaylist(place: list.at, name: list.n, songs: list.songs.filter { all.indices.contains($0) }.map { all[$0] }, lost: list.lost)
            }
            problem = nil
        } catch let r as CarLink.Refused where r.status == 404 {
            problem = "Update Bluetooth+ on the car to 0.27 or newer first."
        } catch {
            tell(error)
        }
    }

    /// Returns nil when it is saved, or else what went wrong.
    func save(_ list: CarPlaylist) async -> String? {
        do {
            let body = try JSONEncoder().encode(list.songs.map(\.place))
            var query = ["name": list.name]
            if let place = list.place { query["at"] = place }
            let data = try await CarLink.shared.send("PUT", "/playlist", query, body: body, timeout: 60)
            let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            var saved = list
            saved.place = answer?["at"] as? String ?? list.place
            saved.lost = 0
            // The car reads its lists again a moment later, so this list is changed here too.
            var all = (lists ?? []).filter { $0.place != list.place }
            all.append(saved)
            lists = all.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return nil
        } catch let r as CarLink.Refused {
            return r.status == 409 ? "Choose another name. This one is already used." : CarLink.shared.refusal(r)
        } catch {
            return "The connection to the car was lost."
        }
    }

    func delete(_ list: CarPlaylist) async {
        guard let place = list.place else { return }
        do {
            _ = try await CarLink.shared.send("DELETE", "/file", ["at": place], timeout: 60)
            lists?.removeAll { $0.place == place }
            problem = nil
        } catch {
            tell(error)
        }
    }

    private func tell(_ error: Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        problem = (error as? CarLink.Refused).map { CarLink.shared.refusal($0) } ?? "The connection to the car was lost."
    }
}

// MARK: - Lists

struct CarPlaylistsView: View {
    var bottomInset: CGFloat = 0

    @StateObject private var store = CarPlaylistStore()
    @State private var leaving: CarPlaylist?

    var body: some View {
        List {
            if let problem = store.problem {
                Text(problem).font(.subheadline).foregroundStyle(.secondary)
            }
            if let lists = store.lists {
                Section {
                    ForEach(lists) { list in
                        NavigationLink {
                            CarPlaylistEditor(store: store, list: list, bottomInset: bottomInset)
                        } label: {
                            LabeledContent(list.name, value: "\(list.songs.count)")
                        }
                        .swipeActions {
                            // Not the destructive role: the row must stay until the person has confirmed.
                            Button("Delete") { leaving = list }.tint(.red)
                        }
                    }
                } footer: {
                    Text(lists.isEmpty ? "No playlists yet. Tap + to make one."
                                       : "Favorite songs are kept apart: star them on the car's screen.")
                }
            } else if store.problem == nil {
                HStack { Spacer(); ProgressView(); Spacer() }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottomInset) }
        .navigationTitle("Playlists")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    CarPlaylistEditor(store: store, list: CarPlaylist(), bottomInset: bottomInset)
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(store.lists == nil)
                .accessibilityLabel("New playlist")
            }
        }
        .task { if store.lists == nil { await store.load() } }
        .refreshable { await store.load() }
        .confirmationDialog("Delete “\(leaving?.name ?? "")”?",
                            isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
                            titleVisibility: .visible) {
            // The dialog empties this as it closes.
            let list = leaving
            Button("Delete", role: .destructive) { if let list { Task { await store.delete(list) } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The songs stay on the car. The playlist can't be brought back.")
        }
    }
}

// MARK: - Editor

struct CarPlaylistEditor: View {
    /// The same song can be in a list twice.
    private struct Entry: Identifiable {
        let id = UUID()
        let song: CarSong
    }

    @ObservedObject var store: CarPlaylistStore
    var bottomInset: CGFloat = 0

    @Environment(\.dismiss) private var dismiss
    @State private var list: CarPlaylist
    @State private var name: String
    @State private var entries: [Entry]
    @State private var changed = false
    @State private var adding = false
    @State private var saving = false
    @State private var discarding = false
    @State private var problem: String?

    init(store: CarPlaylistStore, list: CarPlaylist, bottomInset: CGFloat = 0) {
        self.store = store
        self.bottomInset = bottomInset
        _list = State(initialValue: list)
        _name = State(initialValue: list.name)
        _entries = State(initialValue: list.songs.map { Entry(song: $0) })
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            Section {
                TextField("Name", text: $name)
                    .onChange(of: name) { _, _ in changed = true }
                Button("Add Songs", systemImage: "plus") { adding = true }
                    .buttonStyle(.borderless)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let problem { Text(problem).foregroundStyle(.red) }
                    if list.lost > 0 {
                        Text("\(list.lost) \(list.lost == 1 ? "song" : "songs") of this list can't be found on the car. Saving takes them out of the list.")
                    }
                }
            }
            Section {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.song.title).lineLimit(1)
                        if !entry.song.artist.isEmpty {
                            Text(entry.song.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .onMove { from, to in entries.move(fromOffsets: from, toOffset: to); changed = true }
                .onDelete { gone in entries.remove(atOffsets: gone); changed = true }
            } footer: {
                Text(entries.isEmpty ? "Add at least one song." : "Drag the lines to change the order.")
            }
        }
        .environment(\.editMode, .constant(.active))
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottomInset) }
        .disabled(saving)
        .overlay { if saving { ProgressView().controlSize(.large) } }
        .navigationTitle(list.place == nil ? "New Playlist" : "Edit Playlist")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(changed)
        .toolbar {
            if changed {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { discarding = true } }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") { save() }
                    .disabled(!changed || trimmed.isEmpty || entries.isEmpty || saving)
            }
        }
        .sheet(isPresented: $adding) {
            CarSongPicker(songs: store.songs) { picked in
                entries.append(contentsOf: picked.map { Entry(song: $0) })
                if !picked.isEmpty { changed = true }
            }
        }
        .confirmationDialog("Discard your changes?", isPresented: $discarding, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
    }

    private func save() {
        saving = true
        problem = nil
        var edited = list
        edited.name = trimmed
        edited.songs = entries.map(\.song)
        Task {
            problem = await store.save(edited)
            saving = false
            if problem == nil { dismiss() }
        }
    }
}

private struct CarSongPicker: View {
    let songs: [CarSong]
    let add: ([CarSong]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    /// In the order in which they were tapped.
    @State private var picked: [CarSong] = []

    private var shown: [CarSong] {
        search.isEmpty ? songs : songs.filter {
            $0.title.localizedStandardContains(search) || $0.artist.localizedStandardContains(search)
        }
    }

    var body: some View {
        NavigationStack {
            List(shown) { song in
                let on = picked.contains(song)
                Button {
                    if on { picked.removeAll { $0 == song } } else { picked.append(song) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title).foregroundStyle(.primary).lineLimit(1)
                            if !song.artist.isEmpty {
                                Text(song.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.accentColor : .secondary)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Title or artist")
            .navigationTitle("Songs on the Car")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(picked.isEmpty ? "Add" : "Add \(picked.count)") {
                        add(picked)
                        dismiss()
                    }
                    .disabled(picked.isEmpty)
                }
            }
        }
    }
}
