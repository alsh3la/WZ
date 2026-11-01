//
//  InboxView.swift
//  Grim
//
//  The "Inbox" tab content — a single index of everything the app wants to
//  surface to the user:
//    • Exported .lrc files from the Lyrics Timestamp Corrector
//    • Internal notifications (background results, small heads-up messages)
//    • App update / new-feature announcements
//    • Imported files & saved reverse-image results
//    • Completed downloads from the Download Manager (MultipartDownload.swift),
//      picked up via BlobStore's `.blobStoreDidAddFile` notification
//
//  This file is the extension point for all of the above: to add a new kind
//  of item later, add a case to `InboxItemKind`, give it an icon/color below,
//  and call one of the `InboxStore.shared.add...` helpers from wherever the
//  event happens. Nothing else in the app needs to change.
//
//  UI/UX pass: image thumbnails for photo-based items, day-grouped sections,
//  filter chips, a proper in-app image viewer (pinch-to-zoom) instead of
//  relying on QuickLook for images, a redesigned detail card for
//  notifications/updates, and lightweight entrance/removal animations.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import QuickLook

// MARK: - Item Model

enum InboxItemKind: String, Codable, CaseIterable {
    case exportedLRC
    case notification
    case update
    case importedFile
    case savedReverseImage
    case loadoutSnapshot
    case metaAlert
    case download
    case savedSubtitle
    case rss
    // Add future kinds here (e.g. `case reminder`) and extend
    // `systemImage` / `accentColor` / `sourceLabel` below.
}

struct InboxItem: Identifiable, Codable, Equatable {
    let id: UUID
    let kind: InboxItemKind
    var title: String
    var subtitle: String
    var date: Date
    /// Absolute path on disk, only used by `.exportedLRC` items.
    var filePath: String?
    /// Whether the user has opened/viewed this item yet. Drives the unread
    /// dot in the row, the header badge count, and the "Unread" filter chip.
    var isRead: Bool = false
    /// Web link, only used by `.rss` items (article URL). Kept separate from
    /// `filePath` so removing an item never tries to delete anything on disk.
    var link: String?
    /// Which `RSSFeed` an `.rss` item came from (nil for older items saved
    /// before this existed — those are matched by subtitle, see
    /// `InboxView.feedID(for:)`).
    var feedID: UUID?

    init(
        kind: InboxItemKind,
        title: String,
        subtitle: String,
        date: Date = Date(),
        filePath: String? = nil,
        isRead: Bool = false,
        link: String? = nil,
        feedID: UUID? = nil
    ) {
        self.id = UUID()
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.date = date
        self.filePath = filePath
        self.isRead = isRead
        self.link = link
        self.feedID = feedID
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, subtitle, date, filePath, isRead, link, feedID
    }

    // Custom decode so older persisted items (written before `isRead`
    // existed) don't suddenly appear as a wall of unread items — they're
    // treated as already-seen. New items still default to unread via the
    // memberwise-style init above.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(InboxItemKind.self, forKey: .kind)
        title = try container.decode(String.self, forKey: .title)
        subtitle = try container.decode(String.self, forKey: .subtitle)
        date = try container.decode(Date.self, forKey: .date)
        filePath = try container.decodeIfPresent(String.self, forKey: .filePath)
        isRead = try container.decodeIfPresent(Bool.self, forKey: .isRead) ?? true
        link = try container.decodeIfPresent(String.self, forKey: .link)
        feedID = try container.decodeIfPresent(UUID.self, forKey: .feedID)
    }

    var linkURL: URL? {
        guard let link, let url = URL(string: link),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    var fileURL: URL? {
        guard let filePath else { return nil }
        return URL(fileURLWithPath: filePath)
    }

    /// Whether this item's underlying file is an image we can thumbnail and
    /// preview in-app (as opposed to a document QuickLook should handle).
    var isImageFile: Bool {
        switch kind {
        case .savedReverseImage, .loadoutSnapshot:
            return true
        case .importedFile, .download:
            guard let ext = fileURL?.pathExtension.lowercased() else { return false }
            return Self.imageExtensions.contains(ext)
        case .exportedLRC, .notification, .update, .metaAlert, .savedSubtitle, .rss:
            return false
        }
    }

    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "bmp", "tiff"
    ]

    /// Whether this item's underlying file is a video VLCKit should play,
    /// instead of handing it to QuickLook (which can't handle MKV, most
    /// HDR/Dolby Vision content, or a lot of the container/codec breadth
    /// VLCKit covers).
    var isVideoFile: Bool {
        switch kind {
        case .importedFile, .download:
            guard let ext = fileURL?.pathExtension.lowercased() else { return false }
            return Self.videoExtensions.contains(ext)
        case .savedReverseImage, .loadoutSnapshot, .exportedLRC, .notification, .update, .metaAlert, .savedSubtitle, .rss:
            return false
        }
    }

    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "avi", "webm", "wmv", "flv", "ts", "m2ts", "3gp"
    ]

    var systemImage: String {
        switch kind {
        case .exportedLRC:        return "music.note.list"
        case .notification:       return "bell.fill"
        case .update:              return "sparkles"
        case .importedFile:       return "square.and.arrow.down"
        case .savedReverseImage:  return "photo.on.rectangle.angled"
        case .loadoutSnapshot:    return "scope"
        case .metaAlert:           return "arrow.triangle.2.circlepath"
        case .download:            return "arrow.down.circle.fill"
        case .savedSubtitle:       return "captions.bubble.fill"
        case .rss:                 return "dot.radiowaves.left.and.right"
        }
    }

    var accentColor: Color {
        switch kind {
        case .exportedLRC:        return Theme.gold
        case .notification:       return AccentThemeManager.shared.current.accent
        case .update:              return Theme.textBright
        case .importedFile:       return AccentThemeManager.shared.current.accent
        case .savedReverseImage:  return AccentThemeManager.shared.current.accent
        case .loadoutSnapshot:    return .orange
        case .metaAlert:           return .yellow
        case .download:            return AccentThemeManager.shared.current.accent
        case .savedSubtitle:       return AccentThemeManager.shared.current.accent
        case .rss:                 return .orange
        }
    }

    /// Short, human-readable label for where this item came from. Shown in
    /// the inbox row so mixed-source items (lyrics exports, reverse-image
    /// saves, manual imports, etc.) are easy to tell apart at a glance.
    var sourceLabel: String {
        switch kind {
        case .exportedLRC:        return "Lyrics"
        case .notification:       return "Notification"
        case .update:              return "Update"
        case .importedFile:       return "Imported File"
        case .savedReverseImage:  return "Image Reverse"
        case .loadoutSnapshot:    return "Loadout"
        case .metaAlert:           return "Meta Alert"
        case .download:            return "Download"
        case .savedSubtitle:       return "Subtitle"
        case .rss:                 return "RSS"
        }
    }
}

// MARK: - Store

/// Single shared store for everything that shows up in the Inbox tab.
/// Persisted to UserDefaults so items survive app relaunches.
@MainActor
final class InboxStore: ObservableObject {
    static let shared = InboxStore()

    @Published private(set) var items: [InboxItem] = []

    private let storageKey = "wz_inbox_items_v1"
    private let dismissedKey = "wz_inbox_dismissed_v1"

    /// Canonical paths of files whose inbox rows were cleared with "Clear Inbox".
    /// The folder-scan syncs (downloads, subtitles, LRC exports) re-add any file
    /// they find on disk, so without this a cleared row would just reappear on
    /// the next launch or download notification. Files are never touched.
    private var dismissedPaths: Set<String> = []

