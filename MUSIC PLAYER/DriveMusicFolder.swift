//
//  DriveMusicFolder.swift
//  Grim
//
//  Created by rs on 16/10/2026.
//


//
//  DriveMusic.swift
//  Music tab: pick music folders from Google Drive, keep them as shortcuts,
//  browse them and stream tracks straight from Drive (no download).
//
//  - DriveMusicStore          persisted folder shortcuts
//  - DriveStream              Drive file -> authenticated AVURLAsset
//  - DriveMusic               DriveItem -> MusicTrack, recursive crawl
//  - DriveMusicFolderModel    one folder level (sub-folders + audio files)
//  - DriveMusicPickerSheet    "Add Drive Folder" picker
//  - DriveMusicFolderView     shortcut destination: browse + Play / Shuffle
//  - DriveMusicSection        shortcut rows embedded in MusicView
//

import SwiftUI
import UIKit
import Combine
import AVFoundation
import UniformTypeIdentifiers

// MARK: - Shortcut store

struct DriveMusicFolder: Identifiable, Codable, Hashable {
    let id: String
    var name: String
}

@MainActor
final class DriveMusicStore: ObservableObject {
    static let shared = DriveMusicStore()

    @Published private(set) var folders: [DriveMusicFolder] = []
    private let key = "music.driveFolders.v1"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let list = try? JSONDecoder().decode([DriveMusicFolder].self, from: data) {
            folders = list
        }
    }

    func contains(_ id: String) -> Bool { folders.contains { $0.id == id } }

    func add(_ folder: DriveMusicFolder) {
        guard !contains(folder.id) else { return }
        folders.append(folder)
        save()
    }

    func remove(_ folder: DriveMusicFolder) {
        folders.removeAll { $0.id == folder.id }
        save()
    }

    func rename(_ folder: DriveMusicFolder, to name: String) {
        guard let i = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        folders[i].name = name
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(folders) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: - Streaming

enum DriveStream {
    /// `https://www.googleapis.com/drive/v3/files/<id>?alt=media…#ext=mp3`
    /// The fragment never reaches the server; it only tells us the file type
    /// so AVPlayer can be given a MIME type when Drive reports a generic one.
    static func url(id: String, ext: String) -> URL {
        var s = "https://www.googleapis.com/drive/v3/files/\(id)?alt=media&supportsAllDrives=true"
        if !ext.isEmpty { s += "#ext=\(ext.lowercased())" }
        return URL(string: s)!
    }

    static func isStream(_ url: URL) -> Bool {
        url.host == "www.googleapis.com" && url.path.hasPrefix("/drive/v3/files/")
    }

    /// Plain asset for local files; bearer-authenticated asset for Drive streams.
    static func asset(for url: URL) async -> AVURLAsset {
        guard isStream(url), let token = try? await GoogleAuth.shared.validToken() else {
            return AVURLAsset(url: url)
        }
        var options: [String: Any] = [
            "AVURLAssetHTTPHeaderFieldsKey": ["Authorization": "Bearer \(token)"]
        ]
        if #available(iOS 17.0, *),
           let frag = url.fragment, frag.hasPrefix("ext="),
           let mime = UTType(filenameExtension: String(frag.dropFirst(4)))?.preferredMIMEType,
           mime.hasPrefix("audio/") {
            options[AVURLAssetOverrideMIMETypeKey] = mime
        }
        return AVURLAsset(url: url, options: options)
    }
}

// MARK: - DriveItem -> MusicTrack

extension DriveItem {
    var fileExtension: String { (name as NSString).pathExtension.lowercased() }

    /// Audio AVPlayer can actually stream (ogg / opus / webm are not supported by iOS).
    var isPlayableAudio: Bool {
        guard !isFolder, !isGoogleDoc else { return false }
        let blocked: Set<String> = ["audio/ogg", "audio/opus", "audio/webm", "audio/x-ogg"]
        if blocked.contains(mimeType) { return false }
        return mimeType.hasPrefix("audio/") || MusicScanner.exts.contains(fileExtension)
    }
}

enum DriveMusic {
    static func track(for item: DriveItem, album: String) -> MusicTrack {
        MusicTrack(url: DriveStream.url(id: item.id, ext: item.fileExtension),
                   title: (item.name as NSString).deletingPathExtension,
                   artist: "Google Drive",
                   album: album,
                   duration: 0)
    }

    static func sortedAudio(_ items: [DriveItem]) -> [DriveItem] {
        items.filter(\.isPlayableAudio)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Every playable file under `id`, depth-first (files first, then sub-folders).
    static func crawl(_ id: String, album: String, depth: Int = 5, limit: Int = 1500) async throws -> [MusicTrack] {
        var out: [MusicTrack] = []
        try await walk(id, album: album, depth: depth, limit: limit, into: &out)
        return out
    }

    private static func walk(_ id: String, album: String, depth: Int, limit: Int,
                             into out: inout [MusicTrack]) async throws {
        try Task.checkCancellation()
        let all = try await GoogleDriveAPI.list(parent: id)
        out += sortedAudio(all).map { track(for: $0, album: album) }
        guard depth > 0, out.count < limit else { return }
        let subs = all.filter(\.isFolder)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for f in subs where out.count < limit {
            try await walk(f.id, album: f.name, depth: depth - 1, limit: limit, into: &out)
        }
    }
}

// MARK: - One folder level

@MainActor
final class DriveMusicFolderModel: ObservableObject {
    let id: String
    let name: String

    @Published private(set) var folders: [DriveItem] = []
    @Published private(set) var files: [DriveItem] = []
    @Published private(set) var loading = false
    @Published private(set) var loaded = false
    @Published var error: String?

    init(id: String, name: String) { self.id = id; self.name = name }

    var tracks: [MusicTrack] { files.map { DriveMusic.track(for: $0, album: name) } }

    func load(force: Bool = false) async {
        guard force || !loaded else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let all = try await GoogleDriveAPI.list(parent: id)
            folders = all.filter(\.isFolder)
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            files = DriveMusic.sortedAudio(all)
            loaded = true
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Folder picker (add shortcut)

struct DriveMusicPickerSheet: View {
    let onPick: (DriveMusicFolder) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = GoogleAuth.shared
    @ObservedObject private var store = DriveMusicStore.shared

    @State private var trail: [DriveCrumb] = []
    @State private var folders: [DriveItem] = []
    @State private var loading = false
    @State private var signingIn = false
    @State private var errorText: String?

    private var currentID: String { trail.last?.id ?? "root" }
    private var title: String { trail.last?.name ?? "My Drive" }
    private var alreadyAdded: Bool { !trail.isEmpty && store.contains(currentID) }

    var body: some View {
        NavigationStack {
            Group {
                if auth.isSignedIn { list } else { signIn }
            }
            .libraryBackground()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if trail.isEmpty {
                        Button("Cancel") { dismiss() }.foregroundColor(LibraryTheme.accent)
                    } else {
                        Button { trail.removeLast() } label: {
                            Label("Back", systemImage: "chevron.left").foregroundColor(LibraryTheme.accent)
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if auth.isSignedIn {
                        Button(alreadyAdded ? "Added" : "Select Folder") {
                            guard let last = trail.last else { return }
                            onPick(DriveMusicFolder(id: last.id, name: last.name))
                            dismiss()
                        }
                        .fontWeight(.semibold)
                        .foregroundColor(LibraryTheme.accent)
                        .disabled(trail.isEmpty || alreadyAdded)
                    }
                }
            }
            .task(id: "\(auth.isSignedIn)-\(currentID)") { await load() }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }

    private var list: some View {
        List {
            LibraryHeader(eyebrow: trail.isEmpty ? "Music · Google Drive" : "Choose music folder", title: title)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

            if loading && folders.isEmpty {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            } else if let errorText {
                Text(errorText)
                    .foregroundColor(LibraryTheme.secondary)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            } else if folders.isEmpty {
                Text("No subfolders — tap Select Folder to use this one")
                    .font(.subheadline)
                    .foregroundColor(LibraryTheme.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }

            ForEach(folders) { f in
                Button { trail.append(DriveCrumb(id: f.id, name: f.name)) } label: {
                    HStack(spacing: 14) {
                        DriveTile(item: f, side: 42, iconSize: 18, corner: 11)
                        Text(f.name)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white).lineLimit(1)
                        Spacer(minLength: 0)
                        if store.contains(f.id) {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(LibraryTheme.accent)
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(LibraryTheme.chevron)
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
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 18) {
            LibraryHeader(eyebrow: "Music · Google Drive", title: "Google Drive")
            VStack(spacing: 16) {
                LibraryIconTile(symbol: "externaldrive.fill.badge.icloud", side: 64)
                Text("Connect Google Drive").font(.title3.bold()).foregroundColor(.white)
                Text("Pick a music folder and stream it without downloading.")
                    .font(.subheadline).foregroundColor(LibraryTheme.secondary)
                    .multilineTextAlignment(.center)
                if let errorText {
                    Text(errorText).font(.footnote).foregroundColor(.red).multilineTextAlignment(.center)
                }
                Button {
                    guard !signingIn else { return }
                    signingIn = true
                    Task {
                        defer { signingIn = false }
                        do { try await auth.signIn() }
                        catch GoogleAuthError.cancelled {}
                        catch let e as NSError where e.domain == "com.apple.AuthenticationServices.WebAuthenticationSession" && e.code == 1 {}
                        catch { errorText = error.localizedDescription }
                    }
                } label: {
                    HStack {
                        if signingIn { ProgressView().tint(.white) }
                        Text("Sign in with Google").fontWeight(.semibold)
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Capsule().fill(LibraryTheme.accent))
                }
                .buttonStyle(.plain)
                .disabled(signingIn)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .libraryCard()
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private func load() async {
        guard auth.isSignedIn else { return }
        folders = []
        errorText = nil
        loading = true
        defer { loading = false }
        do { folders = try await GoogleDriveAPI.listFolders(parent: currentID) }
        catch {
            if !DriveStore.isCancel(error) { errorText = error.localizedDescription }
        }
    }
}

// MARK: - Folder browser (shortcut destination)

struct DriveMusicFolderView: View {
    let folder: DriveMusicFolder
    /// Root shortcut is presented in a sheet (own NavigationStack + Close); sub-folders are pushed.
    var isRoot: Bool = true

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = MusicPlayerEngine.shared
    @ObservedObject private var auth = GoogleAuth.shared
    @StateObject private var model: DriveMusicFolderModel

    @State private var crawling = false
    @State private var crawlError: String?

    init(folder: DriveMusicFolder, isRoot: Bool = true) {
        self.folder = folder
        self.isRoot = isRoot
        _model = StateObject(wrappedValue: DriveMusicFolderModel(id: folder.id, name: folder.name))
    }

    var body: some View {
        Group {
            if isRoot { NavigationStack { content } } else { content }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
    }

    private var content: some View {
        List {
            header
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))

            if !auth.isSignedIn {
                note("Sign in to Google Drive from Add Drive Folder to stream this folder.")
            } else if model.loading && !model.loaded {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            } else if let e = model.error ?? crawlError {
                note(e)
            } else if model.loaded && model.folders.isEmpty && model.files.isEmpty {
                note("No playable audio in this folder")
            }

            ForEach(model.folders) { f in
                NavigationLink {
                    DriveMusicFolderView(folder: DriveMusicFolder(id: f.id, name: f.name), isRoot: false)
                } label: {
                    HStack(spacing: 14) {
                        DriveTile(item: f, side: 46, iconSize: 19, corner: 12)
                        Text(f.name)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .listRowBackground(LibraryRowBackground())
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
            }

            let tracks = model.tracks
            ForEach(tracks) { t in
                Button { player.play(t, in: tracks) } label: { row(t) }
                    .buttonStyle(.plain)
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                    .contextMenu {
                        Button { player.playNext(t) } label: { Label("Play Next", systemImage: "text.insert") }
                        Button { player.addToQueue(t) } label: { Label("Add to Queue", systemImage: "text.append") }
                    }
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
            if isRoot {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }.foregroundColor(LibraryTheme.accent)
                }
            }
        }
        .task(id: auth.isSignedIn) { if auth.isSignedIn { await model.load() } }
        .refreshable { await model.load(force: true) }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            LibraryHeader(eyebrow: isRoot ? "Music · Google Drive" : "Google Drive · Folder", title: folder.name)

            HStack(spacing: 10) {
                Button { playAll(shuffled: false) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                        Text("Play")
                    }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 22).padding(.vertical, 11)
                        .background(Capsule().fill(LibraryTheme.accent))
                }
                Button { playAll(shuffled: true) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "shuffle")
                        Text("Shuffle")
                    }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 22).padding(.vertical, 11)
                        .background(Capsule().fill(LibraryTheme.card))
                        .overlay(Capsule().stroke(LibraryTheme.stroke, lineWidth: 1))
                }
                if crawling { ProgressView().padding(.leading, 4) }
                Spacer()
                Text("\(model.files.count) song\(model.files.count == 1 ? "" : "s")")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(0.6)
                    .foregroundColor(LibraryTheme.secondary)
            }
            .buttonStyle(.plain)
            .disabled(crawling || !auth.isSignedIn)

            if !model.folders.isEmpty {
                Text("Play and Shuffle include sub-folders")
                    .font(.system(size: 12))
                    .foregroundColor(LibraryTheme.secondary)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundColor(LibraryTheme.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    private func row(_ t: MusicTrack) -> some View {
        let isCurrent = player.current?.id == t.id
        return HStack(spacing: 14) {
            MusicArtworkView(url: t.url, side: 46, corner: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(isCurrent ? LibraryTheme.accentSoft : .white)
                    .lineLimit(1)
                Text(t.album)
                    .font(.system(size: 13))
                    .foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1)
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

    // MARK: Actions

    /// Crawls this folder and every sub-folder, then streams from the first track.
    private func playAll(shuffled: Bool) {
        guard !crawling else { return }
        crawling = true
        crawlError = nil
        Task {
            defer { crawling = false }
            do {
                let all = try await DriveMusic.crawl(folder.id, album: folder.name)
                guard !all.isEmpty else { crawlError = "No playable audio in this folder"; return }
                if shuffled {
                    player.playShuffled(all)
                } else {
                    player.setShuffle(false)
                    player.play(all[0], in: all)
                }
            } catch is CancellationError {
            } catch {
                crawlError = error.localizedDescription
            }
        }
    }
}

// MARK: - Shortcut rows (embedded in MusicView's List)

struct DriveMusicSection: View {
    @ObservedObject private var store = DriveMusicStore.shared
    let query: String
    let onOpen: (DriveMusicFolder) -> Void

    @AppStorage("music.driveCollapsed") private var collapsed = false

    private var shown: [DriveMusicFolder] {
        guard !query.isEmpty else { return store.folders }
        return store.folders.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        if !shown.isEmpty {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) { collapsed.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "externaldrive.fill.badge.icloud").font(.system(size: 11, weight: .bold))
                    Text("GOOGLE DRIVE")
                        .font(.system(size: 12, weight: .semibold)).tracking(0.6)
                    Text("\(shown.count)")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                }
                .foregroundColor(LibraryTheme.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 30, bottom: 4, trailing: 30))

            if !collapsed {
                ForEach(shown) { f in
                    Button { onOpen(f) } label: {
                        HStack(spacing: 14) {
                            LibraryIconTile(symbol: "folder.fill", side: 46)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(f.name)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundColor(.white).lineLimit(1)
                                Text("Google Drive · Stream")
                                    .font(.system(size: 13))
                                    .foregroundColor(LibraryTheme.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(LibraryTheme.secondary.opacity(0.6))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(LibraryRowBackground())
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
                    .contextMenu {
                        Button(role: .destructive) { store.remove(f) } label: {
                            Label("Remove Shortcut", systemImage: "minus.circle")
                        }
                    }
                }
            }
        }
    }
}
