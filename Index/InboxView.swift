//
//  InboxView.swift
//  Wz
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

    init(
        kind: InboxItemKind,
        title: String,
        subtitle: String,
        date: Date = Date(),
        filePath: String? = nil,
        isRead: Bool = false
    ) {
        self.id = UUID()
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.date = date
        self.filePath = filePath
        self.isRead = isRead
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, subtitle, date, filePath, isRead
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
        case .exportedLRC, .notification, .update, .metaAlert:
            return false
        }
    }

    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "bmp", "tiff"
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
        }
    }

    var accentColor: Color {
        switch kind {
        case .exportedLRC:        return Theme.gold
        case .notification:       return Theme.accent
        case .update:              return Theme.textBright
        case .importedFile:       return Theme.accent
        case .savedReverseImage:  return Theme.accent
        case .loadoutSnapshot:    return .orange
        case .metaAlert:           return .yellow
        case .download:            return Theme.accent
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

    private var downloadObserver: NSObjectProtocol?

    private init() {
        load()
        syncExportedLRCFiles()
        syncDownloadedFiles()

        downloadObserver = NotificationCenter.default.addObserver(
            forName: .blobStoreDidAddFile,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let url = notification.object as? URL else { return }
            Task { @MainActor in self?.addDownload(fileURL: url) }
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
                title: sourceURL.deletingPathExtension().lastPathComponent,
                subtitle: sourceURL.lastPathComponent,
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
        guard !items.contains(where: { $0.filePath == fileURL.path }) else { return }
        let item = InboxItem(
            kind: .download,
            title: fileURL.deletingPathExtension().lastPathComponent,
            subtitle: fileURL.lastPathComponent,
            filePath: fileURL.path
        )
        insert(item)
    }

    /// Scans `BlobStore`'s Downloads directory and adds an inbox entry for
    /// any completed download that isn't already tracked. Safe to call
    /// repeatedly — existing entries (matched by file path) are skipped.
    func syncDownloadedFiles() {
        let existingPaths = Set(items.compactMap { $0.filePath })
        var newItems: [InboxItem] = []

        for fileURL in BlobStore.shared.listFiles() {
            guard !existingPaths.contains(fileURL.path) else { continue }

            let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? Date()

            newItems.append(
                InboxItem(
                    kind: .download,
                    title: fileURL.deletingPathExtension().lastPathComponent,
                    subtitle: fileURL.lastPathComponent,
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

        let existingPaths = Set(items.compactMap { $0.filePath })
        var newItems: [InboxItem] = []

        for fileURL in contents {
            guard !existingPaths.contains(fileURL.path) else { continue }

            let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? Date()

            newItems.append(
                InboxItem(
                    kind: .exportedLRC,
                    title: fileURL.deletingPathExtension().lastPathComponent,
                    subtitle: fileURL.lastPathComponent,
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
        deleteUnderlyingFile(for: item)
        items.removeAll { $0.id == item.id }
        save()
    }

    func clearAll() {
        items.forEach { deleteUnderlyingFile(for: $0) }
        items.removeAll()
        save()
    }

    /// Best-effort: a `notification`/`update` item has no `filePath` at all, and a
    /// file that's already missing (e.g. deleted out-of-band) is not an error either
    /// way — either way there's nothing left to clear up.
    private func deleteUnderlyingFile(for item: InboxItem) {
        guard let url = item.fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func insert(_ item: InboxItem) {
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
        items = decoded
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

// MARK: - Detail card (notifications / updates)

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
    @State private var previewURL: URL?
    @State private var imageViewerItem: InboxItem?
    @State private var shareURL: URL?
    @State private var showShareSheet = false
    @State private var detailItem: InboxItem?
    @State private var showClearAllAlert = false
    @State private var showFileImporter = false
    @State private var selectedFilter: InboxItemKind?
    @State private var unreadOnly = false
    @State private var searchText = ""
    @State private var isSearching = false
    @FocusState private var searchFieldFocused: Bool
    @Namespace private var filterNamespace

    private var filteredItems: [InboxItem] {
        store.items.filter { item in
            let matchesFilter = selectedFilter == nil || item.kind == selectedFilter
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
                    if presentKinds.count > 1 || store.unreadCount > 0 {
                        filterBar
                    }
                    if filteredItems.isEmpty {
                        noResultsState
                    } else {
                        list
                    }
                }
            }
        }
        .background(AppHeaderTheme.backgroundView(image: settingsStore.backgroundImage))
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
        .sheet(item: $detailItem) { item in
            InboxDetailSheet(item: item) { detailItem = nil }
        }
        .alert("Clear Inbox?", isPresented: $showClearAllAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All", role: .destructive) {
                withAnimation(.easeInOut) { store.clearAll() }
            }
        } message: {
            Text("This removes every item from the inbox and deletes any files the app saved for them (exports, imports, saved images).")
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
        .animation(.easeInOut(duration: 0.2), value: selectedFilter)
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
                        .foregroundColor(isSearching ? .white : Theme.accent)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(isSearching ? 0.12 : 0.06)))
                }
                Button {
                    showFileImporter = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(Theme.accent)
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

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(label: "All", kind: nil, count: store.items.count)
                if store.unreadCount > 0 {
                    unreadChip
                }
                ForEach(presentKinds, id: \.self) { kind in
                    filterChip(
                        label: label(for: kind),
                        kind: kind,
                        count: store.items.filter { $0.kind == kind }.count
                    )
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 8)
    }

    /// Standalone toggle chip (not part of the kind-selection group) so it
    /// can be combined with a kind filter — e.g. "Unread" + "Lyrics" at once.
    private var unreadChip: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { unreadOnly.toggle() }
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(unreadOnly ? Color.black.opacity(0.55) : Theme.accent)
                    .frame(width: 6, height: 6)
                Text("Unread")
                    .font(.system(size: 13, weight: .semibold))
                Text("\(store.unreadCount)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(unreadOnly ? .black.opacity(0.5) : .gray)
            }
            .foregroundColor(unreadOnly ? .black : .white.opacity(0.85))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                ZStack {
                    if unreadOnly {
                        Capsule().fill(Color.white)
                    } else {
                        Capsule().fill(Color.white.opacity(0.06))
                        Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1)
                    }
                }
            )
        }
        .buttonStyle(.plain)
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
        }
    }

    private func filterChip(label: String, kind: InboxItemKind?, count: Int) -> some View {
        let isSelected = selectedFilter == kind
        return Button {
            selectedFilter = kind
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()
        } label: {
            HStack(spacing: 5) {
                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(isSelected ? .black.opacity(0.5) : .gray)
            }
            .foregroundColor(isSelected ? .black : .white.opacity(0.85))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                ZStack {
                    if isSelected {
                        Capsule().fill(Color.white)
                            .matchedGeometryEffect(id: "filterBG", in: filterNamespace)
                    } else {
                        Capsule().fill(Color.white.opacity(0.06))
                        Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1)
                    }
                }
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: Empty States

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Theme.accent.opacity(0.08))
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
                Section {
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
                                .tint(Theme.accent)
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
                            .tint(item.isRead ? .gray : Theme.accent)
                        }
                    }
                } header: {
                    Text(group.label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.gray)
                        .padding(.leading, 4)
                        .textCase(nil)
                }
                .listRowInsets(EdgeInsets())
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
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
                if item.fileURL != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.gray.opacity(0.4))
                }
            }
        }
        .padding(12)
        .padding(.leading, item.isRead ? 0 : 2)
        .background(rowBackground(isRead: item.isRead, accent: item.accentColor))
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
            Image(systemName: item.systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(item.accentColor)
        }
    }

    private func rowText(_ item: InboxItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(item.title)
                    .font(.system(size: 14, weight: item.isRead ? .medium : .semibold))
                    .foregroundColor(.white.opacity(item.isRead ? 0.75 : 1))
                    .lineLimit(1)
                rowSourceBadge(item)
            }
            Text(item.subtitle)
                .font(.system(size: 12))
                .foregroundColor(.gray)
                .lineLimit(1)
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
            .foregroundColor(.gray.opacity(0.7))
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
        case .exportedLRC, .importedFile, .savedReverseImage, .loadoutSnapshot, .download:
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
            } else {
                previewURL = url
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