    /// Canonical form of a file path. Dedupe used to compare raw path strings,
    /// so the same file reached as "/private/var/..." (notification / URLSession
    /// temp move) and "/var/..." (directory listing) counted as two files.
    ///
    /// The app container's UUID is also stripped: every Xcode build/reinstall can move the
    /// app to a new ".../Containers/Data/Application/<UUID>/", so the same file would
    /// otherwise look like a new one after each build and be added to the inbox again.
    private static func key(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            .replacingOccurrences(of: containerPattern, with: "", options: .regularExpression)
    }

    /// "<anything>/Containers/Data/Application/<UUID>"
    private static let containerPattern = #"^.*?/Containers/Data/Application/[0-9A-Fa-f-]{36}"#

    /// Re-points a path saved under an old app container at the current one.
    private static func rebase(_ path: String) -> String {
        guard let r = path.range(of: containerPattern, options: .regularExpression) else { return path }
        return NSHomeDirectory() + path[r.upperBound...]
    }

    /// `key` strings are container-relative, so check both forms.
    private static func existsOnDisk(_ key: String) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: key) || fm.fileExists(atPath: NSHomeDirectory() + key)
    }

    private var downloadObserver: NSObjectProtocol?
    private var subtitleDownloadObserver: NSObjectProtocol?

    private init() {
        load()
        loadDismissed()
        syncExportedLRCFiles()
        syncDownloadedFiles()
        syncSubtitleDownloads()

        downloadObserver = NotificationCenter.default.addObserver(
            forName: .blobStoreDidAddFile,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let url = notification.object as? URL else { return }
            Task { @MainActor in self?.addDownload(fileURL: url) }
        }

        // SubtitleDownloadBridge writes directly into Documents/Subdl/<movieName>/
        // and posts this notification instead of calling into InboxStore
        // directly (it has no reference to it), so pick up new files here.
        subtitleDownloadObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("FileDownloaded"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.syncSubtitleDownloads() }
        }
    }

    /// Count of items the user hasn't opened yet — drives the header badge
    /// and the "Unread" filter chip.
    var unreadCount: Int {
        items.lazy.filter { !$0.isRead }.count
    }

    /// Marks a single item as read (called when the user opens it). No-op,
    /// and no `save()`, if it's already read — avoids redundant writes.
    func markRead(_ item: InboxItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }), !items[index].isRead else { return }
        items[index].isRead = true
        save()
    }

    func markAllRead() {
        var didChange = false
        for index in items.indices where !items[index].isRead {
            items[index].isRead = true
            didChange = true
        }
        if didChange { save() }
    }

    /// Flips read state either direction — used by the leading swipe
    /// action so a user can also mark something back as unread as a
    /// reminder to revisit it later.
    func toggleRead(_ item: InboxItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].isRead.toggle()
        save()
    }

    // MARK: Adding items

    /// Call this whenever a corrected lyrics file is exported so it shows up here.
    func addExportedLRC(fileURL: URL, songTitle: String) {
        let item = InboxItem(
            kind: .exportedLRC,
            title: songTitle.isEmpty ? "Exported LRC" : songTitle,
            subtitle: fileURL.lastPathComponent,
            filePath: fileURL.path
        )
        insert(item)
    }

    /// Batch-adds RSS articles (already built by `RSSFeedEngine`). Keeps the
    /// list date-sorted and caps stored RSS items so UserDefaults stays small.
    func addRSSItems(_ newItems: [InboxItem]) {
        guard !newItems.isEmpty else { return }
        items.append(contentsOf: newItems)
        items.sort { $0.date > $1.date }
        var kept = 0
        items = items.filter { item in
            guard item.kind == .rss else { return true }
            kept += 1
            if kept <= 300 { return true }
            RSSArticleStore.delete(id: item.id)
            return false
        }
        save()
    }

    /// Removes every RSS article that came from a feed (and its cached bodies).
    /// Older items saved before `feedID` existed are matched by subtitle.
    func removeRSSItems(feedID: UUID, feedTitle: String) {
        let doomed = items.filter { item in
            guard item.kind == .rss else { return false }
            if let id = item.feedID { return id == feedID }
            return !feedTitle.isEmpty
                && (item.subtitle == feedTitle || item.subtitle.hasPrefix(feedTitle + " · "))
        }
        guard !doomed.isEmpty else { return }
        doomed.forEach { RSSArticleStore.delete(id: $0.id) }
        let ids = Set(doomed.map(\.id))
        items.removeAll { ids.contains($0.id) }
        save()
    }

    /// Keeps saved articles in step with a renamed feed. Their subtitle starts with the
    /// feed's title; older items without a `feedID` are matched by that prefix and
    /// get the id attached so they keep resolving to the feed.
    func renameRSSItems(feedID: UUID, from oldTitle: String, to newTitle: String) {
        var changed = false
        for i in items.indices where items[i].kind == .rss {
            let sub = items[i].subtitle
            let prefixed = !oldTitle.isEmpty && sub.hasPrefix(oldTitle + " · ")
            let belongs = items[i].feedID.map { $0 == feedID }
                ?? (!oldTitle.isEmpty && (sub == oldTitle || prefixed))
            guard belongs else { continue }
            if items[i].feedID == nil { items[i].feedID = feedID }
            if sub == oldTitle {
                items[i].subtitle = newTitle
            } else if prefixed {
                items[i].subtitle = newTitle + String(sub.dropFirst(oldTitle.count))
            }
            changed = true
        }
        if changed { save() }
    }

    /// General-purpose internal notification (background task result, small heads-up, etc.)
    func addNotification(title: String, message: String) {
        insert(InboxItem(kind: .notification, title: title, subtitle: message))
    }

    /// Feature announcements / what's-new entries — the place to log future updates.
    func addUpdate(title: String, message: String) {
        insert(InboxItem(kind: .update, title: title, subtitle: message))
    }

    /// A weapon-meta change — recommended loadout swapped, or new loadout
    /// data appeared for a weapon that didn't have any — as detected by
    /// `LoadoutChangeMonitor`. Kept distinct from `addUpdate` since this is
    /// content the game's meta produced, not something about the app itself.
    func addMetaAlert(title: String, message: String) {
        insert(InboxItem(kind: .metaAlert, title: title, subtitle: message))
    }

    /// Copies a file picked from the system Files app into the app's own
    /// documents folder (so it's still there after the picker's security
    /// scope ends), then logs it as an inbox item.
    func addImportedFile(from sourceURL: URL) {
        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer { if didAccess { sourceURL.stopAccessingSecurityScopedResource() } }

        let fileManager = FileManager.default
        guard let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            addNotification(title: "Import failed", message: "Couldn't access app storage.")
            return
        }

        let importsFolder = documentsURL.appendingPathComponent("Imported", isDirectory: true)
        do {
            try fileManager.createDirectory(at: importsFolder, withIntermediateDirectories: true)

            // Avoid clobbering a file with the same name.
            var destinationURL = importsFolder.appendingPathComponent(sourceURL.lastPathComponent)
            if fileManager.fileExists(atPath: destinationURL.path) {
                let base = destinationURL.deletingPathExtension().lastPathComponent
                let ext = destinationURL.pathExtension
                let unique = "\(base)-\(Int(Date().timeIntervalSince1970))"
                destinationURL = importsFolder
                    .appendingPathComponent(unique)
                    .appendingPathExtension(ext)
            }

            try fileManager.copyItem(at: sourceURL, to: destinationURL)

            let item = InboxItem(
                kind: .importedFile,
                title: sourceURL.lastPathComponent,
                subtitle: "",
                filePath: destinationURL.path
            )
            insert(item)
        } catch {
            addNotification(title: "Import failed", message: error.localizedDescription)
        }
    }

    /// Copies an image saved from Reverse Image Search results into the
    /// app's own documents folder (so it has a stable, shareable/QuickLook-
    /// able file, independent of whether it was also written to Photos),
    /// then logs it as an inbox item.
    func addSavedReverseImage(_ image: UIImage, title: String, subtitle: String) {
        let fileManager = FileManager.default
        guard let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            addNotification(title: "Save failed", message: "Couldn't access app storage.")
            return
        }

        let savedImagesFolder = documentsURL.appendingPathComponent("SavedReverseImages", isDirectory: true)
        do {
            try fileManager.createDirectory(at: savedImagesFolder, withIntermediateDirectories: true)

            guard let jpegData = image.jpegData(compressionQuality: 0.9) else {
                addNotification(title: "Save failed", message: "Couldn't encode image.")
                return
            }

            let destinationURL = savedImagesFolder
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("jpg")
            try jpegData.write(to: destinationURL)

            let item = InboxItem(
                kind: .savedReverseImage,
                title: title.isEmpty ? "Saved Image" : title,
                subtitle: subtitle,
                filePath: destinationURL.path
            )
            insert(item)
        } catch {
            addNotification(title: "Save failed", message: error.localizedDescription)
        }
    }

    /// Saves an in-app-rendered "screenshot" of a chosen weapon loadout —
    /// built with SwiftUI's `ImageRenderer` from just the loadout card, not
    /// a full device screenshot — so the exact attachment build is captured
    /// even if the underlying meta data changes later, and can be revisited
    /// or shared straight from the Inbox.
    func addLoadoutSnapshot(_ image: UIImage, weaponName: String, subtitle: String) {
        let fileManager = FileManager.default
        guard let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            addNotification(title: "Save failed", message: "Couldn't access app storage.")
            return
        }

        let snapshotsFolder = documentsURL.appendingPathComponent("LoadoutSnapshots", isDirectory: true)
        do {
            try fileManager.createDirectory(at: snapshotsFolder, withIntermediateDirectories: true)

            guard let jpegData = image.jpegData(compressionQuality: 0.92) else {
                addNotification(title: "Save failed", message: "Couldn't encode loadout image.")
                return
            }

            let destinationURL = snapshotsFolder
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("jpg")
            try jpegData.write(to: destinationURL)

            let item = InboxItem(
                kind: .loadoutSnapshot,
                title: weaponName.isEmpty ? "Loadout" : weaponName,
                subtitle: subtitle,
                filePath: destinationURL.path
            )
            insert(item)
        } catch {
            addNotification(title: "Save failed", message: error.localizedDescription)
        }
    }

    /// Logs a completed download. Called live as each `.blobStoreDidAddFile`
    /// notification arrives, and again (harmlessly) by `syncDownloadedFiles()`
    /// for anything that landed in the Downloads folder before this store was
    /// around to hear about it. The file already lives in `BlobStore`'s own
    /// Downloads directory — same ownership model as `.exportedLRC` — so
    /// this just references it, no copy is made.
    func addDownload(fileURL: URL) {
        let key = Self.key(fileURL.path)
        // An explicit "file was added" event — show it again even if an earlier
        // clear dismissed a file at this same path.
        undismiss(key)
        guard !items.contains(where: { $0.filePath.map(Self.key) == key }) else { return }
        let item = InboxItem(
            kind: .download,
            title: fileURL.lastPathComponent,
            subtitle: "",
            filePath: fileURL.path
        )
        insert(item)
    }

    /// Logs a subtitle file already written to disk by `SubDLFileBridge`
    /// (Documents/Subtitles). The bridge owns the write; this just references
    /// the resulting file, same ownership model as `.download`.
    func addSavedSubtitle(fileURL: URL, mediaName: String) {
        let item = InboxItem(
            kind: .savedSubtitle,
            title: mediaName.isEmpty ? fileURL.lastPathComponent : mediaName,
            subtitle: fileURL.lastPathComponent,
            filePath: fileURL.path
        )
        insert(item)
    }

    /// Scans `Documents/Subdl/` (one subfolder per movie/show, written by
    /// `SubtitleDownloadBridge`/`SubDLFileBridge.subdlFolder(named:)`) and adds
    /// an inbox entry for any subtitle file there that isn't already tracked.
    /// Safe to call repeatedly — existing entries (matched by file path) are
    /// skipped. The movie folder's name becomes the row title.
    func syncSubtitleDownloads() {
        let fileManager = FileManager.default
        guard let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else { return }

        let subdlRoot = documentsURL.appendingPathComponent("Subdl", isDirectory: true)
        guard let movieFolders = try? fileManager.contentsOfDirectory(
            at: subdlRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }

        let existingPaths = Set(items.compactMap { $0.filePath }.map(Self.key)).union(dismissedPaths)
        var newItems: [InboxItem] = []

        for movieFolder in movieFolders {
            guard let files = try? fileManager.contentsOfDirectory(
                at: movieFolder,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for fileURL in files {
                guard !existingPaths.contains(Self.key(fileURL.path)) else { continue }
                let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? Date()

                newItems.append(
                    InboxItem(
                        kind: .savedSubtitle,
                        title: movieFolder.lastPathComponent,
                        subtitle: fileURL.lastPathComponent,
                        date: modDate,
                        filePath: fileURL.path
                    )
                )
            }
        }

        guard !newItems.isEmpty else { return }
        items.append(contentsOf: newItems)
        items.sort { $0.date > $1.date }
        save()
    }

    /// Scans `BlobStore`'s Downloads directory and adds an inbox entry for
    /// any completed download that isn't already tracked. Safe to call
    /// repeatedly — existing entries (matched by file path) are skipped.
    func syncDownloadedFiles() {
        let existingPaths = Set(items.compactMap { $0.filePath }.map(Self.key)).union(dismissedPaths)
        var newItems: [InboxItem] = []

        for fileURL in BlobStore.shared.listFiles() {
            guard !existingPaths.contains(Self.key(fileURL.path)) else { continue }

            let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? Date()

            newItems.append(
                InboxItem(
                    kind: .download,
                    title: fileURL.lastPathComponent,
                    subtitle: "",
                    date: modDate,
                    filePath: fileURL.path
                )
            )
        }

        guard !newItems.isEmpty else { return }
        items.append(contentsOf: newItems)
        items.sort { $0.date > $1.date }
        save()
    }

    /// Scans `Documents/LyricsExports` on disk and adds an inbox entry for
    /// any file there that isn't already tracked. Safe to call repeatedly —
    /// existing entries (matched by file path) are skipped.
    func syncExportedLRCFiles() {
        guard let folder = lyricsExportsFolder() else { return }

        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: folder.path) else { return }

        guard let contents = try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let existingPaths = Set(items.compactMap { $0.filePath }.map(Self.key)).union(dismissedPaths)
        var newItems: [InboxItem] = []

        for fileURL in contents {
            guard !existingPaths.contains(Self.key(fileURL.path)) else { continue }

            let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? Date()

            newItems.append(
                InboxItem(
                    kind: .exportedLRC,
                    title: fileURL.lastPathComponent,
                    subtitle: "",
                    date: modDate,
                    filePath: fileURL.path
                )
            )
        }

        guard !newItems.isEmpty else { return }

        items.append(contentsOf: newItems)
        items.sort { $0.date > $1.date }
        save()
    }

    private func lyricsExportsFolder() -> URL? {
        guard let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        return documentsURL.appendingPathComponent("LyricsExports", isDirectory: true)
    }

    /// Removing an item was only ever dropping it from `items` (and, by extension,
    /// the persisted list) — the file it points to, sitting in one of this store's
    /// own folders (`LyricsExports`, `Imported`, `SavedReverseImages`), was left
    /// behind on disk forever. This now deletes that file too, since every kind
    /// that carries a `filePath` owns a private *copy* the app made for itself
    /// (see `addExportedLRC`/`addImportedFile`/`addSavedReverseImage` above) —
    /// never the user's original external file — so removing it here is safe.
    func remove(_ item: InboxItem) {
        let key = item.filePath.map(Self.key)
        let stillReferenced = key != nil && items.contains { $0.id != item.id && $0.filePath.map(Self.key) == key }
        if !stillReferenced { deleteUnderlyingFile(for: item) }
        if item.kind == .rss { RSSArticleStore.delete(id: item.id) }
        items.removeAll { $0.id == item.id }
        save()
    }

    /// "Clear Inbox" removes every row except RSS articles. File-backed rows
    /// (downloads, imports, LRC exports, subtitles, images) are only removed
    /// from the list: their paths go into `dismissedPaths` so the folder-scan
    /// syncs don't re-add them, and no file is ever touched on disk.
    func clearAll() {
        let doomed = items.filter { $0.kind != .rss }
        for item in doomed {
            if let path = item.filePath { dismissedPaths.insert(Self.key(path)) }
        }
        items.removeAll { $0.kind != .rss }
        saveDismissed()
        save()
    }

    private func undismiss(_ key: String) {
        guard dismissedPaths.remove(key) != nil else { return }
        saveDismissed()
    }

    private func saveDismissed() {
        UserDefaults.standard.set(Array(dismissedPaths), forKey: dismissedKey)
    }

    /// Loads the dismissed set, dropping entries whose file no longer exists
    /// (nothing left to re-add, so no reason to keep remembering them).
    private func loadDismissed() {
        let saved = UserDefaults.standard.stringArray(forKey: dismissedKey) ?? []
        let alive = saved.map(Self.key).filter(Self.existsOnDisk)
        dismissedPaths = Set(alive)
        if dismissedPaths != Set(saved) { saveDismissed() }
    }

    /// Best-effort: a `notification`/`update` item has no `filePath` at all, and a
    /// file that's already missing (e.g. deleted out-of-band) is not an error either
    /// way — either way there's nothing left to clear up.
    private func deleteUnderlyingFile(for item: InboxItem) {
        guard let url = item.fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func insert(_ item: InboxItem) {
        if let path = item.filePath { undismiss(Self.key(path)) }
        items.insert(item, at: 0)
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    private func load() {
        guard
            let data = UserDefaults.standard.data(forKey: storageKey),
            let decoded = try? JSONDecoder().decode([InboxItem].self, from: data)
        else { return }
        items = dedupedByPath(migratingDuplicateFileNames(rebasingPaths(decoded)))
    }

    /// Rows saved under an earlier app container (Xcode reinstall) point at a folder that no
    /// longer exists. Re-point them at the current container so they open and de-duplicate.
    private func rebasingPaths(_ items: [InboxItem]) -> [InboxItem] {
        var changed = false
        let fixed = items.map { item -> InboxItem in
            guard let path = item.filePath else { return item }
            let rebased = Self.rebase(path)
            guard rebased != path else { return item }
            var copy = item
            copy.filePath = rebased
            changed = true
            return copy
        }
        if changed, let data = try? JSONEncoder().encode(fixed) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
        return fixed
    }

    /// Collapses rows that point at the same file (already-saved duplicates).
    /// Only drops the extra rows — never deletes the file itself.
    private func dedupedByPath(_ items: [InboxItem]) -> [InboxItem] {
        var seen = Set<String>()
        let out = items.filter { item in
            guard let path = item.filePath else { return true }
            return seen.insert(Self.key(path)).inserted
        }
        if out.count != items.count, let data = try? JSONEncoder().encode(out) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
        return out
    }

    /// One-time cleanup for items saved before file-based items (imported
    /// files, downloads, synced LRC exports) stopped splitting their name
    /// across two duplicate-looking lines — e.g. title "RS Infinity-5.5" /
    /// subtitle "RS Infinity-5.5.ipa". New items are already created
    /// correctly (see `addImportedFile`/`addDownload`/`sync...` above);
    /// this just repairs anything already sitting in UserDefaults from
    /// before that change, so old entries match on next launch without
    /// the user having to re-import or re-download anything.
    private func migratingDuplicateFileNames(_ items: [InboxItem]) -> [InboxItem] {
        var didChange = false
        let fixed = items.map { item -> InboxItem in
            guard !item.subtitle.isEmpty,
                  item.subtitle == "\(item.title).\(URL(fileURLWithPath: item.subtitle).pathExtension)"
            else { return item }
            var fixedItem = item
            fixedItem.title = item.subtitle
            fixedItem.subtitle = ""
            didChange = true
            return fixedItem
        }
        if didChange {
            // Persist the repaired titles immediately so this migration
            // only ever needs to run once per item.
            if let data = try? JSONEncoder().encode(fixed) {
                UserDefaults.standard.set(data, forKey: storageKey)
            }
        }
        return fixed
    }
}

// MARK: - Thumbnail image cache

/// Tiny in-memory cache so re-scrolling the list doesn't re-decode the same
/// JPEGs from disk over and over. Keyed by file path.
actor ThumbnailCache {
    static let shared = ThumbnailCache()

    private var cache: [String: UIImage] = [:]

    func image(for path: String) -> UIImage? {
        cache[path]
    }

    func load(for url: URL) -> UIImage? {
        if let cached = cache[url.path] {
            return cached
        }
        guard
            let data = try? Data(contentsOf: url),
            let image = UIImage(data: data)
        else { return nil }

        // Downsample-ish: cap the decoded size so large photos don't bloat memory.
        let thumb = image.preparingThumbnail(of: CGSize(width: 240, height: 240)) ?? image
        cache[url.path] = thumb
        return thumb
    }
}

/// Loads and displays a thumbnail for an on-disk image, with a graceful
/// placeholder while decoding and on failure.
private struct FileThumbnail: View {
    let url: URL
    var size: CGFloat = 44
    var cornerRadius: CGFloat = 12

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if failed {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.white.opacity(0.06))
                Image(systemName: "photo")
                    .font(.system(size: size * 0.35))
                    .foregroundColor(.gray.opacity(0.6))
            } else {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.white.opacity(0.06))
                ProgressView()
                    .scaleEffect(0.7)
                    .tint(.gray)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .task(id: url) {
            image = nil
            failed = false
            if let cached = await ThumbnailCache.shared.image(for: url.path) {
                image = cached
                return
            }
            let loaded = await Task.detached(priority: .userInitiated) {
                await ThumbnailCache.shared.load(for: url)
            }.value
            if let loaded {
                image = loaded
            } else {
                failed = true
            }
        }
    }
}

