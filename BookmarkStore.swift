//
//  BookmarkStore.swift
//  Main app target only.
//
//  The Menu → Bookmarks list: temporary / random links you stash from the share sheet
//  (separate from the browser's own bookmarks). JSON in Application Support.
//
//  Stored as GrimBookmarks.json (an old Bookmarks.json is migrated automatically).
//  v2: categories, favicons and link-preview images (via LinkPresentation).
//  Preview images are cached as small files in Application Support/BookmarkPreviews.
//  Old Bookmarks.json files still load: every new field is optional.
//

import Foundation
import UIKit
import LinkPresentation

struct Bookmark: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var url: URL
    var title: String
    var createdAt: Date

    // v2 (all optional so existing saved data keeps decoding)
    var category: String?          // nil = Uncategorized
    var customTitle: Bool?         // true once the user (or caller) chose the title
    var iconFile: String?          // favicon file name in the previews folder
    var imageFile: String?         // preview image file name in the previews folder
    var previewFetchedAt: Date?    // nil = preview not fetched yet

    /// "example.com" (no "www.").
    var displayHost: String {
        var host = url.host ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }
}

@MainActor
final class BookmarkStore: ObservableObject {
    static let shared = BookmarkStore()

    @Published private(set) var bookmarks: [Bookmark] = []

    struct AddResult: Equatable {
        var added = 0
        var skipped = 0   // already saved
    }

    private let fileURL: URL
    private let previewsDirectory: URL
    private let imageCache = NSCache<NSString, UIImage>()
    private var inFlight = Set<UUID>()

