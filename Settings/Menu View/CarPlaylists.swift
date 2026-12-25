//
//  CarPlaylists.swift
//  Menu tab: Car > Playlists.
//
//  Makes and edits the playlists on the car's USB. Bluetooth+ writes them as .m3u8 files (Playlists.java there),
//  the same kind that the PC tool makes.
//
//  Grim keeps a copy of the car's song names and playlists, without the songs themselves, so that lists can be
//  edited anywhere. Every edit is kept on this iPhone first and goes to the car as soon as it is connected. A list
//  that was changed on the USB in the meantime is never replaced without asking.
//

import SwiftUI

// MARK: - Model

struct CarSong: Identifiable, Hashable, Codable {
    let place: String
    let title: String
    let artist: String
    var id: String { place }
}

struct CarPlaylist: Identifiable, Codable {
    var id = UUID().uuidString
    /// The file on the car, or nil for a list that isn't there yet.
    var place: String?
    var name = ""
    var songs: [CarSong] = []
    /// How many songs of the list aren't on the car anymore.
    var lost = 0

    /// Titles may change when a song's tags are fixed, so only the files count.
    func isSame(as other: CarPlaylist) -> Bool {
        name == other.name && songs.map(\.place) == other.songs.map(\.place)
    }
}

@MainActor
final class CarPlaylistStore: ObservableObject {
    static let shared = CarPlaylistStore()

    /// What the car had when it was last connected.
    struct Copy: Codable {
        var date: Date
        var songs: [CarSong]
        var lists: [CarPlaylist]
    }

    /// Why an edit can't go to the car without the person.
    enum Problem: String, Codable {
        case changed, gone, nameTaken, badName, noSongs

        var text: String {
            switch self {
            case .changed: return "This list was also changed on the USB."
            case .gone: return "This list isn't on the USB anymore."
            case .nameTaken: return "Another list on the car has this name. Open it and choose a new one."
            case .badName: return "The car can't use this name. Open it and choose a new one."
            case .noSongs: return "None of its songs are on the USB anymore."
            }
        }
        var isConflict: Bool { self == .changed || self == .gone }
    }

    struct Edit: Codable, Identifiable {
        /// The list's own id.
        let id: String
        /// The car's list when the person began to edit it, or nil for a new list.
        var before: CarPlaylist?
        /// Nil deletes the list.
        var after: CarPlaylist?
        var problem: Problem?
        /// The person chose this version over the car's.
        var wins = false

        var name: String { after?.name ?? before?.name ?? "" }
    }

    private struct Saved: Codable {
        var copy: Copy?
        var edits: [Edit]
    }

    @Published private(set) var copy: Copy?
    @Published private(set) var edits: [Edit] = []
    @Published private(set) var isSyncing = false
    @Published var note: String?

    private let link = CarLink.shared
    private var lastTry = Date.distantPast
    /// The car asked the person to allow its USB. Asking again by itself would show that question over and over.
    private var needsPerson = false
    private var again = false
    /// The car reads its lists again a moment after a change, so for a short while Grim knows better. Nil: deleted.
    private var recent: [String: (list: CarPlaylist?, date: Date)] = [:]

    /// Lists get the car's id once they are there. An editor opened before that still has the old one.
    private var moved: [String: String] = [:]

