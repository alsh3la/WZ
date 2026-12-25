//
//  CarSongs.swift
//  Menu tab: Car > Fix My Songs.
//
//  The car lists the songs on its USB that lack a title, artist, cover or lyrics (SongCheck.java there).
//  Grim looks for them online (MusicOnline), shows what it found, and only changes what was approved: it fetches
//  the song, writes the tags with the same code as the tag editor (MusicTagCodec), and puts the song back.
//

import AVFoundation
import SwiftUI

// MARK: - Model

@MainActor
final class CarSongFixer: ObservableObject {
    static let shared = CarSongFixer()

    enum Need: String, CaseIterable {
        case title, artist, cover, lyrics
    }

    struct Song: Identifiable, Hashable {
        let place: String
        let title: String
        let artist: String
        let album: String
        let seconds: Double
        let needs: Set<Need>

        var id: String { place }
        var fileName: String { (place as NSString).lastPathComponent }
        var plainName: String { (fileName as NSString).deletingPathExtension }
        var shownTitle: String { title.isEmpty ? plainName : title }
    }

    /// What would be written into a song. Only what it lacks.
    struct Fix {
        var title: String?
        var artist: String?
        var coverURL: URL?
        var thumbURL: URL?
        var lyrics: String?
        /// Album, year, genre and numbers from the match, for fields that are empty in the file.
        var others = MusicTags()
        /// Whether the match is clearly this song.
        var sure = false

        var isEmpty: Bool { title == nil && artist == nil && coverURL == nil && lyrics == nil }

        var summary: String {
            var parts: [String] = []
            if let title { parts.append("title “\(title)”") }
            if let artist { parts.append("artist “\(artist)”") }
            if coverURL != nil { parts.append("cover") }
            if let lyrics { parts.append(CarSongFixer.isTimed(lyrics) ? "timed lyrics" : "lyrics") }
            return "Adds " + parts.joined(separator: ", ")
        }
    }

    enum Progress: Equatable {
        case waiting, looking
        /// The search is over. The fix, the matches, or neither of them are there.
        case looked
        case saving, saved
        case failed(String)
    }

    struct Item: Identifiable {
        let song: Song
        var progress: Progress = .waiting
        var fix: Fix?
        var matches: [MusicOnline.Match] = []
        var id: String { song.place }
    }

    @Published private(set) var items: [Item] = []
    @Published var approved: Set<String> = []
    /// What goes on now, such as "Checking 30 of 420".
    @Published private(set) var work: String?
    @Published var note: String?
    @Published private(set) var checked = false
    @Published private(set) var isSaving = false

    private var task: Task<Void, Never>?
    private let link = CarLink.shared

    var isBusy: Bool { task != nil }
    /// Approved songs that still have something to write.
    var ready: [Item] { items.filter { approved.contains($0.id) && canApprove($0) } }
    var sure: [Item] { items.filter { $0.fix?.sure == true && canApprove($0) } }

    func item(_ id: String) -> Item? { items.first { $0.id == id } }

    func canApprove(_ item: Item) -> Bool {
        guard let fix = item.fix, !fix.isEmpty else { return false }
        switch item.progress {
        case .looked, .failed: return true
        default: return false
        }
    }

    private func change(_ id: String, _ edit: (inout Item) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        edit(&items[i])
    }

    func stop() { task?.cancel() }

    private func run(_ job: @escaping () async -> Void) {
        guard task == nil else { return }
        note = nil
        task = Task {
            await job()
            work = nil
            isSaving = false
            task = nil
        }
    }

    // MARK: Checking

    private struct Page: Decodable {
        struct Row: Decodable {
            let at: String
            let ms: Double
            let t: String
            let a: String
            let b: String
            let need: [String]
        }
        let all: Int
        let next: Int?
        let songs: [Row]
    }

    func start() {
        run {
            await self.check()
            await self.lookUp()
        }
    }

