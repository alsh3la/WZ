//
//  LibraryMounts.swift
//  Grim
//
//  Mount a folder from the Files app (iCloud Drive, On My iPhone, Dropbox, USB drive, SMB share…)
//  into the Library WITHOUT copying anything.
//
//  Mounted folders are listed in Documents/Mount (created on demand), not in the Library root.
//
//  Only a security-scoped bookmark is stored (UserDefaults "library.mounts"). The folder stays where
//  it is; the Library reads and writes it in place. "Unmount" removes the bookmark only — the files
//  are never touched.
//
//  LibraryMounts is Foundation-only and thread-safe (usable from detached tasks). The LibraryStore
//  extension at the bottom is the single bridge to LibraryEntry.
//

import Foundation

nonisolated struct LibraryMountItem: Sendable {
    let url: URL
    let isDirectory: Bool
    let size: Int64
    let modified: Date?
}

nonisolated final class LibraryMounts: @unchecked Sendable {
    static let shared = LibraryMounts()

    nonisolated struct Record: Codable, Sendable {
        var id: UUID
        var bookmark: Data
        var lastPath: String
    }

    private let defaultsKey = "library.mounts"
    private let lock = NSLock()
    private var loaded = false
    private var records: [Record] = []
    private var live: [UUID: URL] = [:]        // resolved folder URL (security scope open)
    private var scoped: Set<UUID> = []         // ids whose scope we must close on unmount
    private var roots: [String: UUID] = [:]    // canonical root path -> id

    private init() {}

    // MARK: Mount list folder (Documents/Mount)

    static let listFolderName = "Mount"

    /// Documents/Mount: the folder that lists every mounted folder.
    static var listFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(listFolderName, isDirectory: true)
    }

    static func isListFolder(_ url: URL) -> Bool { canon(url.path) == canon(listFolder.path) }

    static func ensureListFolder() {
        try? FileManager.default.createDirectory(at: listFolder, withIntermediateDirectories: true)
    }

    var hasMounts: Bool { locked { () -> Bool in !records.isEmpty } }

    // MARK: Queries

    /// Resolves saved bookmarks and opens their scopes. Optional early call (e.g. at launch, off the main thread).
    func activate() { locked { } }

    /// Re-resolves every bookmark: refreshes stale ones, follows folders that moved, re-opens lost
    /// scopes and drops scopes of folders that no longer resolve. Safe to call any time (Thunder
    /// calls it on launch / foreground and before automations).
    func revalidate() {
        lock.lock()
        defer { lock.unlock() }
        loadIfNeeded()
        var changed = false
        for i in records.indices {
            let id = records[i].id
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: records[i].bookmark, options: [],
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else {
                if scoped.contains(id) { live[id]?.stopAccessingSecurityScopedResource() }
                scoped.remove(id)
                live[id] = nil
                continue
            }
            if let old = live[id], old.standardizedFileURL.path != url.standardizedFileURL.path {
                if scoped.contains(id) { old.stopAccessingSecurityScopedResource() }
                scoped.remove(id)
                live[id] = nil
            }
            if live[id] == nil {
                if url.startAccessingSecurityScopedResource() { scoped.insert(id) }
                live[id] = url
            }
            if stale,
               let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                records[i].bookmark = fresh
                changed = true
            }
            if records[i].lastPath != url.path { records[i].lastPath = url.path; changed = true }
        }
        if changed { save() }
        rebuildIndex()
    }

    /// Every mounted folder. A bookmark that no longer resolves falls back to its last known path.
    func mountedURLs() -> [URL] {
        locked { () -> [URL] in
            records.map { live[$0.id] ?? URL(fileURLWithPath: $0.lastPath, isDirectory: true) }
        }
    }

    /// True when `url` is the top folder of a mount.
    func isRoot(_ url: URL) -> Bool {
        locked { () -> Bool in roots[Self.canon(url.path)] != nil }
    }

    /// False when the mount's bookmark could not be resolved (folder deleted / drive unplugged).
    func isResolved(_ url: URL) -> Bool {
        locked { () -> Bool in
            guard let id = roots[Self.canon(url.path)] else { return false }
            return live[id] != nil
        }
    }

    /// True for a mount root and everything below it.
    func contains(_ url: URL) -> Bool {
        locked { () -> Bool in rootPath(containing: url) != nil }
    }

    /// ["Mount", "Movies", "Action", "2024"] for <mount>/Action/2024 — matches the navigation depth
    /// Library → Mount → Movies → Action → 2024.
    func components(for url: URL) -> [String]? {
        locked { () -> [String]? in
            guard let root = rootPath(containing: url) else { return nil }
            let rest = Self.canon(url.path).dropFirst(root.count).split(separator: "/").map(String.init)
            return [Self.listFolderName, (root as NSString).lastPathComponent] + rest
        }
    }

    // MARK: Mount / unmount

    /// Mounts folders picked with the Files importer. Returns the first error message, if any.
    func add(_ picked: [URL]) -> String? {
        var firstError: String?
        for url in picked {
            if let e = addOne(url), firstError == nil { firstError = e }
        }
        return firstError
    }

    private func addOne(_ url: URL) -> String? {
        let name = url.lastPathComponent
        let opened = url.startAccessingSecurityScopedResource()
        func reject(_ message: String) -> String {
            if opened { url.stopAccessingSecurityScopedResource() }
            return message
        }

        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        guard isDir else { return reject("“\(name)” isn't a folder.") }

        let path = Self.canon(url.path)
        let docs = Self.canon(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path)
        if path == docs || path.hasPrefix(docs + "/") || docs.hasPrefix(path + "/") {
            return reject("“\(name)” is already part of the Library.")
        }
        guard (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil else {
            return reject("Can't read “\(name)”. Make sure it's available (not offline) and try again.")
        }
        guard let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            return reject("Couldn't create a lasting link to “\(name)”.")
        }

        lock.lock()
        defer { lock.unlock() }
        loadIfNeeded()
        for r in roots.keys where path == r || path.hasPrefix(r + "/") || r.hasPrefix(path + "/") {
            return reject(path == r ? "“\(name)” is already mounted."
                                    : "“\(name)” overlaps a folder that is already mounted.")
        }

        let rec = Record(id: UUID(), bookmark: bookmark, lastPath: url.path)
        records.append(rec)
        live[rec.id] = url
        if opened { scoped.insert(rec.id) }
        save()
        rebuildIndex()
        Self.ensureListFolder()
        return nil
    }

    /// Unmounts. Removes the bookmark only; the folder and its files are untouched.
    func remove(_ urls: [URL]) {
        locked { () -> Void in
            for u in urls {
                guard let id = roots[Self.canon(u.path)] else { continue }
                if scoped.contains(id) { live[id]?.stopAccessingSecurityScopedResource() }
                scoped.remove(id)
                live[id] = nil
                records.removeAll { $0.id == id }
            }
            save()
            rebuildIndex()
        }
    }

    // MARK: Listing

    /// Folder listing for a directory inside a mount. Unlike the normal listing it also reports iCloud
    /// placeholders (".Name.ext.icloud") under their real name, so files that aren't downloaded yet show up.
    func list(_ dir: URL) -> [LibraryMountItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: [])) ?? []
        let present = Set(urls.map(\.lastPathComponent))
        var out: [LibraryMountItem] = []
        for u in urls {
            let name = u.lastPathComponent
            if let real = Self.placeholderTarget(name) {
                if present.contains(real) { continue }
                let v = try? u.resourceValues(forKeys: [.contentModificationDateKey])
                out.append(LibraryMountItem(url: dir.appendingPathComponent(real), isDirectory: false,
                                            size: 0, modified: v?.contentModificationDate))
            } else if !name.hasPrefix(".") {
                let v = try? u.resourceValues(forKeys: Set(keys))
                out.append(LibraryMountItem(url: u, isDirectory: v?.isDirectory ?? false,
                                            size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate))
            }
        }
        return out
    }

    // MARK: On-demand download / delete (blocking — call from a detached task)

    /// False for a file that exists only in the cloud (iCloud placeholder or dataless file-provider item).
    static func isLocal(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let keys: Set<URLResourceKey> = [.ubiquitousItemDownloadingStatusKey, .fileSizeKey, .fileAllocatedSizeKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return true }
        if v.ubiquitousItemDownloadingStatus == .notDownloaded { return false }
        if let size = v.fileSize, size > 0, v.fileAllocatedSize == 0 { return false }
        return true
    }

    /// Fetches a cloud-only file so it can be opened. Returns an error message, or nil when it's ready.
    static func download(_ url: URL) -> String? {
        let fm = FileManager.default
        let started = (try? fm.startDownloadingUbiquitousItem(at: url)) != nil
        var coordError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { _ in }
        if fm.fileExists(atPath: url.path) { return nil }
        guard started else {
            return coordError?.localizedDescription ?? "“\(url.lastPathComponent)” isn't available."
        }
        var waited = 0.0
        while !fm.fileExists(atPath: url.path), waited < 120 {
            Thread.sleep(forTimeInterval: 0.5)
            waited += 0.5
        }
        return fm.fileExists(atPath: url.path)
            ? nil : "Couldn't download “\(url.lastPathComponent)”. Check your connection and try again."
    }

    /// Permanent, coordinated delete for items inside a mounted folder. Returns the first error message.
    static func delete(_ urls: [URL]) -> String? {
        var first: String?
        for u in urls {
            var coordError: NSError?
            var removeError: Error?
            NSFileCoordinator().coordinate(writingItemAt: u, options: .forDeleting, error: &coordError) { w in
                do { try FileManager.default.removeItem(at: w) } catch { removeError = error }
            }
            if first == nil, let e = coordError ?? removeError { first = e.localizedDescription }
        }
        return first
    }

    // MARK: Internals

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        loadIfNeeded()
        return body()
    }

    /// Lock held. Longest mount root that is `url` or an ancestor of it.
    private func rootPath(containing url: URL) -> String? {
        let p = Self.canon(url.path)
        var best: String?
        for r in roots.keys where p == r || p.hasPrefix(r + "/") {
            if let b = best, b.count >= r.count { continue }
            best = r
        }
        return best
    }

    /// Lock held. Loads records once, re-opens every security scope and refreshes stale bookmarks.
    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([Record].self, from: data) {
            records = saved
        }
        var changed = false
        for i in records.indices {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: records[i].bookmark, options: [],
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            if url.startAccessingSecurityScopedResource() { scoped.insert(records[i].id) }
            live[records[i].id] = url
            if stale,
               let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                records[i].bookmark = fresh
                changed = true
            }
            if records[i].lastPath != url.path { records[i].lastPath = url.path; changed = true }
        }
        if changed { save() }
        rebuildIndex()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    private func rebuildIndex() {
        var map: [String: UUID] = [:]
        for r in records { map[Self.canon(live[r.id]?.path ?? r.lastPath)] = r.id }
        roots = map
    }

    /// "/private/var/…" and "/var/…" are the same place; compare paths without that prefix or trailing slash.
    private static func canon(_ path: String) -> String {
        var p = path
        if p.hasPrefix("/private/") { p = String(p.dropFirst(8)) }
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// ".Movie.mkv.icloud" -> "Movie.mkv"
    private static func placeholderTarget(_ name: String) -> String? {
        guard name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 else { return nil }
        return String(name.dropFirst().dropLast(7))
    }
}

// MARK: - Library listing (the bridge to LibraryEntry)

extension LibraryStore {
    /// Mount-aware folder listing. Documents/Mount = its own contents + every mounted folder;
    /// inside a mount = the mount's own listing (including not-yet-downloaded iCloud files).
    static func entries(in dir: URL, isRoot: Bool) -> [LibraryEntry] {
        let mounts = LibraryMounts.shared
        var list: [LibraryEntry]
        if mounts.contains(dir) {
            list = mounts.list(dir).map {
                LibraryEntry(url: $0.url, isDirectory: $0.isDirectory, size: $0.size, modified: $0.modified)
            }
        } else {
            if isRoot && mounts.hasMounts { LibraryMounts.ensureListFolder() }
            list = entries(in: dir)
            if LibraryMounts.isListFolder(dir) {
                for u in mounts.mountedURLs() {
                    let modified = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    list.append(LibraryEntry(url: u, isDirectory: true, size: 0, modified: modified))
                }
            }
        }
        return list.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}