// MARK: - Full-screen image viewer

/// A pinch-to-zoom, swipe-to-dismiss image viewer used for image-based inbox
/// items instead of routing them through the generic QuickLook sheet.
private struct ImageViewerSheet: View {
    let url: URL
    let title: String
    var onShare: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var dragToDismiss: CGFloat = 0

    var body: some View {
        ZStack {
            Color.black
                .opacity(1 - min(abs(dragToDismiss) / CGFloat(400), CGFloat(0.6)))
                .ignoresSafeArea()

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(x: offset.width, y: offset.height + dragToDismiss)
                    .gesture(magnifyGesture)
                    .gesture(scale > 1 ? panGesture : nil)
                    .gesture(scale == 1 ? dismissGesture : nil)
                    .onTapGesture(count: 2) { toggleZoom() }
            } else {
                ProgressView().tint(.white)
            }

            VStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(10)
                            .background(Circle().fill(Color.white.opacity(0.15)))
                    }
                    Spacer()
                    Button {
                        onShare(url)
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(10)
                            .background(Circle().fill(Color.white.opacity(0.15)))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                Spacer()
                if !title.isEmpty {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                        .padding(.bottom, 20)
                }
            }
            .opacity(1 - min(abs(dragToDismiss) / CGFloat(200), CGFloat(1)))
        }
        .task {
            // Load the full-resolution image (separate from the small row
            // thumbnail cache) so pinch-to-zoom has real detail to show.
            image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return UIImage(data: data)
            }.value
        }
    }

    private func toggleZoom() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            if scale > 1 {
                scale = 1
                lastScale = 1
                offset = .zero
                lastOffset = .zero
            } else {
                scale = 2.5
                lastScale = 2.5
            }
        }
    }

    private var magnifyGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(max(lastScale * value, 1), 5)
            }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1 {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        scale = 1
                        offset = .zero
                        lastOffset = .zero
                    }
                }
            }
    }

    private var panGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                offset = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
            }
            .onEnded { _ in lastOffset = offset }
    }

    private var dismissGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                dragToDismiss = value.translation.height
            }
            .onEnded { value in
                if abs(value.translation.height) > 120 {
                    dismiss()
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        dragToDismiss = 0
                    }
                }
            }
    }
}