    private init() {
        guard let data = try? Data(contentsOf: Self.file),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        copy = saved.copy
        edits = saved.edits
    }

    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CarPlaylists.json")
    }

    private func keepOnDisk() {
        do {
            try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Saved(copy: copy, edits: edits)).write(to: Self.file, options: .atomic)
        } catch {
            note = "The change couldn't be saved on this iPhone. Is its storage full?"
        }
    }

    var songs: [CarSong] { copy?.songs ?? [] }
    var waiting: Int { edits.filter { $0.problem == nil }.count }
    var conflicts: [Edit] { edits.filter { $0.problem?.isConflict == true } }

    /// The car's lists with the edits on top.
    var lists: [CarPlaylist] {
        let edited = Set(edits.map(\.id))
        let all = (copy?.lists ?? []).filter { !edited.contains($0.id) } + edits.compactMap(\.after)
        return all.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func edit(of list: CarPlaylist) -> Edit? { edits.first { $0.id == list.id } }

    // MARK: Editing

    /// Returns what is wrong with the name, or nil.
    func objection(to name: String, for list: CarPlaylist) -> String? {
        let id = moved[list.id] ?? list.id
        if name.hasPrefix(".") || name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)) != nil {
            return "A name can't start with a dot or contain / \\ : * ? \" < > |"
        }
        let taken = lists.contains { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }
        if taken || name.caseInsensitiveCompare("Favorites") == .orderedSame || name == "المفضلة" {
            return "Choose another name. This one is already used."
        }
        return nil
    }

    func save(_ edited: CarPlaylist) {
        var list = edited
        list.id = moved[list.id] ?? list.id
        if let i = edits.firstIndex(where: { $0.id == list.id }) {
            edits[i].after = list
            // A conflict stays until the person has chosen a version.
            if edits[i].problem?.isConflict != true { edits[i].problem = nil }
            if let before = edits[i].before, before.isSame(as: list), edits[i].problem == nil, !edits[i].wins { edits.remove(at: i) }
        } else {
            let before = copy?.lists.first { $0.id == list.id }
            if let before, before.isSame(as: list), before.lost == 0 { return }
            edits.append(Edit(id: list.id, before: before, after: list))
        }
        changed()
    }

    func delete(_ unwanted: CarPlaylist) {
        var list = unwanted
        list.id = moved[list.id] ?? list.id
        if let i = edits.firstIndex(where: { $0.id == list.id }) {
            if edits[i].before == nil, !isSyncing {
                edits.remove(at: i)
            } else {
                edits[i].after = nil
                if edits[i].problem?.isConflict != true { edits[i].problem = nil }
            }
        } else {
            edits.append(Edit(id: list.id, before: list, after: nil))
        }
        changed()
    }

    func useMine(_ edit: Edit) {
        guard let i = edits.firstIndex(where: { $0.id == edit.id }) else { return }
        edits[i].problem = nil
        edits[i].wins = true
        changed()
    }

    /// Forgets the edit, so that the car's version stays.
    func drop(_ edit: Edit) {
        edits.removeAll { $0.id == edit.id }
        keepOnDisk()
    }

    private func changed() {
        note = nil
        needsPerson = false
        keepOnDisk()
        if link.status == .connected { Task { await sync() } }
    }

    // MARK: Car

    /// Whether to try now, while the car is connected without this page being open.
    var isDue: Bool { !needsPerson && !isSyncing && (waiting > 0 || copy == nil) && lastTry.timeIntervalSinceNow < -60 }

    /// Takes a new copy from the car and hands over the edits.
    func sync() async {
        if isSyncing { again = true; return }
        isSyncing = true
        defer { isSyncing = false }
        repeat {
            again = false
            await syncOnce()
        } while again
    }

    private func syncOnce() async {
        lastTry = Date()
        note = nil
        do {
            guard let fresh = try await fetch() else {
                note = "The car is still reading its USB. Pull down to try again."
                return
            }
            copy = fresh
            keepOnDisk()
            var missing = 0
            for edit in edits where edit.problem == nil {
                missing += try await handOver(edit)
            }
            if missing > 0 {
                note = missing == 1 ? "One song isn't on the USB anymore and was left out."
                    : "\(missing) songs aren't on the USB anymore and were left out."
            }
        } catch let r as CarLink.Refused {
            if r.status == 423 { needsPerson = true }
            note = r.status == 404 ? "Update Bluetooth+ on the car to 0.27 or newer first." : link.refusal(r)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            note = "The connection to the car was lost."
        }
    }

    private struct Answer: Decodable {
        struct Song: Decodable { let at: String; let t: String; let a: String }
        struct List: Decodable { let n: String; let at: String; let songs: [Int]; let lost: Int }
        let songs: [Song]
        let lists: [List]
    }

    /// Nil while the car hasn't read its songs yet: it would look as if every list was gone.
    private func fetch() async throws -> Copy? {
        let data = try await link.send("GET", "/playlists", [:], timeout: 60)
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        if answer.songs.isEmpty { return nil }
        let all = answer.songs.map { CarSong(place: $0.at, title: $0.t, artist: $0.a) }
        var lists = answer.lists.map { list in
            CarPlaylist(id: list.at, place: list.at, name: list.n,
                        songs: list.songs.filter { all.indices.contains($0) }.map { all[$0] }, lost: list.lost)
        }
        recent = recent.filter { $0.value.date.timeIntervalSinceNow > -20 }
        for (place, known) in recent {
            lists.removeAll { $0.place == place }
            if let list = known.list { lists.append(list) }
        }
        return Copy(date: Date(), songs: all, lists: lists)
    }

    /// Sends one edit, or marks why it can't be sent. Returns how many of its songs aren't on the car anymore.
    private func handOver(_ edit: Edit) async throws -> Int {
        let there = edit.before.flatMap { before in copy?.lists.first { $0.place == before.place } }
        if !edit.wins, let before = edit.before {
            if let there, !there.isSame(as: before) { mark(edit, .changed); return 0 }
            if there == nil, edit.after != nil { mark(edit, .gone); return 0 }
        }

        guard var list = edit.after else {
            if let place = there?.place {
                do {
                    _ = try await link.send("DELETE", "/file", ["at": place], timeout: 60)
                } catch let r as CarLink.Refused where r.status == 404 {
                    // It is gone already.
                }
                recent[place] = (nil, Date())
                copy?.lists.removeAll { $0.place == place }
            }
            done(edit, nil)
            return 0
        }

        let known = Set(songs.map(\.place))
        let wanted = list.songs.count
        list.songs.removeAll { !known.contains($0.place) }
        guard !list.songs.isEmpty else { mark(edit, .noSongs); return 0 }
        var query = ["name": list.name]
        if let place = there?.place { query["at"] = place }
        do {
            let data = try await link.send("PUT", "/playlist", query, body: try JSONEncoder().encode(list.songs.map(\.place)), timeout: 60)
            let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let place = answer?["at"] as? String else { throw URLError(.cannotParseResponse) }
            if let old = there?.place, old != place { recent[old] = (nil, Date()) }
            list.id = place
            list.place = place
            list.lost = 0
            recent[place] = (list, Date())
            copy?.lists.removeAll { $0.place == place || $0.place == there?.place }
            copy?.lists.append(list)
            done(edit, list)
            return wanted - list.songs.count
        } catch let r as CarLink.Refused where r.status == 409 || r.status == 400 {
            mark(edit, r.status == 409 ? .nameTaken : .badName)
            return 0
        }
    }

    private func mark(_ edit: Edit, _ problem: Problem) {
        guard let i = edits.firstIndex(where: { $0.id == edit.id }) else { return }
        edits[i].problem = problem
        edits[i].wins = false
        keepOnDisk()
    }

    /// The car has this edit. What the person changed while it was on its way becomes a new one.
    private func done(_ edit: Edit, _ saved: CarPlaylist?) {
        guard let i = edits.firstIndex(where: { $0.id == edit.id }) else { keepOnDisk(); return }
        let now = edits.remove(at: i)
        if let saved, saved.id != edit.id { moved[edit.id] = saved.id }
        switch (edit.after, now.after) {
        case (nil, nil):
            break
        case let (sent?, latest?) where sent.isSame(as: latest):
            break
        case (_, var latest):
            latest?.id = saved?.id ?? UUID().uuidString
            latest?.place = saved?.place
            if saved != nil || latest != nil {
                edits.append(Edit(id: saved?.id ?? latest?.id ?? edit.id, before: saved, after: latest))
                again = true
            }
        }
        keepOnDisk()
    }
}

