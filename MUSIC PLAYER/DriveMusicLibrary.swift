//
//  DriveMusicLibrary.swift
//  Grim
//
//  Flattens every Drive music shortcut (DriveMusicStore) into one list of
//  MusicTrack so MusicView can merge it with the local library.
//

import SwiftUI
import Combine
import UniformTypeIdentifiers

extension MusicTrack {
    /// True for tracks that stream from Google Drive.
    var isCloud: Bool { DriveStream.isStream(url) }

    /// Drive file id (the stream URL is `.../drive/v3/files/<id>?alt=media#ext=mp3`).
    var driveFileID: String? { isCloud ? url.lastPathComponent : nil }

    /// A DriveItem good enough for `GoogleDriveAPI.download` (only id + name + non-Google-Doc mime matter).
    var driveItem: DriveItem? {
        guard let id = driveFileID else { return nil }
        var ext = ""
        if let f = url.fragment, f.hasPrefix("ext=") { ext = String(f.dropFirst(4)) }
        let name = ext.isEmpty ? title : "\(title).\(ext)"
        let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "audio/mpeg"
        return DriveItem(id: id, name: name, mimeType: mime, size: nil, modifiedTime: nil, thumbnailLink: nil)
    }
}

/// Downloads a streamed Drive song into the Library (Documents), where it becomes a normal local track.
@MainActor
final class DriveMusicDownloader: ObservableObject {
    static let shared = DriveMusicDownloader()
    private init() {}

    @Published private(set) var active: Set<String> = []
    @Published var errorText: String?

    func download(_ track: MusicTrack) {
        guard let item = track.driveItem, !active.contains(item.id) else { return }
        active.insert(item.id)
        Task {
            defer { active.remove(item.id) }
            do {
                try await GoogleDriveAPI.download(item, to: LibraryStore.cloudMusic) { _ in }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                NotificationCenter.default.post(name: Notification.Name("FileDownloaded"), object: nil)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

@MainActor
final class DriveMusicLibrary: ObservableObject {
    static let shared = DriveMusicLibrary()

    @Published private(set) var tracks: [MusicTrack] = []
    @Published private(set) var isLoading = false

    /// folder id -> crawled tracks (in-memory; cleared on pull-to-refresh)
    private var cache: [String: [MusicTrack]] = [:]

    private init() {}

    func reload(force: Bool = false) async {
        // "Cloud Music" switch off: no Drive tracks, no network. The cache is kept for when it's turned back on.
        guard UserDefaults.standard.object(forKey: "music.cloudEnabled") as? Bool ?? true else {
            tracks = []
            return
        }
        let folders = DriveMusicStore.shared.folders
        guard GoogleAuth.shared.isSignedIn, !folders.isEmpty else {
            cache.removeAll()
            tracks = []
            return
        }

        if force { cache.removeAll() }
        cache = cache.filter { id, _ in folders.contains { $0.id == id } }
        publish(folders)

        isLoading = true
        defer { isLoading = false }

        for f in folders where cache[f.id] == nil {
            if Task.isCancelled { return }
            do {
                cache[f.id] = try await DriveMusic.crawl(f.id, album: f.name)
                publish(folders)
            } catch is CancellationError {
                return
            } catch {
                // Skip folders that fail (offline, removed, no access); retried on next reload.
            }
        }
    }

    private func publish(_ folders: [DriveMusicFolder]) {
        var seen = Set<URL>()
        tracks = folders
            .flatMap { cache[$0.id] ?? [] }
            .filter { seen.insert($0.url).inserted }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}