// MARK: - Video playback (VLCKit)
//
// VLCPlayerViewController (UIKit) lives in VLCPlayerViewController.swift.
// It isn't a SwiftUI View, so it's wrapped here via UIViewControllerRepresentable
// for use in `.fullScreenCover(item: $videoPlayerItem)` below — nothing else
// in this file needs to know VLCKit exists.

private struct VLCPlayerRepresentable: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> VLCPlayerViewController {
        VLCPlayerViewController(url: url)
    }

    func updateUIViewController(_ uiViewController: VLCPlayerViewController, context: Context) {
        // Nothing to update — the player owns its own state once presented.
    }
}

/// Replaces the old plain `Alert` with a themed bottom-sheet card so
/// notification/update items feel like part of the app instead of a system
/// dialog.
private struct InboxDetailSheet: View {
    let item: InboxItem
    var onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Capsule()
                .fill(Color.white.opacity(0.2))
                .frame(width: 36, height: 4)
                .padding(.top, 10)

            ZStack {
                Circle()
                    .fill(item.accentColor.opacity(0.15))
                    .frame(width: 56, height: 56)
                Image(systemName: item.systemImage)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(item.accentColor)
            }

            VStack(spacing: 6) {
                Text(item.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                Text(item.subtitle)
                    .font(.system(size: 14))
                    .foregroundColor(.gray)
                    .multilineTextAlignment(.center)
                Text(fullDate(item.date))
                    .font(.system(size: 11))
                    .foregroundColor(.gray.opacity(0.6))
                    .padding(.top, 4)
            }
            .padding(.horizontal, 24)

            Button {
                onDismiss()
            } label: {
                Text("Done")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.white))
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
            .padding(.top, 6)
        }
        .background(Color(white: 0.08).ignoresSafeArea())
        .presentationDetents([.height(320)])
        .presentationDragIndicator(.hidden)
    }

    private func fullDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