    init(fileURL: URL? = nil) {
        let fm = FileManager.default
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? fm.createDirectory(at: support, withIntermediateDirectories: true)
            self.fileURL = support.appendingPathComponent("GrimBookmarks.json")

            // One-time migration: keep bookmarks saved under the old file name.
            let legacy = support.appendingPathComponent("Bookmarks.json")
            if !fm.fileExists(atPath: self.fileURL.path), fm.fileExists(atPath: legacy.path) {
                try? fm.moveItem(at: legacy, to: self.fileURL)
            }
        }
        self.previewsDirectory = self.fileURL.deletingLastPathComponent()
            .appendingPathComponent("BookmarkPreviews", isDirectory: true)
        try? fm.createDirectory(at: previewsDirectory, withIntermediateDirectories: true)
        load()
    }

    // MARK: Adding

    @discardableResult
    func add(_ url: URL, title: String? = nil, category: String? = nil) -> Bool {
        let added = insert(url, title: title, category: category)
        if added { save() }
        return added
    }

    /// Saves many links at once (one disk write). Duplicates are skipped.
    @discardableResult
    func addAll(_ urls: [URL], category: String? = nil) -> AddResult {
        var result = AddResult()
        for url in urls {
            if insert(url, title: nil, category: category) { result.added += 1 } else { result.skipped += 1 }
        }
        if result.added > 0 { save() }
        return result
    }

    /// Saves every http(s) link found in pasted text.
    @discardableResult
    func addLinks(in text: String, category: String? = nil) -> AddResult {
        addAll(SharedInbox.extractURLs(from: text), category: category)
    }

    /// Takes whatever the share extension queued (grim://bookmarks). Safe to call any time.
    @discardableResult
    func importPending() -> AddResult {
        addAll(SharedInbox.takeBookmarkURLs())
    }

    // MARK: Removing / querying

    func remove(_ id: Bookmark.ID) {
        if let bookmark = bookmarks.first(where: { $0.id == id }) { deleteFiles(for: bookmark) }
        bookmarks.removeAll { $0.id == id }
        save()
    }

    func remove(atOffsets offsets: IndexSet) {
        for index in offsets.sorted(by: >) where bookmarks.indices.contains(index) {
            deleteFiles(for: bookmarks[index])
            bookmarks.remove(at: index)
        }
        save()
    }

    func contains(_ url: URL) -> Bool {
        let key = Self.key(for: url)
        return bookmarks.contains { Self.key(for: $0.url) == key }
    }

    func rename(_ id: Bookmark.ID, to title: String) {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        bookmarks[index].title = title
        bookmarks[index].customTitle = true
        save()
    }

    /// One URL per line, newest first.
    func exportText() -> String {
        bookmarks.map(\.url.absoluteString).joined(separator: "\n")
    }

    // MARK: Categories

    /// Names of categories that currently contain at least one bookmark, A–Z.
    var categories: [String] {
        Array(Set(bookmarks.compactMap(\.category)))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func count(in category: String?) -> Int {
        bookmarks.filter { $0.category == category }.count
    }

    /// Pass nil to move a bookmark back to Uncategorized.
    func setCategory(_ id: Bookmark.ID, to category: String?) {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        bookmarks[index].category = normalized(category)
        save()
    }

    /// Renames a category (merges into an existing one if the name matches).
    func renameCategory(_ old: String, to new: String) {
        guard let name = normalized(new) else { return }
        for index in bookmarks.indices where bookmarks[index].category == old {
            bookmarks[index].category = name
        }
        save()
    }

    /// Removes the category; its bookmarks become Uncategorized (nothing is deleted).
    func deleteCategory(_ name: String) {
        for index in bookmarks.indices where bookmarks[index].category == name {
            bookmarks[index].category = nil
        }
        save()
    }

    /// Trims, and reuses the spelling of an existing category when it matches ignoring case.
    private func normalized(_ category: String?) -> String? {
        let trimmed = category?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        return categories.first { $0.caseInsensitiveCompare(trimmed) == .orderedSame } ?? trimmed
    }

    // MARK: Previews & favicons

    /// Fetches previews for bookmarks that don't have one yet (older saves, or earlier failures).
    func refreshMissingPreviews() {
        for bookmark in bookmarks where bookmark.previewFetchedAt == nil {
            fetchPreview(for: bookmark.id)
        }
    }

    /// Re-fetches title, favicon and preview image for one bookmark.
    func fetchPreview(for id: Bookmark.ID) {
        guard !inFlight.contains(id),
              let url = bookmarks.first(where: { $0.id == id })?.url else { return }
        inFlight.insert(id)
        Task { await runFetch(id: id, url: url) }
    }

    /// Loads a cached preview/favicon image by file name (memory cache → disk).
    func loadImage(named name: String) async -> UIImage? {
        if let cached = imageCache.object(forKey: name as NSString) { return cached }
        let path = previewsDirectory.appendingPathComponent(name).path
        let image = await Task.detached(priority: .utility) { UIImage(contentsOfFile: path) }.value
        if let image { imageCache.setObject(image, forKey: name as NSString) }
        return image
    }

    private func runFetch(id: Bookmark.ID, url: URL) async {
        defer { inFlight.remove(id) }

        let provider = LPMetadataProvider()
        provider.timeout = 15
        guard let metadata = try? await provider.startFetchingMetadata(for: url) else { return }  // retried next time

        let title = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let icon = await Self.loadImage(from: metadata.iconProvider)
        let image = await Self.loadImage(from: metadata.imageProvider)

        // The bookmark may have been deleted while we were fetching.
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { return }

        if let icon, let data = icon.scaled(maxDimension: 128, opaque: false).pngData() {
            let name = "\(id.uuidString)-icon.png"
            writeImage(data, named: name)
            bookmarks[index].iconFile = name
        }
        if let image, let data = image.scaled(maxDimension: 800, opaque: true).jpegData(compressionQuality: 0.75) {
            let name = "\(id.uuidString)-image.jpg"
            writeImage(data, named: name)
            bookmarks[index].imageFile = name
        }
        if let title, !title.isEmpty, bookmarks[index].customTitle != true {
            bookmarks[index].title = title
        }
        bookmarks[index].previewFetchedAt = Date()
        save()
    }

    private static func loadImage(from provider: NSItemProvider?) async -> UIImage? {
        guard let provider, provider.canLoadObject(ofClass: UIImage.self) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: UIImage.self) { object, _ in
                continuation.resume(returning: object as? UIImage)
            }
        }
    }

    private func writeImage(_ data: Data, named name: String) {
        imageCache.removeObject(forKey: name as NSString)
        try? data.write(to: previewsDirectory.appendingPathComponent(name), options: .atomic)
    }

    private func deleteFiles(for bookmark: Bookmark) {
        for name in [bookmark.iconFile, bookmark.imageFile].compactMap({ $0 }) {
            imageCache.removeObject(forKey: name as NSString)
            try? FileManager.default.removeItem(at: previewsDirectory.appendingPathComponent(name))
        }
    }

    // MARK: Private

    private func insert(_ url: URL, title: String?, category: String?) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), !contains(url) else { return false }
        let given = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let bookmark = Bookmark(id: UUID(),
                                url: url,
                                title: given ?? Self.defaultTitle(for: url),
                                createdAt: Date(),
                                category: normalized(category),
                                customTitle: given != nil ? true : nil)
        bookmarks.insert(bookmark, at: 0)
        fetchPreview(for: bookmark.id)
        return true
    }

    /// "example.com" or "example.com/some/page" until a real page title is known.
    private static func defaultTitle(for url: URL) -> String {
        var host = url.host ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = url.path == "/" ? "" : url.path
        return host + path
    }

    /// Same page regardless of http/https, "www.", fragment or trailing slash.
    private static func key(for url: URL) -> String {
        var host = (url.host ?? "").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let query = url.query.map { "?\($0)" } ?? ""
        return host + (path == "/" ? "" : path) + query
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode([Bookmark].self, from: data) else { return }
        bookmarks = saved
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(bookmarks) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

private extension UIImage {
    /// Downscales so the longest side is at most `maxDimension` (never upscales).
    func scaled(maxDimension: CGFloat, opaque: Bool) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxDimension else { return self }
        let factor = maxDimension / longest
        let newSize = CGSize(width: size.width * factor, height: size.height * factor)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