// MARK: - Lists

struct CarPlaylistsView: View {
    var bottomInset: CGFloat = 0

    @ObservedObject private var store = CarPlaylistStore.shared
    @ObservedObject private var link = CarLink.shared
    @State private var leaving: CarPlaylist?

    private var isConnected: Bool { link.status == .connected }

    var body: some View {
        List {
            Section {
                state
                if let note = store.note { Text(note).font(.subheadline).foregroundStyle(.secondary) }
            } footer: {
                if let copy = store.copy, !isConnected {
                    Text("You are editing the copy from \(copy.date.formatted(date: .abbreviated, time: .shortened)). Your changes go to the car the next time Grim connects to it.")
                }
            }
            ForEach(store.conflicts) { conflict($0) }
            if store.copy != nil {
                Section {
                    ForEach(store.lists) { list in
                        NavigationLink {
                            CarPlaylistEditor(list: list, bottomInset: bottomInset)
                        } label: {
                            row(list)
                        }
                        .swipeActions {
                            // Not the destructive role: the row must stay until the person has confirmed.
                            Button("Delete") { leaving = list }.tint(.red)
                        }
                    }
                } footer: {
                    Text(store.lists.isEmpty ? "No playlists yet. Tap + to make one."
                                             : "Favorite songs are kept apart: star them on the car's screen.")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottomInset) }
        .navigationTitle("Playlists")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    CarPlaylistEditor(list: CarPlaylist(), bottomInset: bottomInset)
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(store.copy == nil)
                .accessibilityLabel("New playlist")
            }
        }
        .task { if isConnected { await store.sync() } }
        .refreshable { if isConnected { await store.sync() } }
        .confirmationDialog("Delete “\(leaving?.name ?? "")”?",
                            isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
                            titleVisibility: .visible) {
            // The dialog empties this as it closes.
            let list = leaving
            Button("Delete", role: .destructive) { if let list { store.delete(list) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The songs stay on the car. The playlist can't be brought back.")
        }
    }

    @ViewBuilder
    private var state: some View {
        if store.isSyncing {
            HStack(spacing: 12) {
                ProgressView()
                Text("Talking to the car…").font(.subheadline)
            }
        } else if store.waiting > 0 {
            Label("\(store.waiting) \(store.waiting == 1 ? "change waits" : "changes wait") for the car", systemImage: "clock.arrow.circlepath")
        } else if store.copy == nil {
            Label("Connect to the car once, so that Grim can copy its song names.", systemImage: "car")
        } else {
            Label(isConnected ? "The car has all your changes" : "No changes are waiting", systemImage: "checkmark.circle")
        }
    }

    private func row(_ list: CarPlaylist) -> some View {
        let edit = store.edit(of: list)
        return LabeledContent {
            Text("\(list.songs.count)")
        } label: {
            Text(list.name)
            if let edit {
                Text(edit.problem?.text ?? "Waiting for the car")
            }
        }
    }

    private func conflict(_ edit: CarPlaylistStore.Edit) -> some View {
        Section {
            Text(edit.problem?.text ?? "")
            Button(mineTitle(edit)) { store.useMine(edit) }
            Button(edit.problem == .gone ? "Discard My Version" : "Keep the USB's Version", role: .destructive) { store.drop(edit) }
        } header: {
            Text("“\(edit.name)” needs your choice")
        }
    }

    private func mineTitle(_ edit: CarPlaylistStore.Edit) -> String {
        if edit.after == nil { return "Delete It Anyway" }
        return edit.problem == .gone ? "Make It Again" : "Use My Version"
    }
}

// MARK: - Editor

struct CarPlaylistEditor: View {
    /// The same song can be in a list twice.
    private struct Entry: Identifiable {
        let id = UUID()
        let song: CarSong
    }

    @ObservedObject private var store = CarPlaylistStore.shared
    var bottomInset: CGFloat = 0

    @Environment(\.dismiss) private var dismiss
    @State private var list: CarPlaylist
    @State private var name: String
    @State private var entries: [Entry]
    @State private var changed = false
    @State private var adding = false
    @State private var discarding = false
    @State private var problem: String?

    init(list: CarPlaylist, bottomInset: CGFloat = 0) {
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
        .navigationTitle(list.place == nil ? "New Playlist" : "Edit Playlist")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(changed)
        .toolbar {
            if changed {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { discarding = true } }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") { save() }
                    .disabled(!changed || trimmed.isEmpty || entries.isEmpty)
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
        problem = store.objection(to: trimmed, for: list)
        guard problem == nil else { return }
        list.name = trimmed
        list.songs = entries.map(\.song)
        store.save(list)
        dismiss()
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