// MARK: - View

struct InboxView: View {
    @StateObject private var store = InboxStore.shared
    @StateObject private var settingsStore = AppSettingsStore.shared
    /// Extra bottom scroll space reserved below the last row so items
    /// don't end up permanently hidden behind the floating tab bar —
    /// same pattern as GameHubView/WarzoneResurgenceMetaView's
    /// `bottomInset`. Defaults to a sensible fallback (tab bar height +
    /// breathing room) so this still looks right even if a caller
    /// doesn't pass a value.
    var bottomInset: CGFloat = 100
    @State private var previewURL: URL?
    @State private var imageViewerItem: InboxItem?
    @State private var videoPlayerItem: InboxItem?
    @State private var shareURL: URL?
    @State private var showShareSheet = false
    @State private var detailItem: InboxItem?
    @State private var readerItem: InboxItem?
    @State private var showRSSSheet = false
    @ObservedObject private var rss = RSSFeedEngine.shared
    /// Header icons follow the Accent Theme picked in Settings (AccentTheme.swift).
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showClearAllAlert = false
    @State private var showFileImporter = false
    @State private var selectedFilter: InboxItemKind?
    /// Only meaningful while `selectedFilter == .rss`; nil = all feeds.
    @State private var selectedFeedID: UUID?
    /// RSS scope only: show just GitHub `.atom` feeds (releases, commits, tags…).
    @State private var githubOnly = false
    @State private var unreadOnly = false
    @State private var searchText = ""
    @State private var isSearching = false
    @FocusState private var searchFieldFocused: Bool
    @Namespace private var filterNamespace
    /// Row display prefs, toggled from the "•••" menu. Persisted so the
    /// choice survives relaunches, same as other lightweight display
    /// settings in the app.
    @AppStorage("InboxView.hideCellsBackground") private var hideCellsBackground = false
    @AppStorage("InboxView.hideSourceLabels") private var hideSourceLabels = false
    /// Tints the file-name (title) and date text with the same gray used
    /// for row subtitles, instead of their default white/light-gray, so
    /// they stay legible when the user's custom background image is
    /// white/light (the default white title text can wash out).
    @AppStorage("InboxView.tintBackgroundLikeSubtitles") private var tintBackgroundLikeSubtitles = false

    private var filteredItems: [InboxItem] {
        store.items.filter { item in
            // RSS articles never mix into the regular inbox: "All" is
            // everything *but* RSS, and the RSS chip opens the feed list.
            let matchesFilter: Bool
            if let selectedFilter {
                matchesFilter = item.kind == selectedFilter
                    && (selectedFilter != .rss || matchesRSSScope(item))
            } else {
                matchesFilter = item.kind != .rss
            }
            let matchesUnread = !unreadOnly || !item.isRead
            let matchesSearch = searchText.isEmpty
                || item.title.localizedCaseInsensitiveContains(searchText)
                || item.subtitle.localizedCaseInsensitiveContains(searchText)
            return matchesFilter && matchesUnread && matchesSearch
        }
    }

