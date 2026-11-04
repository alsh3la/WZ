//
//  MusicOnline.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  MusicTagEditor.swift
//  Grim
//
//  Tag editor sheet: edit title / artist / album / genre / year / track / disc / cover / lyrics,
//  auto-fill from the internet, and write everything into the file through MusicTagCodec.
//
//   • Metadata + cover  → iTunes Search API (no key)
//   • Lyrics            → LRCLIB (synced [mm:ss.xx] when available, else plain); lrc.red as second source
//   • MP3/AAC/M4A/FLAC  → embedded in the file; WAV/AIFF/CAF → lyrics saved as a sidecar .lrc
//

import SwiftUI
import UIKit
import PhotosUI

// MARK: - Online lookup

nonisolated enum MusicOnline {
    nonisolated struct Match: Identifiable, Sendable {
        let id: Int
        var tags: MusicTags
        var artworkURL: URL?      // 1000×1000
        var thumbURL: URL?        // 100×100, for the list
        var duration: Double
    }

    private nonisolated struct ITunesResponse: Decodable { let results: [ITunesSong] }
    private nonisolated struct ITunesSong: Decodable {
        let trackName: String?
        let artistName: String?
        let collectionName: String?
        let collectionArtistName: String?
        let primaryGenreName: String?
        let releaseDate: String?
        let trackNumber: Int?
        let trackCount: Int?
        let discNumber: Int?
        let discCount: Int?
        let artworkUrl100: String?
        let trackTimeMillis: Double?
    }

    private nonisolated struct LRCLibItem: Decodable {
        var duration: Double?
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?
        var best: String? {
            for s in [syncedLyrics, plainLyrics] {
                if let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
            }
            return nil
        }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.httpAdditionalHeaders = ["User-Agent": "Grim/1.0"]
        return URLSession(configuration: c)
    }()

    private static func get(_ base: String, _ query: [(String, String)]) async -> Data? {
        guard var c = URLComponents(string: base) else { return nil }
        c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = c.url,
              let (d, r) = try? await session.data(from: url),
              (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }

    private static func norm(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Best match first.
    static func search(title: String, artist: String, duration: Double) async -> [Match] {
        let term = [title, artist].filter { !$0.isEmpty }.joined(separator: " ")
        guard !term.isEmpty,
              let d = await get("https://itunes.apple.com/search",
                                [("term", term), ("media", "music"), ("entity", "song"), ("limit", "15")]),
              let r = try? JSONDecoder().decode(ITunesResponse.self, from: d) else { return [] }

        let matches = r.results.enumerated().compactMap { i, s -> Match? in
            guard let name = s.trackName, !name.isEmpty else { return nil }
            var t = MusicTags()
            t.title = name
            t.artist = s.artistName ?? ""
            t.album = s.collectionName ?? ""
            t.albumArtist = s.collectionArtistName ?? ""
            t.genre = s.primaryGenreName ?? ""
            t.year = String((s.releaseDate ?? "").prefix(4))
            if let n = s.trackNumber { t.track = String(n) }
            if let n = s.trackCount { t.trackTotal = String(n) }
            if let n = s.discNumber {
                if let total = s.discCount, total > 1 { t.disc = "\(n)/\(total)" } else { t.disc = String(n) }
            }
            let thumb = s.artworkUrl100.flatMap { URL(string: $0) }
            let big = s.artworkUrl100.flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "1000x1000bb")) }
            return Match(id: i, tags: t, artworkURL: big, thumbURL: thumb, duration: (s.trackTimeMillis ?? 0) / 1000)
        }

        func score(_ m: Match) -> Double {          // lower = better
            var v = 0.0
            let a = norm(m.tags.title), b = norm(title)
            if a == b { v -= 100 } else if !b.isEmpty, a.contains(b) || b.contains(a) { v -= 40 }
            let x = norm(m.tags.artist), y = norm(artist)
            if !y.isEmpty, x.contains(y) || y.contains(x) { v -= 30 }
            if duration > 0, m.duration > 0 { v += min(abs(m.duration - duration), 60) }
            return v
        }
        return matches.sorted { score($0) < score($1) }
    }

    static func artwork(_ url: URL) async -> Data? {
        guard let (d, r) = try? await session.data(from: url),
              (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }

    /// LRCLIB first. If it finds nothing (or only unsynced text), lrc.red is tried as the second source.
    /// nil = nothing found anywhere.
    static func lyrics(title: String, artist: String, album: String, duration: Double) async -> String? {
        guard !title.isEmpty else { return nil }

        let main = await lrclibLyrics(title: title, artist: artist, album: album, duration: duration)
        if let main, isSynced(main) { return main }

        if let second = await LRCRed.lyrics(title: title, artist: artist, duration: duration) { return second }
        return main
    }

    private static func isSynced(_ s: String) -> Bool {
        s.range(of: #"\[\d{1,3}:\d{2}"#, options: .regularExpression) != nil
    }

    /// Synced LRC if LRCLIB has it, otherwise plain text.
    private static func lrclibLyrics(title: String, artist: String, album: String, duration: Double) async -> String? {

        if duration > 0, !artist.isEmpty {
            var q = [("track_name", title), ("artist_name", artist), ("duration", String(Int(duration.rounded())))]
            if !album.isEmpty { q.append(("album_name", album)) }
            if let d = await get("https://lrclib.net/api/get", q),
               let item = try? JSONDecoder().decode(LRCLibItem.self, from: d),
               let s = item.best { return s }
        }

        var q = [("track_name", title)]
        if !artist.isEmpty { q.append(("artist_name", artist)) }
        guard let d = await get("https://lrclib.net/api/search", q),
              let items = try? JSONDecoder().decode([LRCLibItem].self, from: d) else { return nil }

        let ok = items
            .filter { $0.instrumental != true && $0.best != nil
                && (duration <= 0 || abs(($0.duration ?? 0) - duration) <= 8) }
            .sorted { abs(($0.duration ?? 0) - duration) < abs(($1.duration ?? 0) - duration) }
        let pick = ok.first { !($0.syncedLyrics ?? "").isEmpty } ?? ok.first
        return pick?.best
    }
}

// MARK: - Model

@MainActor
final class MusicTagEditorModel: ObservableObject {
    let track: MusicTrack

    @Published var tags = MusicTags()
    @Published var artworkEdit: MusicArtworkEdit = .keep
    @Published var cover: UIImage?
    @Published var matches: [MusicOnline.Match] = []
    @Published var busy: String?
    @Published var message: String?
    @Published var error: String?
    @Published var saving = false
    @Published var loaded = false

    var canEmbed: Bool { MusicTagCodec.canEdit(track.url) }

    init(track: MusicTrack) { self.track = track }

    func load() async {
        guard !loaded else { return }
        let url = track.url
        var t = await Task.detached { await MusicTagCodec.read(url) }.value
        if t.title.isEmpty { t.title = track.title }
        if t.lyrics.isEmpty, let s = MusicTagCodec.readSidecar(url) { t.lyrics = s }
        tags = t
        cover = await MusicArtworkStore.shared.image(for: url)
        loaded = true
    }

    // MARK: Online

    func autoFill() async {
        guard busy == nil else { return }
        message = nil
        busy = "Searching…"
        defer { busy = nil }
        let found = await MusicOnline.search(title: tags.title, artist: tags.artist, duration: track.duration)
        matches = Array(found.prefix(6))
        guard let best = found.first else {
            message = "No match found (or you're offline)."
            return
        }
        await apply(best)
        if tags.lyrics.isEmpty {
            busy = "Finding lyrics…"
            await fetchLyrics()
        }
    }

    func apply(_ m: MusicOnline.Match) async {
        func pick(_ new: String, _ old: String) -> String { new.isEmpty ? old : new }
        tags.title = pick(m.tags.title, tags.title)
        tags.artist = pick(m.tags.artist, tags.artist)
        tags.album = pick(m.tags.album, tags.album)
        tags.albumArtist = pick(m.tags.albumArtist, tags.albumArtist)
        tags.genre = pick(m.tags.genre, tags.genre)
        tags.year = pick(m.tags.year, tags.year)
        tags.track = pick(m.tags.track, tags.track)
        tags.trackTotal = pick(m.tags.trackTotal, tags.trackTotal)
        tags.disc = pick(m.tags.disc, tags.disc)
        if let u = m.artworkURL, let d = await MusicOnline.artwork(u), let img = UIImage(data: d) {
            artworkEdit = .replace(d)
            cover = img
        }
    }

    func choose(_ m: MusicOnline.Match) async {
        guard busy == nil else { return }
        busy = "Applying…"
        defer { busy = nil }
        await apply(m)
    }

    func findLyrics() async {
        guard busy == nil else { return }
        busy = "Finding lyrics…"
        defer { busy = nil }
        message = nil
        await fetchLyrics()
    }

    private func fetchLyrics() async {
        let s = await MusicOnline.lyrics(title: tags.title, artist: tags.artist,
                                         album: tags.album, duration: track.duration)
        if let s { tags.lyrics = s } else { message = "No lyrics found online for this song." }
    }

    // MARK: Cover

    func setCover(_ data: Data) {
        guard var img = UIImage(data: data) else { error = "Couldn't read that image."; return }
        let m = max(img.size.width, img.size.height)
        if m > 1000 {
            let s = 1000 / m
            img = img.preparingThumbnail(of: CGSize(width: img.size.width * s, height: img.size.height * s)) ?? img
        }
        guard let jpg = img.jpegData(compressionQuality: 0.9) else { return }
        artworkEdit = .replace(jpg)
        cover = img
    }

    func removeCover() {
        artworkEdit = .remove
        cover = nil
    }

    // MARK: Save

    func save() async -> Bool {
        guard !saving else { return false }
        saving = true
        error = nil
        defer { saving = false }

        let url = track.url, t = tags, art = artworkEdit
        do {
            if MusicTagCodec.canEdit(url) {
                try await Task.detached { try await MusicTagCodec.write(t, artwork: art, to: url) }.value
                // A sidecar .lrc shadows embedded lyrics, so keep it in step.
                if MusicTagCodec.hasSidecar(url) { try MusicTagCodec.writeSidecar(t.lyrics, for: url) }
            } else {
                try MusicTagCodec.writeSidecar(t.lyrics, for: url)
            }
        } catch {
            self.error = error.localizedDescription
            return false
        }

        await MusicLyricsStore.shared.invalidate(url)
        await MusicArtworkStore.shared.forget(url)
        await MusicLibrary.shared.refresh(url)

        var updated = track
        if canEmbed {
            let title = MusicTagUtil.trim(t.title)
            if !title.isEmpty { updated.title = title }
            updated.artist = MusicTagUtil.trim(t.artist)
            updated.album = MusicTagUtil.trim(t.album)
        }
        MusicPlayerEngine.shared.replace(updated)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        return true
    }
}

// MARK: - View

struct MusicTagEditorView: View {
    let track: MusicTrack
    /// Opened from the empty lyrics screen: jump to lyrics and search for them.
    var startOnLyrics = false

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: MusicTagEditorModel
    @State private var pickedPhoto: PhotosPickerItem?

    init(track: MusicTrack, startOnLyrics: Bool = false) {
        self.track = track
        self.startOnLyrics = startOnLyrics
        _model = StateObject(wrappedValue: MusicTagEditorModel(track: track))
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        LibraryHeader(eyebrow: MusicTagFormat.of(track.url)?.label ?? "Lyrics · .lrc file",
                                      title: "Edit Tags")
                        if model.canEmbed {
                            onlineCard
                            coverCard
                            fieldsCard
                        } else {
                            Text("This file type can't store tags. Lyrics are saved as a .lrc file next to the song.")
                                .font(.system(size: 13))
                                .foregroundColor(LibraryTheme.secondary)
                        }
                        lyricsCard.id("lyrics")
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                }
                .scrollDismissesKeyboard(.interactively)
                .task {
                    await model.load()
                    if startOnLyrics {
                        proxy.scrollTo("lyrics", anchor: .top)
                        if model.tags.lyrics.isEmpty { await model.findLyrics() }
                    }
                }
            }
            .libraryBackground()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(LibraryTheme.accent)
                        .disabled(model.saving)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if model.saving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { if await model.save() { dismiss() } } }
                            .fontWeight(.semibold)
                            .foregroundColor(LibraryTheme.accent)
                            .disabled(!model.loaded)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
        .interactiveDismissDisabled(model.saving)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            Task {
                if let d = try? await item.loadTransferable(type: Data.self) { model.setCover(d) }
                pickedPhoto = nil
            }
        }
        .alert("Couldn't save", isPresented: Binding(get: { model.error != nil },
                                                    set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.error ?? "") }
    }

    // MARK: Cards

    private var onlineCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { Task { await model.autoFill() } } label: {
                Label("Auto-fill from Internet", systemImage: "wand.and.stars")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(LibraryTheme.accent))
            }
            .buttonStyle(.plain)
            .disabled(model.busy != nil || !model.loaded)

            status

            if !model.matches.isEmpty {
                Text("MATCHES")
                    .font(.system(size: 12, weight: .semibold)).tracking(0.6)
                    .foregroundColor(LibraryTheme.secondary)
                ForEach(model.matches) { m in
                    Button { Task { await model.choose(m) } } label: { matchRow(m) }
                        .buttonStyle(.plain)
                        .disabled(model.busy != nil)
                }
            }
        }
        .padding(14)
        .libraryCard(corner: 16)
    }

    @ViewBuilder private var status: some View {
        if let busy = model.busy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(busy).font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
            }
        } else if let message = model.message {
            Text(message).font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
        }
    }

    private func matchRow(_ m: MusicOnline.Match) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: m.thumbURL) { $0.resizable().scaledToFill() } placeholder: {
                ZStack {
                    LibraryTheme.tile
                    Image(systemName: "music.note").foregroundColor(LibraryTheme.accentSoft)
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(m.tags.title).font(.system(size: 15, weight: .medium)).foregroundColor(.white).lineLimit(1)
                Text([m.tags.artist, m.tags.album].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var coverCard: some View {
        HStack(spacing: 16) {
            ZStack {
                LibraryTheme.tile
                if let c = model.cover {
                    Image(uiImage: c).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundColor(LibraryTheme.accentSoft)
                }
            }
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 10) {
                Text("COVER")
                    .font(.system(size: 12, weight: .semibold)).tracking(0.6)
                    .foregroundColor(LibraryTheme.secondary)
                PhotosPicker(selection: $pickedPhoto, matching: .images) {
                    Label("Choose Photo", systemImage: "photo")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(LibraryTheme.accentSoft)
                }
                Button { model.removeCover() } label: {
                    Label("Remove", systemImage: "trash")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(model.cover == nil ? LibraryTheme.secondary : .red)
                }
                .buttonStyle(.plain)
                .disabled(model.cover == nil)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .libraryCard(corner: 16)
    }

    private var fieldsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            field("Title", $model.tags.title)
            field("Artist", $model.tags.artist)
            field("Album", $model.tags.album)
            field("Album Artist", $model.tags.albumArtist)
            field("Genre", $model.tags.genre)
            HStack(spacing: 14) {
                field("Year", $model.tags.year, keyboard: .numbersAndPunctuation)
                field("Disc", $model.tags.disc, keyboard: .numbersAndPunctuation)
            }
            HStack(spacing: 14) {
                field("Track", $model.tags.track, keyboard: .numberPad)
                field("Of", $model.tags.trackTotal, keyboard: .numberPad)
            }
        }
        .padding(14)
        .libraryCard(corner: 16)
    }

    private func field(_ label: String, _ text: Binding<String>, keyboard: UIKeyboardType = .default) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.system(size: 11, weight: .semibold)).tracking(0.6)
                .foregroundColor(LibraryTheme.secondary)
            TextField("", text: text)
                .foregroundColor(.white)
                .keyboardType(keyboard)
                .autocorrectionDisabled()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var lyricsCard: some View {
        let synced = MusicLyricsParser.parse(model.tags.lyrics)?.synced == true
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("LYRICS")
                    .font(.system(size: 12, weight: .semibold)).tracking(0.6)
                    .foregroundColor(LibraryTheme.secondary)
                if synced {
                    Text("TIME-SYNCED")
                        .font(.system(size: 10, weight: .bold)).tracking(0.5)
                        .foregroundColor(LibraryTheme.accentSoft)
                }
                Spacer()
                if !model.tags.lyrics.isEmpty {
                    Button { model.tags.lyrics = "" } label: {
                        Text("Clear").font(.system(size: 13, weight: .semibold)).foregroundColor(LibraryTheme.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Button { Task { await model.findLyrics() } } label: {
                    Label("Find Online", systemImage: "magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(LibraryTheme.accentSoft)
                }
                .buttonStyle(.plain)
                .disabled(model.busy != nil || !model.loaded)
            }

            if !model.canEmbed { status }

            TextEditor(text: $model.tags.lyrics)
                .scrollContentBackground(.hidden)
                .font(.system(size: 14, design: .monospaced))
                .foregroundColor(.white)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .frame(minHeight: 240)
                .overlay(alignment: .topLeading) {
                    if model.tags.lyrics.isEmpty {
                        Text("Paste plain text or LRC ([00:12.30] line)")
                            .font(.system(size: 14))
                            .foregroundColor(LibraryTheme.secondary)
                            .padding(.top, 8).padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
        }
        .padding(14)
        .libraryCard(corner: 16)
    }
}