    private func check() async {
        items = []
        approved = []
        checked = false
        work = "Checking the songs on the car…"
        var from = 0
        var unsupported = 0
        do {
            while true {
                try Task.checkCancellation()
                let data = try await link.send("GET", "/check", ["from": String(from)], timeout: 120)
                let page = try JSONDecoder().decode(Page.self, from: data)
                for row in page.songs {
                    guard MusicTagCodec.canEdit(URL(fileURLWithPath: row.at)) else { unsupported += 1; continue }
                    items.append(Item(song: Song(place: row.at, title: row.t, artist: row.a, album: row.b,
                                                 seconds: row.ms / 1000, needs: Set(row.need.compactMap { Need(rawValue: $0) }))))
                }
                guard let next = page.next, next > from else { break }
                from = next
                work = "Checking \(next) of \(page.all) songs…"
            }
            checked = true
            if unsupported > 0 { note = "\(unsupported) songs are of a kind that can't store tags, such as WAV." }
        } catch let r as CarLink.Refused {
            note = r.status == 404 ? "Update Bluetooth+ on the car to 0.27 or newer first." : link.refusal(r)
        } catch {
            if !Task.isCancelled { note = "The connection to the car was lost." }
        }
    }

    // MARK: Looking online

    private func lookUp() async {
        let waiting = items.filter { $0.progress == .waiting }.map(\.song)
        for (i, song) in waiting.enumerated() {
            if Task.isCancelled { return }
            work = "Looking online, \(i + 1) of \(waiting.count)…"
            change(song.id) { $0.progress = .looking }
            let asked = await look(for: song)
            if Task.isCancelled {
                change(song.id) { $0.progress = .waiting }
                return
            }
            // Apple's search refuses when it is asked too often.
            if asked { try? await Task.sleep(for: .seconds(3)) }
        }
    }

    /// Goes on where it was stopped, and asks again for the songs with nothing found.
    func lookAgain() {
        for i in items.indices where items[i].progress == .looked && items[i].fix == nil && items[i].matches.isEmpty {
            items[i].progress = .waiting
        }
        run { await self.lookUp() }
    }

    /// Returns whether Apple's search was used.
    private func look(for song: Song) async -> Bool {
        let needsMatch = !song.needs.isDisjoint(with: [.title, .artist, .cover])
        var found: [MusicOnline.Match] = []
        if needsMatch {
            found = await MusicOnline.search(title: song.title, artist: song.artist, duration: song.seconds, fileName: song.plainName)
        }
        let best = MusicOnline.isConfident(found) ? found.first : nil
        var fix = await makeFix(song, best)
        // Lyrics for a song with a known name need no match.
        fix.sure = best != nil || !needsMatch
        change(song.id) {
            $0.fix = fix.isEmpty ? nil : fix
            $0.matches = Array(found.prefix(6))
            $0.progress = .looked
        }
        return needsMatch
    }

    private func makeFix(_ song: Song, _ match: MusicOnline.Match?) async -> Fix {
        var fix = Fix()
        if let match {
            if song.needs.contains(.title), !match.tags.title.isEmpty { fix.title = match.tags.title }
            if song.needs.contains(.artist), !match.tags.artist.isEmpty { fix.artist = match.tags.artist }
            if song.needs.contains(.cover) {
                fix.coverURL = match.artworkURL
                fix.thumbURL = match.thumbURL
            }
            fix.others = match.tags
        }
        if song.needs.contains(.lyrics) {
            let title = song.title.isEmpty ? (match?.tags.title ?? "") : song.title
            let artist = song.artist.isEmpty ? (match?.tags.artist ?? "") : song.artist
            // By the title alone it would often be another song.
            if !title.isEmpty, !artist.isEmpty {
                fix.lyrics = await MusicOnline.lyrics(title: title, artist: artist, album: song.album, duration: song.seconds)
            }
        }
        return fix
    }

    /// The person picked the right song from the matches.
    func choose(_ match: MusicOnline.Match, for song: Song) async {
        let fix = await makeFix(song, match)
        change(song.id) {
            $0.fix = fix.isEmpty ? nil : fix
            if case .failed = $0.progress { $0.progress = .looked }
        }
        if !fix.isEmpty { approved.insert(song.id) }
    }

    // MARK: Saving