    /// Items grouped into "Today", "Yesterday", and older day buckets, in
    /// descending chronological order.
    private var groupedItems: [(label: String, items: [InboxItem])] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: filteredItems) { item -> String in
            if calendar.isDateInToday(item.date) { return "Today" }
            if calendar.isDateInYesterday(item.date) { return "Yesterday" }
            let formatter = DateFormatter()
            formatter.dateFormat = "MMMM d"
            return formatter.string(from: item.date)
        }
        // Preserve chronological order of buckets based on first item's date.
        let order = ["Today", "Yesterday"]
        let orderedKeys = groups.keys.sorted { lhs, rhs in
            let lhsIndex = order.firstIndex(of: lhs)
            let rhsIndex = order.firstIndex(of: rhs)
            if let lhsIndex, let rhsIndex { return lhsIndex < rhsIndex }
            if lhsIndex != nil { return true }
            if rhsIndex != nil { return false }
            let lhsDate = groups[lhs]?.first?.date ?? .distantPast
            let rhsDate = groups[rhs]?.first?.date ?? .distantPast
            return lhsDate > rhsDate
        }
        return orderedKeys.map { ($0, groups[$0] ?? []) }
    }

    /// Resolves the feed an RSS item belongs to. Items saved before `feedID`
    /// existed fall back to their subtitle, which always starts with the
    /// feed's title (see `RSSFeedEngine.makeItem`).
    private func feedID(for item: InboxItem) -> UUID? {
        if let id = item.feedID { return id }
        return rss.feeds.first {
            !$0.title.isEmpty && (item.subtitle == $0.title || item.subtitle.hasPrefix($0.title + " · "))
        }?.id
    }

    /// A feed counts as "GitHub" when it's a github.com URL ending in `.atom`
    /// (e.g. /owner/repo/releases.atom, /commits/main.atom, /tags.atom).
    private func isGitHubAtom(_ feed: RSSFeed) -> Bool {
        guard let host = feed.url.host?.lowercased(),
              host == "github.com" || host.hasSuffix(".github.com") else { return false }
        return feed.url.path.lowercased().hasSuffix(".atom")
    }

    private var githubFeedIDs: Set<UUID> {
        Set(rss.feeds.filter(isGitHubAtom).map(\.id))
    }

    private func isGitHubItem(_ item: InboxItem) -> Bool {
        guard item.kind == .rss else { return false }
        if let id = feedID(for: item) { return githubFeedIDs.contains(id) }
        // Feed no longer resolvable: fall back to the article link itself.
        return item.linkURL?.host?.lowercased().hasSuffix("github.com") == true
    }

    private var githubCount: Int {
        store.items.filter(isGitHubItem).count
    }

    /// GitHub and regular RSS are two separate worlds: "All Feeds" and the
    /// per-feed chips only ever show non-GitHub articles, while the GitHub
    /// chip (and its repo chips) only ever shows GitHub ones.
    private func matchesRSSScope(_ item: InboxItem) -> Bool {
        guard githubOnly == isGitHubItem(item) else { return false }
        return selectedFeedID == nil || feedID(for: item) == selectedFeedID
    }

    /// Article count for a regular feed, or (id == nil) for all non-GitHub feeds.
    private func rssCount(for id: UUID?) -> Int {
        store.items.filter {
            guard $0.kind == .rss else { return false }
            if let id { return feedID(for: $0) == id }
            return !isGitHubItem($0)
        }.count
    }

    /// Feeds shown in the regular feed row (GitHub atoms live under their own chip).
    private var regularFeeds: [RSSFeed] { rss.feeds.filter { !isGitHubAtom($0) } }
    private var githubFeeds: [RSSFeed] { rss.feeds.filter(isGitHubAtom) }

    /// Unread count for whatever scope is on screen (regular inbox vs RSS).
    private var scopeUnreadCount: Int {
        store.items.lazy.filter { item in
            guard !item.isRead else { return false }
            if selectedFilter == nil { return item.kind != .rss }
            return item.kind == selectedFilter && (selectedFilter != .rss || matchesRSSScope(item))
        }.count
    }

    private var presentKinds: [InboxItemKind] {
        InboxItemKind.allCases.filter { kind in store.items.contains { $0.kind == kind } }
    }

    var body: some View {
        Group {
            if store.items.isEmpty {
                emptyState
            } else {
                VStack(spacing: 0) {
                    header
                    if isSearching {
                        searchBar
                            .padding(.horizontal, 16)
                            .padding(.bottom, 10)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if presentKinds.count > 1 || store.unreadCount > 0 || presentKinds.contains(.rss) {
                        filterBar
                    }
                    if selectedFilter == .rss {
                        scopeBar
                    }
                    if filteredItems.isEmpty {
                        noResultsState
                    } else {
                        list
                    }
                }
            }
        }
        // Force this Group to actually claim the full screen height before
        // backgrounding it. Without this, the Group only sizes itself to
        // its content (header + list), so its `.background()` — even
        // though AppHeaderTheme.backgroundView() calls .ignoresSafeArea()
        // internally — only has that shorter frame to bleed from, leaving
        // the true device background (black) exposed below, under the
        // floating tab bar. GameHubView avoids this because it wraps its
        // content in a GeometryReader, which always reports the full
        // available height.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppHeaderTheme.backgroundView(image: settingsStore.backgroundImage))
        .ignoresSafeArea(edges: .bottom)
        .sheet(isPresented: $showShareSheet) {
            if let url = shareURL {
                ShareSheet(items: [url])
            }
        }
        .sheet(item: $imageViewerItem) { item in
            if let url = item.fileURL {
                ImageViewerSheet(url: url, title: item.title) { shareURL in
                    self.shareURL = shareURL
                    imageViewerItem = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showShareSheet = true
                    }
                }
                .presentationBackground(.black)
            }
        }
        .fullScreenCover(item: $videoPlayerItem) { item in
            if let url = item.fileURL {
                VLCPlayerRepresentable(url: url)
                    .ignoresSafeArea()
            }
        }
        .sheet(item: $detailItem) { item in
            InboxDetailSheet(item: item) { detailItem = nil }
        }
        .sheet(isPresented: $showRSSSheet) {
            RSSFeedsSheet()
        }
        .sheet(item: $readerItem) { item in
            RSSFeedReaderView(item: item)
        }
        .alert("Clear Inbox?", isPresented: $showClearAllAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All", role: .destructive) {
                withAnimation(.easeInOut) { store.clearAll() }
            }
        } message: {
            Text("This removes everything from the inbox except RSS articles. Downloaded files stay on disk.")
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleFileImport(result)
        }
        .quickLookPreview($previewURL)
        .onAppear {
            store.syncExportedLRCFiles()
        }
        .task {
            if !rss.feeds.isEmpty { await RSSNotifier.requestAuthorizationIfNeeded() }
            RSSBackgroundRefresh.schedule()
            await rss.refreshIfDue()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await rss.refreshIfDue() } }
            if phase == .background { RSSBackgroundRefresh.schedule() }
        }
        // A deleted feed / emptied RSS scope shouldn't leave the view stuck on it.
        .onChange(of: rss.feeds) { _, feeds in
            if let id = selectedFeedID, !feeds.contains(where: { $0.id == id }) { selectedFeedID = nil }
            if githubOnly, !feeds.contains(where: isGitHubAtom) { githubOnly = false }
        }
        .onChange(of: store.items) { _, items in
            if selectedFilter == .rss, !items.contains(where: { $0.kind == .rss }) {
                selectedFilter = nil
                selectedFeedID = nil
                githubOnly = false
            }
        }
        .animation(.easeInOut(duration: 0.2), value: selectedFilter)
        .animation(.easeInOut(duration: 0.2), value: selectedFeedID)
        .animation(.easeInOut(duration: 0.2), value: githubOnly)
        .animation(.easeInOut(duration: 0.2), value: unreadOnly)
        .animation(.easeInOut(duration: 0.2), value: isSearching)
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            for url in urls {
                store.addImportedFile(from: url)
            }
        case .failure(let error):
            store.addNotification(title: "Import failed", message: error.localizedDescription)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            AppHeaderTheme.eyebrowText(store.unreadCount > 0 ? "\(store.unreadCount) UNREAD" : "ALL CAUGHT UP")

            HStack(spacing: 10) {
                Text("Inbox")
                    .font(AppHeaderTheme.largeTitleFont)
                    .foregroundColor(.white)

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isSearching.toggle()
                        if !isSearching { searchText = "" }
                    }
                    searchFieldFocused = isSearching
                } label: {
                    Image(systemName: isSearching ? "xmark" : "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(isSearching ? .white : accentManager.current.accent)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(isSearching ? 0.12 : 0.06)))
                }
                Button {
                    showRSSSheet = true
                } label: {
                    Group {
                        if rss.isRefreshing {
                            ProgressView().scaleEffect(0.7).tint(accentManager.current.accent)
                        } else {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 15, weight: .medium))
                        }
                    }
                    .foregroundColor(accentManager.current.accent)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(0.06)))
                }
                Button {
                    showFileImporter = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(accentManager.current.accent)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(0.06)))
                }
                Menu {
                    if store.unreadCount > 0 {
                        Button {
                            withAnimation(.easeInOut) { store.markAllRead() }
                        } label: {
                            Label("Mark All as Read", systemImage: "checkmark.circle")
                        }
                    }
                    Divider()
                    Toggle(isOn: $hideCellsBackground) {
                        Label("Hide Cell Backgrounds", systemImage: "square.dashed")
                    }
                    Toggle(isOn: $hideSourceLabels) {
                        Label("Hide Source Labels", systemImage: "tag.slash")
                    }
                    if settingsStore.backgroundImage != nil {
                        Toggle(isOn: $tintBackgroundLikeSubtitles) {
                            Label("Tint File Name & Date Like Subtitles", systemImage: "paintbrush.pointed")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        showClearAllAlert = true
                    } label: {
                        Label("Clear Inbox", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.gray)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(0.06)))
                }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: store.unreadCount)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    // MARK: Search

    /// Deliberately not `.searchable()` — that modifier only produces a
    /// working field when there's a `NavigationStack`/`NavigationView`
    /// ancestor. This view has no navigation chrome of its own (it's
    /// typically hosted straight into a UIKit nav controller via
    /// `UIHostingController`), so a self-contained field is what actually
    /// works regardless of how it's embedded.
    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.gray)
            TextField("", text: $searchText, prompt: Text("Search inbox").foregroundColor(.gray))
                .font(.system(size: 15))
                .foregroundColor(.white)
                .focused($searchFieldFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundColor(.gray.opacity(0.7))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
        .onAppear { searchFieldFocused = true }
    }

    // MARK: Filter bar

    /// One quiet row: kind chips scroll on the left, the Unread toggle stays pinned on the right.
    private var filterBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    filterChip(label: "All", kind: nil, count: store.items.filter { $0.kind != .rss }.count)
                    ForEach(presentKinds, id: \.self) { kind in
                        filterChip(
                            label: label(for: kind),
                            kind: kind,
                            count: store.items.filter { $0.kind == kind }.count
                        )
                    }
                }
                .padding(.leading, 16)
                .padding(.vertical, 4)
            }
            .fadedHorizontalEdges()

            if scopeUnreadCount > 0 || unreadOnly {
                unreadToggle
                    .padding(.trailing, 16)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .padding(.bottom, 2)
    }

    /// Standalone toggle (not part of the kind group) so it combines with any kind,
    /// e.g. "Unread" + "Lyrics". Shows the unread count for the scope on screen.
    private var unreadToggle: some View {
        let accent = accentManager.current.accent
        return Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { unreadOnly.toggle() }
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(unreadOnly ? onAccent : accent)
                    .frame(width: 6, height: 6)
                Text("\(scopeUnreadCount)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            .foregroundColor(unreadOnly ? onAccent : .white.opacity(0.8))
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Capsule().fill(unreadOnly ? accent : Color.white.opacity(0.07)))
        }
        .buttonStyle(InboxChipPressStyle())
        .accessibilityLabel("Unread only")
        .accessibilityValue("\(scopeUnreadCount)")
        .accessibilityAddTraits(unreadOnly ? .isSelected : [])
    }

    // MARK: Scope bar (RSS)

    /// Replaces the old second and third chip rows. One pill opens a menu with every
    /// feed (GitHub repos in a submenu), so RSS never adds more than a single line.
    private var scopeBar: some View {
        let accent = accentManager.current.accent
        return HStack(spacing: 10) {
            Menu {
                scopeMenuContent
            } label: {
                HStack(spacing: 6) {
                    if let feed = selectedRegularFeed {
                        FeedFaviconView(url: feed.url, size: 15, showsBackground: false)
                    } else {
                        Image(systemName: scopeIcon)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(accent)
                    }
                    Text(scopeTitle)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .frame(maxWidth: 240, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.white.opacity(0.45))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.07)))
                .contentShape(Capsule())
            }
            .accessibilityLabel("Feed")
            .accessibilityValue(scopeTitle)

            Spacer(minLength: 0)

            Text(scopeCount == 1 ? "1 article" : "\(scopeCount) articles")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.4))
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 6)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder private var scopeMenuContent: some View {
        scopeItem("All Feeds (\(rssCount(for: nil)))", icon: "list.bullet",
                  selected: !githubOnly && selectedFeedID == nil) {
            githubOnly = false; selectedFeedID = nil
        }

        if !githubFeeds.isEmpty {
            Menu {
                scopeItem("All Repos (\(githubCount))", icon: "list.bullet",
                          selected: githubOnly && selectedFeedID == nil) {
                    githubOnly = true; selectedFeedID = nil
                }
                ForEach(githubFeeds) { feed in
                    scopeItem("\(feedLabel(feed)) (\(rssCount(for: feed.id)))", icon: nil,
                              selected: githubOnly && selectedFeedID == feed.id) {
                        githubOnly = true; selectedFeedID = feed.id
                    }
                }
            } label: {
                Label("GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
            }
        }

        if !regularFeeds.isEmpty {
            Divider()
            ForEach(regularFeeds) { feed in
                scopeItem("\(feedLabel(feed)) (\(rssCount(for: feed.id)))", icon: nil,
                          selected: !githubOnly && selectedFeedID == feed.id) {
                    githubOnly = false; selectedFeedID = feed.id
                }
            }
        }
    }

    private func scopeItem(_ title: String, icon: String?, selected: Bool,
                           action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { action() }
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            if selected {
                Label(title, systemImage: "checkmark")
            } else if let icon {
                Label(title, systemImage: icon)
            } else {
                Text(title)
            }
        }
    }

    private func feedLabel(_ feed: RSSFeed) -> String {
        if !feed.title.isEmpty { return feed.title }
        return isGitHubAtom(feed) ? feed.url.path : (feed.url.host ?? "Feed")
    }

    private var scopeTitle: String {
        if githubOnly {
            guard let id = selectedFeedID, let feed = githubFeeds.first(where: { $0.id == id }) else { return "GitHub" }
            return "GitHub · " + feedLabel(feed)
        }
        guard let id = selectedFeedID, let feed = regularFeeds.first(where: { $0.id == id }) else { return "All Feeds" }
        return feedLabel(feed)
    }

    /// The single regular (non-GitHub) feed picked in the scope menu, if any.
    private var selectedRegularFeed: RSSFeed? {
        guard !githubOnly, let id = selectedFeedID else { return nil }
        return regularFeeds.first { $0.id == id }
    }

    private var scopeIcon: String {
        if githubOnly { return "chevron.left.forwardslash.chevron.right" }
        return selectedFeedID == nil ? "list.bullet" : "dot.radiowaves.left.and.right"
    }

    private var scopeCount: Int {
        store.items.filter { $0.kind == .rss && matchesRSSScope($0) }.count
    }

    private func label(for kind: InboxItemKind) -> String {
        switch kind {
        case .exportedLRC: return "Lyrics"
        case .notification: return "Alerts"
        case .update: return "Updates"
        case .importedFile: return "Files"
        case .savedReverseImage: return "Images"
        case .loadoutSnapshot: return "Loadouts"
        case .metaAlert: return "Meta"
        case .download: return "Downloads"
        case .savedSubtitle: return "Subtitles"
        case .rss: return "RSS"
        }
    }

    private func icon(for kind: InboxItemKind?) -> String {
        switch kind {
        case .none:                return "tray.full.fill"
        case .exportedLRC:         return "music.note.list"
        case .notification:        return "bell.fill"
        case .update:              return "sparkles"
        case .importedFile:        return "doc.fill"
        case .savedReverseImage:   return "photo.on.rectangle.angled"
        case .loadoutSnapshot:     return "scope"
        case .metaAlert:           return "arrow.triangle.2.circlepath"
        case .download:            return "arrow.down.circle.fill"
        case .savedSubtitle:       return "captions.bubble.fill"
        case .rss:                 return "dot.radiowaves.left.and.right"
        }
    }

    /// Text-only chip. Selected = flat accent fill (slides between chips); the count
    /// is shown only on the selected chip so the row stays calm.
    private func filterChip(label: String, kind: InboxItemKind?, count: Int) -> some View {
        let isSelected = selectedFilter == kind
        let accent = accentManager.current.accent
        return Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                selectedFilter = kind
                selectedFeedID = nil
                githubOnly = false
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            HStack(spacing: 5) {
                Text(label)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                if isSelected && count > 0 {
                    Text("\(count)")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .opacity(0.6)
                }
            }
            .foregroundColor(isSelected ? onAccent : .white.opacity(0.65))
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background {
                if isSelected {
                    Capsule()
                        .fill(accent)
                        .matchedGeometryEffect(id: "filterBG", in: filterNamespace)
                } else {
                    Capsule().fill(Color.white.opacity(0.07))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(InboxChipPressStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Chip styling

    /// Text/icon color that stays readable on top of the current accent
    /// (light accents like Gold/Graphite get dark text, the rest white).
    private var onAccent: Color {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(accentManager.current.accent).getRed(&r, green: &g, blue: &b, alpha: &a)
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance > 0.62 ? Color.black.opacity(0.85) : .white
    }

    // MARK: Empty States

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            ZStack {
                Circle()
                    .fill(AccentThemeManager.shared.current.accent.opacity(0.08))
                    .frame(width: 84, height: 84)
                Image(systemName: "tray")
                    .font(.system(size: 34, weight: .light))
                    .foregroundColor(.gray.opacity(0.6))
            }
            Text("No items yet")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
            Text("Exports, imports, saved images, and loadout snapshots will show up here.")
                .font(.system(size: 13))
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Button {
                showFileImporter = true
            } label: {
                Label("Import a File", systemImage: "square.and.arrow.down")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(Capsule().fill(Color.white))
            }
            .padding(.top, 8)
            Button {
                showRSSSheet = true
            } label: {
                Label("Add RSS Feed", systemImage: "dot.radiowaves.left.and.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
            }
            Spacer()
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleFileImport(result)
        }
    }

    private var noResultsState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(.gray.opacity(0.5))
            Text("No matching items")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.gray)
            Spacer()
        }
    }

    // MARK: List

    private var list: some View {
        List {
            ForEach(groupedItems, id: \.label) { group in
                // Plain row instead of a real Section header — a genuine
                // `Section`'s header becomes a pinned UITableView header,
                // which iOS backs with its own opaque material regardless
                // of `.scrollContentBackground(.hidden)`. That's the gray
                // bar that showed up behind "Today" while scrolling. A
                // normal row has no such material, so it stays fully
                // transparent over the custom background.
                Text(group.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.gray)
                    .padding(.leading, 4)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 4, trailing: 16))

                ForEach(group.items) { item in
                    Button {
                        handleTap(item)
                    } label: {
                        row(item)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                    .transition(.asymmetric(
                        insertion: .move(edge: .top).combined(with: .opacity),
                        removal: .opacity
                    ))
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            withAnimation { store.remove(item) }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        if item.fileURL != nil {
                            Button {
                                shareURL = item.fileURL
                                showShareSheet = true
                            } label: {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .tint(AccentThemeManager.shared.current.accent)
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button {
                            withAnimation { store.toggleRead(item) }
                        } label: {
                            Label(
                                item.isRead ? "Unread" : "Read",
                                systemImage: item.isRead ? "circle.fill" : "checkmark.circle"
                            )
                        }
                        .tint(item.isRead ? .gray : AccentThemeManager.shared.current.accent)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await rss.refreshAll() }
        .safeAreaInset(edge: .bottom) {
            // Reserves scroll room so the last section's rows can clear
            // the floating tab bar instead of scrolling only up to its
            // edge — this is what made older items like the .vcf/.ipa
            // rows unreachable/hidden behind the bar.
            Color.clear.frame(height: bottomInset)
        }
    }

    private func row(_ item: InboxItem) -> some View {
        HStack(spacing: 12) {
            if !item.isRead {
                Circle()
                    .fill(item.accentColor)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            rowThumbnail(item)
            rowText(item)
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                rowDate(item)
                if item.fileURL != nil || item.linkURL != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.gray.opacity(0.4))
                }
            }
        }
        .padding(12)
        .padding(.leading, item.isRead ? 0 : 2)
        .background {
            if !hideCellsBackground {
                rowBackground(isRead: item.isRead, accent: item.accentColor)
            }
        }
    }

    /// Shows a decoded image thumbnail for photo-backed items, and the
    /// original icon badge for everything else.
    @ViewBuilder
    private func rowThumbnail(_ item: InboxItem) -> some View {
        if item.isImageFile, let url = item.fileURL {
            FileThumbnail(url: url, size: 44, cornerRadius: 12)
        } else {
            rowIcon(item)
        }
    }

    private func rowIcon(_ item: InboxItem) -> some View {
        ZStack {
            Circle()
                .fill(item.accentColor.opacity(0.15))
                .frame(width: 44, height: 44)
            Image(systemName: item.isVideoFile ? "play.rectangle.fill" : item.systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(item.accentColor)
        }
    }

    private func rowText(_ item: InboxItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(item.title)
                    .font(.system(size: 14, weight: item.isRead ? .medium : .semibold))
                    .foregroundColor(tintBackgroundLikeSubtitles ? .gray : .white.opacity(item.isRead ? 0.75 : 1))
                    .lineLimit(1)
                if !hideSourceLabels {
                    rowSourceBadge(item)
                }
            }
            if !item.subtitle.isEmpty {
                Text(item.subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
                    .lineLimit(1)
            }
        }
    }

    private func rowSourceBadge(_ item: InboxItem) -> some View {
        Text(item.sourceLabel)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(item.accentColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(item.accentColor.opacity(0.15))
            )
    }

    private func rowDate(_ item: InboxItem) -> some View {
        Text(relativeDate(item.date))
            .font(.system(size: 11))
            .foregroundColor(tintBackgroundLikeSubtitles ? .gray : .gray.opacity(0.7))
    }

    private func rowBackground(isRead: Bool, accent: Color) -> some View {
        RoundedRectangle(cornerRadius: 14)
            .fill(isRead ? Color.white.opacity(0.04) : accent.opacity(0.07))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(isRead ? Color.white.opacity(0.06) : accent.opacity(0.25), lineWidth: 1)
            )
    }

    // MARK: Interaction

    private func handleTap(_ item: InboxItem) {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()

        store.markRead(item)

        switch item.kind {
        case .exportedLRC, .importedFile, .savedReverseImage, .loadoutSnapshot, .download, .savedSubtitle:
            guard let url = item.fileURL, FileManager.default.fileExists(atPath: url.path) else {
                detailItem = InboxItem(
                    kind: .notification,
                    title: "File not found",
                    subtitle: "\(item.title) may have been removed from disk."
                )
                return
            }
            if item.isImageFile {
                imageViewerItem = item
            } else if item.isVideoFile {
                videoPlayerItem = item
            } else {
                previewURL = url
            }

        case .rss:
            // In-app Feed View (cached article body) with a Web tab for the full page.
            if item.linkURL != nil || RSSArticleStore.load(id: item.id) != nil {
                readerItem = item
            } else {
                detailItem = item
            }

        case .notification, .update, .metaAlert:
            detailItem = item
        }
    }

    private func relativeDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}


// MARK: - Filter chip helpers

/// Gentle press-down feedback for the filter chips.
private struct InboxChipPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

private extension View {
    /// Softly fades the left/right edges of a horizontally scrolling chip row
    /// so chips dissolve instead of being hard-cropped by the screen edge.
    func fadedHorizontalEdges(width: CGFloat = 14) -> some View {
        mask(
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
                Rectangle().fill(Color.black)
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
            }
        )
    }
}