    func save() {
        let these = ready
        guard !these.isEmpty else { return }
        run {
            self.isSaving = true
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = false }
            var saved = 0
            for (i, item) in these.enumerated() {
                if Task.isCancelled { break }
                guard let fix = item.fix else { continue }
                self.work = "Fixing \(i + 1) of \(these.count): \(item.song.shownTitle)"
                self.change(item.id) { $0.progress = .saving }
                do {
                    try await self.mend(item.song, fix)
                    self.change(item.id) { $0.progress = .saved }
                    self.approved.remove(item.id)
                    saved += 1
                } catch let r as CarLink.Refused {
                    let text = self.link.refusal(r)
                    self.change(item.id) { $0.progress = .failed(text) }
                    // These would stop every other song too.
                    if [401, 423, 507].contains(r.status) { self.note = text; return }
                } catch let problem as MusicTagError {
                    self.change(item.id) { $0.progress = .failed(problem.localizedDescription) }
                } catch {
                    self.change(item.id) { $0.progress = Task.isCancelled ? .looked : .failed("The connection to the car was lost.") }
                    if !Task.isCancelled { self.note = "The connection to the car was lost." }
                    return
                }
            }
            self.note = "\(saved) \(saved == 1 ? "song" : "songs") fixed."
        }
    }

    private func mend(_ song: Song, _ fix: Fix) async throws {
        let file = try await link.fetchFile(at: song.place, name: song.fileName)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let before = await Self.seconds(file)
        var tags = await Task.detached { await MusicTagCodec.read(file) }.value

        func fill(_ field: inout String, _ value: String?) {
            if MusicTagUtil.trim(field).isEmpty, let value { field = value }
        }
        fill(&tags.title, fix.title)
        fill(&tags.artist, fix.artist)
        fill(&tags.album, fix.others.album)
        fill(&tags.albumArtist, fix.others.albumArtist)
        fill(&tags.genre, fix.others.genre)
        fill(&tags.year, fix.others.year)
        if MusicTagUtil.trim(tags.track).isEmpty {
            tags.track = fix.others.track
            tags.trackTotal = fix.others.trackTotal
        }
        fill(&tags.disc, fix.others.disc)
        fill(&tags.lyrics, fix.lyrics)

        var artwork = MusicArtworkEdit.keep
        if let url = fix.coverURL {
            guard let data = await MusicOnline.artwork(url), UIImage(data: data) != nil else {
                throw MusicTagError.failed("The cover couldn't be loaded. Is this iPhone online?")
            }
            artwork = .replace(data)
        }
        let done = tags, picture = artwork
        try await Task.detached { try await MusicTagCodec.write(done, artwork: picture, to: file) }.value

        // The song on the stick is only replaced by one that still plays as long as before.
        let after = await Self.seconds(file)
        guard after > 0 || before == 0, abs(after - before) < 1.5 else {
            throw MusicTagError.failed("The song didn't open anymore with its new tags, so the car keeps the old file.")
        }
        try Task.checkCancellation()
        try await link.putFile(file, at: song.place)
    }

    nonisolated static func seconds(_ url: URL) async -> Double {
        guard let d = try? await AVURLAsset(url: url).load(.duration), d.seconds.isFinite else { return 0 }
        return d.seconds
    }

    nonisolated static func isTimed(_ lyrics: String) -> Bool {
        lyrics.range(of: #"\[\d{1,3}:\d{2}"#, options: .regularExpression) != nil
    }

    /// After the tag editor was used on a song.
    func editedByHand(_ place: String) {
        approved.remove(place)
        change(place) { $0.progress = .saved }
    }
}

// MARK: - Editing one song by hand

/// A song from the car, on this iPhone while the tag editor is open.
struct CarTagEdit: Identifiable {
    let id = UUID()
    let place: String
    let track: MusicTrack
    private let before: String

    @MainActor
    static func open(_ place: String) async throws -> CarTagEdit {
        let file = try await CarLink.shared.fetchFile(at: place, name: (place as NSString).lastPathComponent)
        return CarTagEdit(place: place, track: await MusicScanner.loadMetadata(file), before: stamp(file))
    }

    private init(place: String, track: MusicTrack, before: String) {
        self.place = place
        self.track = track
        self.before = before
    }

    var wasSaved: Bool { Self.stamp(track.url) != before }

    @MainActor
    func putBack() async throws { try await CarLink.shared.putFile(track.url, at: place) }

    func clear() { try? FileManager.default.removeItem(at: track.url.deletingLastPathComponent()) }

    private static func stamp(_ url: URL) -> String {
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (a?[.size] as? NSNumber)?.int64Value ?? 0
        let date = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size) \(date)"
    }
}

/// Opens the tag editor on a song from the car, and hands the song over when it was changed.
private struct CarTagEditorSheet: ViewModifier {
    @Binding var edit: CarTagEdit?
    let closed: (CarTagEdit) -> Void
    /// The binding is empty by the time the sheet has gone.
    @State private var last: CarTagEdit?

    func body(content: Content) -> some View {
        content.sheet(item: $edit, onDismiss: {
            if let last { closed(last) }
            last = nil
        }) { edit in
            MusicTagEditorView(track: edit.track)
                .onAppear { last = edit }
        }
    }
}

extension View {
    func carTagEditor(_ edit: Binding<CarTagEdit?>, closed: @escaping (CarTagEdit) -> Void) -> some View {
        modifier(CarTagEditorSheet(edit: edit, closed: closed))
    }
}

// MARK: - List

struct CarSongsView: View {
    var bottomInset: CGFloat = 0

    @ObservedObject private var fixer = CarSongFixer.shared
    @ObservedObject private var accentManager = AccentThemeManager.shared

    private var accent: Color { accentManager.current.accent }

    private var found: [CarSongFixer.Item] { fixer.items.filter { $0.fix != nil && $0.progress != .saved } }
    private var unsure: [CarSongFixer.Item] { fixer.items.filter { $0.fix == nil && !$0.matches.isEmpty && $0.progress != .saved } }
    private var open: [CarSongFixer.Item] { fixer.items.filter { $0.fix == nil && $0.matches.isEmpty && $0.progress != .saved } }
    private var saved: [CarSongFixer.Item] { fixer.items.filter { $0.progress == .saved } }

    var body: some View {
        List {
            Section {
                if let work = fixer.work {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(work).font(.subheadline).lineLimit(2)
                        Spacer()
                        Button("Stop") { fixer.stop() }.buttonStyle(.borderless)
                    }
                } else {
                    Button(fixer.checked ? "Check Again" : "Check My Songs", systemImage: "waveform.badge.magnifyingglass") { fixer.start() }
                    if fixer.checked, !open.isEmpty {
                        Button("Look Online Again", systemImage: "arrow.clockwise") { fixer.lookAgain() }
                    }
                }
                if let note = fixer.note { Text(note).font(.subheadline).foregroundStyle(.secondary) }
                if fixer.checked, fixer.items.isEmpty {
                    Label("Every song has a title, artist, cover and lyrics.", systemImage: "checkmark.circle.fill")
                }
            } footer: {
                Text("Finds songs on the car's USB without a title, artist, cover or lyrics. Nothing changes until you approve it. Song names are sent to Apple's music search and to the lyrics sites.")
            }
            if !found.isEmpty {
                Section {
                    if !fixer.sure.isEmpty {
                        Button("Approve the \(fixer.sure.count) Sure Ones", systemImage: "checkmark.circle") {
                            fixer.approved.formUnion(fixer.sure.map(\.id))
                        }
                        .disabled(fixer.isSaving)
                    }
                    ForEach(found) { row($0) }
                } header: {
                    Text("Found")
                }
            }
            if !unsure.isEmpty {
                Section { ForEach(unsure) { row($0) } } header: { Text("Which song is it?") }
            }
            if !open.isEmpty {
                Section { ForEach(open) { row($0) } } header: { Text(fixer.isBusy ? "Waiting" : "Nothing found") }
            }
            if !saved.isEmpty {
                Section { ForEach(saved) { row($0) } } header: { Text("Fixed") }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if !fixer.ready.isEmpty {
                    Button { fixer.save() } label: {
                        Text("Fix \(fixer.ready.count) \(fixer.ready.count == 1 ? "Song" : "Songs")").frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .disabled(fixer.isBusy)
                    .padding()
                    .background(.bar)
                }
                Color.clear.frame(height: bottomInset)
            }
        }
        .navigationTitle("Fix My Songs")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ item: CarSongFixer.Item) -> some View {
        let picked = fixer.approved.contains(item.id)
        return HStack(spacing: 12) {
            if fixer.canApprove(item) {
                Button {
                    if picked { fixer.approved.remove(item.id) } else { fixer.approved.insert(item.id) }
                } label: {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(picked ? accent : .secondary)
                        .frame(minWidth: 32, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .disabled(fixer.isSaving)
                .accessibilityLabel("Approve \(item.song.shownTitle)")
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
            NavigationLink { CarSongFixView(id: item.id, bottomInset: bottomInset) } label: {
                HStack(spacing: 12) {
                    CarSongThumb(url: item.fix?.thumbURL, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.song.shownTitle).lineLimit(1)
                        Text(detail(item)).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
    }

    private func detail(_ item: CarSongFixer.Item) -> String {
        switch item.progress {
        case .waiting, .looking:
            return "Needs " + CarSongFixer.Need.allCases.filter { item.song.needs.contains($0) }.map(\.rawValue).joined(separator: ", ")
        case .saving: return "Saving…"
        case .saved: return item.song.fileName
        case .failed(let why): return why
        case .looked:
            if let fix = item.fix { return fix.summary }
            return item.matches.isEmpty ? "Tap to edit it by hand" : "Tap to choose the right one"
        }
    }
}

private struct CarSongThumb: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Image(systemName: "music.note").foregroundStyle(.secondary).frame(width: size, height: size).background(.quaternary)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }
}

// MARK: - One song

struct CarSongFixView: View {
    let id: String
    var bottomInset: CGFloat = 0

    @ObservedObject private var fixer = CarSongFixer.shared
    @State private var busy = false
    @State private var problem: String?
    @State private var edit: CarTagEdit?

    var body: some View {
        List {
            if let item = fixer.item(id) {
                Section("Now") {
                    LabeledContent("File", value: item.song.fileName)
                    LabeledContent("Title", value: item.song.title.isEmpty ? "Missing" : item.song.title)
                    LabeledContent("Artist", value: item.song.artist.isEmpty ? "Missing" : item.song.artist)
                    LabeledContent("Cover", value: item.song.needs.contains(.cover) ? "Missing" : "Yes")
                    LabeledContent("Lyrics", value: item.song.needs.contains(.lyrics) ? "Missing" : "Yes")
                }
                if let fix = item.fix, item.progress != .saved { proposal(fix, item) }
                if !item.matches.isEmpty, item.progress != .saved {
                    Section("Choose the right song") {
                        ForEach(item.matches) { match in
                            Button { choose(match, item.song) } label: { matchRow(match) }
                        }
                    }
                }
                Section {
                    Button("Edit by Hand", systemImage: "pencil") { open(item.song.place) }
                    if let problem { Text(problem).font(.subheadline).foregroundStyle(.secondary) }
                } footer: {
                    Text("Opens your tag and lyrics editor. The song goes back to the car when you save.")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottomInset) }
        .disabled(busy || fixer.isSaving)
        .overlay { if busy { ProgressView().controlSize(.large) } }
        .navigationTitle(fixer.item(id)?.song.shownTitle ?? "Song")
        .navigationBarTitleDisplayMode(.inline)
        .carTagEditor($edit) { putBack($0) }
    }

    @ViewBuilder
    private func proposal(_ fix: CarSongFixer.Fix, _ item: CarSongFixer.Item) -> some View {
        Section {
            if let title = fix.title { LabeledContent("Title", value: title) }
            if let artist = fix.artist { LabeledContent("Artist", value: artist) }
            if let cover = fix.coverURL {
                HStack {
                    Text("Cover")
                    Spacer()
                    CarSongThumb(url: cover, size: 120)
                }
            }
            if let lyrics = fix.lyrics {
                DisclosureGroup(CarSongFixer.isTimed(lyrics) ? "Timed lyrics" : "Lyrics") {
                    Text(lyrics).font(.footnote).textSelection(.enabled)
                }
            }
            Toggle("Approve", isOn: Binding(
                get: { fixer.approved.contains(id) },
                set: { if $0 { fixer.approved.insert(id) } else { fixer.approved.remove(id) } }
            ))
            .disabled(!fixer.canApprove(item))
        } header: {
            Text("To add")
        } footer: {
            Text(fix.others == MusicTags() ? "" : "Also fills in the album, year, genre and track number where the file has none.")
        }
    }

    private func matchRow(_ match: MusicOnline.Match) -> some View {
        HStack(spacing: 12) {
            CarSongThumb(url: match.thumbURL, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(match.tags.title).foregroundStyle(.primary).lineLimit(1)
                Text([match.tags.artist, match.tags.album].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text("\(Int((match.confidence * 100).rounded()))%").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func choose(_ match: MusicOnline.Match, _ song: CarSongFixer.Song) {
        busy = true
        Task {
            await fixer.choose(match, for: song)
            busy = false
        }
    }

    private func open(_ place: String) {
        busy = true
        problem = nil
        Task {
            do { edit = try await CarTagEdit.open(place) } catch { tell(error) }
            busy = false
        }
    }

    private func putBack(_ edit: CarTagEdit) {
        guard edit.wasSaved else { edit.clear(); return }
        busy = true
        Task {
            do {
                try await edit.putBack()
                fixer.editedByHand(edit.place)
                problem = "Saved on the car."
            } catch {
                tell(error)
            }
            edit.clear()
            busy = false
        }
    }

    private func tell(_ error: Error) {
        problem = (error as? CarLink.Refused).map { CarLink.shared.refusal($0) } ?? "The connection to the car was lost."
    }
}
