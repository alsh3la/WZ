//
//  GrimStore.swift
//  Grim
//
//  One storage engine for the app's data (watch progress, Continue Watching, add-ons, plugins, ...).
//
//  • One JSON file per collection in Application Support/GrimStore (backed up by iOS, readable after
//    first unlock so background playback / sync can write).
//  • Writes are batched (0.4 s) and done off the caller's thread on one serial queue; immediate while the
//    app is in the background. Each write goes to a temp file, the previous file becomes `<name>.bak.json`.
//  • Reading: the file, else its .bak (previous good write), else the old UserDefaults / file copy
//    (first-launch migration). A file that can't be decoded is moved aside as `<name>.corrupt-<time>.json`
//    — never silently replaced by an empty list.
//  • Versioned: each collection has a format version; registered migrations upgrade old files step by step.
//  • Single-file backup (export) and restore (staged, applied at the next launch before anything loads).
//
//  The old UserDefaults values are never deleted automatically: Settings › Storage › "Remove old copies".
//

import Foundation
import UIKit

// MARK: - Collection keys

public struct StoreKey: Hashable, Sendable, Identifiable {
    /// Where a collection lived before GrimStore (read once, on first launch, if the file doesn't exist yet).
    public enum Legacy: Hashable, Sendable {
        case defaultsData(String)              // UserDefaults Data (JSON)
        case defaultsStringArray(String)       // UserDefaults [String]
        case defaultsBoolDictionary(String)    // UserDefaults [String: Bool]
        case file(String)                      // path relative to Application Support
    }

    public let name: String         // file name stem; never change it once shipped
    public let title: String        // shown in Settings › Storage
    public let version: Int         // bump together with a registered migration
    public let legacy: Legacy?
    public let inBackup: Bool       // false for data that is re-derivable (e.g. the Trakt cache)

    public var id: String { name }

    public init(_ name: String, title: String, version: Int = 1, legacy: Legacy? = nil, inBackup: Bool = true) {
        self.name = name
        self.title = title
        self.version = version
        self.legacy = legacy
        self.inBackup = inBackup
    }
}

public extension StoreKey {
    static let progress = StoreKey("progress", title: "Watch progress", legacy: .defaultsData("qrmzi.progress.v1"))
    static let continueWatching = StoreKey("continue", title: "Continue Watching", legacy: .defaultsData("qrmzi.continue.v1"))
    static let continueRemoved = StoreKey("continue-removed", title: "Removed from Continue Watching",
                                          legacy: .defaultsData("qrmzi.continue.v1.removed"))
    static let trackPreferences = StoreKey("track-preferences", title: "Audio & subtitle choices",
                                           legacy: .defaultsData("qrmzi.trackPrefs.v1"))
    static let addons = StoreKey("addons", title: "Add-ons", legacy: .defaultsData("qrmzi.addons.v1"))
    static let plugins = StoreKey("plugins", title: "Plugins", legacy: .defaultsData("qrmzi.plugins.v1"))
    static let pluginProviders = StoreKey("plugin-providers", title: "Plugin providers on / off",
                                          legacy: .defaultsBoolDictionary("qrmzi.plugins.scrapers.v1"))
    static let upcomingOff = StoreKey("upcoming-off", title: "Upcoming episodes switches",
                                      legacy: .defaultsStringArray("qrmzi.upcomingOff.v1"))
    static let traktCache = StoreKey("trakt-cache", title: "Trakt cache",
                                     legacy: .file("Trakt/cache.json"), inBackup: false)

    // Library (stage 2)
    static let favorites = StoreKey("favorites", title: "Favorites", legacy: .defaultsData("qrmzi.favorites.v1"))
    static let collections = StoreKey("collections", title: "Collections", legacy: .defaultsData("qrmzi.collections.v1"))
    static let posters = StoreKey("posters", title: "Custom posters", legacy: .defaultsData("qrmzi.posterOverrides.v2"))
    static let backdrops = StoreKey("backdrops", title: "Custom backdrops", legacy: .defaultsData("qrmzi.backdropOverrides.v1"))
    static let linkedSources = StoreKey("linked-sources", title: "Linked Sources", legacy: .defaultsData("qrmzi.linkedSources.v1"))
    static let seasonLayouts = StoreKey("season-layouts", title: "Season Layouts", legacy: .defaultsData("qrmzi.seasonLayouts.v2"))

    /// Offline downloads (records only; the video files live in Documents/Grim Downloads and aren't backed up).
    static let downloads = StoreKey("downloads", title: "Downloads", inBackup: false)

    /// Every collection, in the order Settings › Storage lists them.
    static let all: [StoreKey] = [
        .progress, .continueWatching, .continueRemoved, .trackPreferences,
        .favorites, .collections, .posters, .backdrops, .linkedSources, .seasonLayouts,
        .addons, .plugins, .pluginProviders, .upcomingOff, .downloads, .traktCache,
    ]
}

// MARK: - Store

public final class GrimStore: @unchecked Sendable {
    public static let shared = GrimStore()

    public struct Meta: Codable, Sendable {
        public var version: Int
        public var lastWrite: Date?
        public var bytes: Int
        public var migratedAt: Date?
        public var restoredAt: Date?
        public var corruptCopies: Int
    }

    /// One row of Settings › Storage.
    public struct Status: Sendable, Identifiable {
        public let key: StoreKey
        public let meta: Meta?
        public let fileExists: Bool
        public let legacyPresent: Bool
        public var id: String { key.name }
    }

    public enum StoreError: LocalizedError {
        case notABackup
        case emptyBackup
        case newerBackup(Int)

        public var errorDescription: String? {
            switch self {
            case .notABackup: return "That file isn't a Grim backup."
            case .emptyBackup: return "The backup has nothing Grim can restore."
            case .newerBackup(let v): return "This backup was made by a newer Grim (format \(v)). Update the app first."
            }
        }
    }

    public let directory: URL
    private let fm = FileManager.default
    private let lock = NSLock()
    private let io = DispatchQueue(label: "grim.store.io", qos: .utility)

    // Guarded by `lock`.
    private var cache: [String: Data] = [:]
    private var pending: [String: Data] = [:]
    private var versions: [String: Int] = [:]
    private var meta: [String: Meta] = [:]
    private var metaDirty = false
    private var flushScheduled = false
    private var inBackground = false
    private var migrations: [String: [Int: @Sendable (Data) throws -> Data]] = [:]
    private var issueLog: [String] = []

    private static let writeDelay: TimeInterval = 0.4
    private static let backupFormat = 1
    private static let protection: Data.WritingOptions = .completeFileProtectionUntilFirstUserAuthentication

    private static var appSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    public init(directory: URL? = nil) {
        self.directory = directory ?? Self.appSupport.appendingPathComponent("GrimStore", isDirectory: true)
        try? fm.createDirectory(at: self.directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: metaURL),
           let decoded = try? JSONDecoder().decode([String: Meta].self, from: data) {
            meta = decoded
        }
        applyPendingRestore()   // before any store has loaded anything
        observeLifecycle()
    }

    // MARK: Paths

    private var metaURL: URL { directory.appendingPathComponent("meta.json") }
    private var pendingRestoreURL: URL { directory.appendingPathComponent("pending-restore.json") }
    private func fileURL(_ name: String) -> URL { directory.appendingPathComponent("\(name).json") }
    private func backupURL(_ name: String) -> URL { directory.appendingPathComponent("\(name).bak.json") }

    // MARK: Migrations

    /// Registers the step that turns format `version` of `key` into `version + 1`. Register before first load.
    public func registerMigration(_ key: StoreKey, from version: Int, _ transform: @escaping @Sendable (Data) throws -> Data) {
        lock.lock(); defer { lock.unlock() }
        migrations[key.name, default: [:]][version] = transform
    }

    private func upgrade(_ data: Data, _ key: StoreKey, from start: Int) throws -> Data {
        guard start < key.version else { return data }
        lock.lock(); let steps = migrations[key.name] ?? [:]; lock.unlock()
        var out = data
        for v in start..<key.version {
            guard let step = steps[v] else { throw CocoaError(.featureUnsupported) }
            out = try step(out)
        }
        return out
    }

    // MARK: Reading

    /// Raw bytes of a collection (latest write, even if not on disk yet). nil when there is no file.
    public func data(for key: StoreKey) -> Data? {
        lock.lock()
        versions[key.name] = key.version
        if let d = pending[key.name] ?? cache[key.name] { lock.unlock(); return d }
        lock.unlock()
        guard let d = try? Data(contentsOf: fileURL(key.name)) else { return nil }
        lock.lock(); cache[key.name] = d; lock.unlock()
        return d
    }

    /// Decodes a collection: the file, else its .bak, else the old (pre-GrimStore) copy. A file that can't be
    /// decoded is moved aside (kept for recovery) before falling back. nil = nothing usable anywhere.
    public func load<T: Decodable>(_ type: T.Type, _ key: StoreKey, decoder: JSONDecoder = JSONDecoder()) -> T? {
        let fileVersion: Int = { lock.lock(); defer { lock.unlock() }; return meta[key.name]?.version ?? 1 }()

        if let raw = data(for: key) {
            if let upgraded = try? upgrade(raw, key, from: fileVersion),
               let value = try? decoder.decode(T.self, from: upgraded) {
                if upgraded != raw { write(upgraded, for: key) }
                return value
            }
            quarantine(key)
        }

        if let bak = try? Data(contentsOf: backupURL(key.name)),
           let upgraded = try? upgrade(bak, key, from: fileVersion),
           let value = try? decoder.decode(T.self, from: upgraded) {
            note("\(key.title): restored the previous saved copy.")
            write(upgraded, for: key)
            return value
        }

        if let legacy = legacyData(key.legacy),
           let upgraded = try? upgrade(legacy, key, from: 1),
           let value = try? decoder.decode(T.self, from: upgraded) {
            migrate(upgraded, for: key)
            return value
        }
        return nil
    }

    // MARK: Writing

    /// Batched write of already-encoded bytes. Safe from any thread.
    public func write(_ data: Data, for key: StoreKey) {
        lock.lock()
        pending[key.name] = data
        cache[key.name] = data
        versions[key.name] = key.version
        let immediate = inBackground
        let schedule = !immediate && !flushScheduled
        if schedule { flushScheduled = true }
        lock.unlock()
        if immediate {
            io.async { self.flushPending() }
        } else if schedule {
            io.asyncAfter(deadline: .now() + Self.writeDelay) { self.flushPending() }
        }
    }

    /// Encodes on the caller's thread, then `write`.
    public func save<T: Encodable>(_ value: T, _ key: StoreKey, encoder: JSONEncoder = JSONEncoder()) {
        guard let data = try? encoder.encode(value) else {
            note("\(key.title): couldn't encode the data; the last saved copy is kept.")
            return
        }
        write(data, for: key)
    }

    /// Writes everything pending now (blocks briefly). Called on background / terminate automatically.
    public func flush() {
        io.sync { flushPending() }
    }

    /// Runs on `io` only.
    private func flushPending() {
        lock.lock()
        let batch = pending
        pending = [:]
        flushScheduled = false
        let vers = versions
        lock.unlock()

        for (name, data) in batch {
            do {
                try writeFile(data, name: name)
                lock.lock()
                var m = meta[name] ?? Meta(version: vers[name] ?? 1, lastWrite: nil, bytes: 0, migratedAt: nil,
                                           restoredAt: nil, corruptCopies: 0)
                m.version = vers[name] ?? m.version
                m.lastWrite = Date()
                m.bytes = data.count
                meta[name] = m
                metaDirty = true
                lock.unlock()
            } catch {
                // Keep it for the next flush unless a newer write already replaced it.
                lock.lock()
                if pending[name] == nil { pending[name] = data }
                lock.unlock()
                note("Couldn't save \(name): \(error.localizedDescription)")
            }
        }
        writeMetaIfDirty()
    }

    /// temp file -> (current becomes .bak) -> new file. A crash between the two moves leaves the .bak, which
    /// `load` falls back to, so there is never a moment with no readable copy.
    private func writeFile(_ data: Data, name: String) throws {
        let url = fileURL(name), bak = backupURL(name)
        let tmp = directory.appendingPathComponent(".\(name).\(UUID().uuidString).tmp")
        try data.write(to: tmp, options: Self.protection)
        if fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: bak)
            try fm.moveItem(at: url, to: bak)
        }
        do {
            try fm.moveItem(at: tmp, to: url)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    private func writeMetaIfDirty() {
        lock.lock()
        guard metaDirty else { lock.unlock(); return }
        metaDirty = false
        let snapshot = meta
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: metaURL, options: [.atomic, Self.protection])
        }
    }

    // MARK: Migration / corruption

    /// First launch: copy the old bytes as they are, write them now, read them back to check. The old copy stays.
    private func migrate(_ data: Data, for key: StoreKey) {
        io.sync {
            do {
                try writeFile(data, name: key.name)
                let back = try Data(contentsOf: fileURL(key.name))
                lock.lock()
                cache[key.name] = data
                meta[key.name] = Meta(version: key.version, lastWrite: Date(), bytes: data.count,
                                      migratedAt: back == data ? Date() : nil, restoredAt: nil, corruptCopies: 0)
                metaDirty = true
                lock.unlock()
                if back != data { note("\(key.title): the moved copy didn't read back the same; the old copy is kept.") }
            } catch {
                lock.lock(); cache[key.name] = data; lock.unlock()
                note("\(key.title): couldn't move to the new storage (\(error.localizedDescription)); using the old copy.")
            }
            writeMetaIfDirty()
        }
    }

    /// Moves an unreadable file aside as `<name>.corrupt-<time>.json` (kept for recovery).
    private func quarantine(_ key: StoreKey) {
        io.sync {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let target = directory.appendingPathComponent("\(key.name).corrupt-\(stamp).json")
            try? fm.moveItem(at: fileURL(key.name), to: target)
            lock.lock()
            cache[key.name] = nil
            pending[key.name] = nil
            var m = meta[key.name] ?? Meta(version: key.version, lastWrite: nil, bytes: 0, migratedAt: nil,
                                           restoredAt: nil, corruptCopies: 0)
            m.corruptCopies += 1
            meta[key.name] = m
            metaDirty = true
            lock.unlock()
            writeMetaIfDirty()
        }
        note("\(key.title): the saved file couldn't be read. It was kept as a separate copy.")
    }

    private func legacyData(_ legacy: StoreKey.Legacy?) -> Data? {
        let defaults = UserDefaults.standard
        switch legacy {
        case .defaultsData(let k):
            return defaults.data(forKey: k)
        case .defaultsStringArray(let k):
            guard let list = defaults.stringArray(forKey: k) else { return nil }
            return try? JSONEncoder().encode(list)
        case .defaultsBoolDictionary(let k):
            guard let dict = defaults.dictionary(forKey: k) as? [String: Bool] else { return nil }
            return try? JSONEncoder().encode(dict)
        case .file(let path):
            return try? Data(contentsOf: Self.appSupport.appendingPathComponent(path))
        case nil:
            return nil
        }
    }

    private func legacyPresent(_ legacy: StoreKey.Legacy?) -> Bool {
        let defaults = UserDefaults.standard
        switch legacy {
        case .defaultsData(let k), .defaultsStringArray(let k), .defaultsBoolDictionary(let k):
            return defaults.object(forKey: k) != nil
        case .file(let path):
            return fm.fileExists(atPath: Self.appSupport.appendingPathComponent(path).path)
        case nil:
            return false
        }
    }

    // MARK: Status / maintenance

    public func status(_ keys: [StoreKey] = StoreKey.all) -> [Status] {
        lock.lock(); let m = meta; lock.unlock()
        return keys.map {
            Status(key: $0, meta: m[$0.name], fileExists: fm.fileExists(atPath: fileURL($0.name).path),
                   legacyPresent: legacyPresent($0.legacy))
        }
    }

    /// Messages about restores, unreadable files and failed writes (newest last).
    public var issues: [String] {
        lock.lock(); defer { lock.unlock() }
        return issueLog
    }

    private func note(_ message: String) {
        lock.lock()
        issueLog.append(message)
        if issueLog.count > 50 { issueLog.removeFirst(issueLog.count - 50) }
        lock.unlock()
        #if DEBUG
        print("[GrimStore] \(message)")
        #endif
    }

    /// Deletes the pre-GrimStore copies of collections that now have their own file. Returns how many.
    @discardableResult
    public func removeLegacyCopies(_ keys: [StoreKey] = StoreKey.all) -> Int {
        flush()
        var removed = 0
        for key in keys where fm.fileExists(atPath: fileURL(key.name).path) && legacyPresent(key.legacy) {
            switch key.legacy {
            case .defaultsData(let k), .defaultsStringArray(let k), .defaultsBoolDictionary(let k):
                UserDefaults.standard.removeObject(forKey: k)
            case .file(let path):
                try? fm.removeItem(at: Self.appSupport.appendingPathComponent(path))
            case nil:
                continue
            }
            removed += 1
        }
        return removed
    }

    /// Size of everything in the store folder (current files, .bak, kept corrupt copies).
    public func totalBytes() -> Int {
        let items = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return items.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: Backup / restore

    private struct Backup: Codable {
        struct Entry: Codable { var version: Int; var data: Data }
        var format: Int
        var created: Date
        var app: String
        var collections: [String: Entry]
    }

    /// Writes one backup file (every collection with `inBackup`) to a temporary folder and returns its URL.
    public func exportBackup(_ keys: [StoreKey] = StoreKey.all) throws -> URL {
        flush()
        var entries: [String: Backup.Entry] = [:]
        for key in keys where key.inBackup {
            if let d = data(for: key) { entries[key.name] = Backup.Entry(version: key.version, data: d) }
        }
        guard !entries.isEmpty else { throw StoreError.emptyBackup }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let backup = Backup(format: Self.backupFormat, created: Date(), app: "Grim \(version)", collections: entries)
        let day = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        let url = fm.temporaryDirectory.appendingPathComponent("Grim-Backup-\(day).json")
        try JSONEncoder().encode(backup).write(to: url, options: .atomic)
        return url
    }

    /// Checks a backup file and stages it. It is applied at the NEXT launch, before any data is loaded, so
    /// nothing running now can overwrite it. Returns the titles of the collections it will restore.
    public func stageRestore(from url: URL) throws -> [String] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard let backup = try? JSONDecoder().decode(Backup.self, from: data) else { throw StoreError.notABackup }
        guard backup.format <= Self.backupFormat else { throw StoreError.newerBackup(backup.format) }
        let known = StoreKey.all.filter { $0.inBackup && backup.collections[$0.name] != nil }
        guard !known.isEmpty else { throw StoreError.emptyBackup }
        try data.write(to: pendingRestoreURL, options: [.atomic, Self.protection])
        return known.map(\.title)
    }

    public var hasPendingRestore: Bool { fm.fileExists(atPath: pendingRestoreURL.path) }

    public func cancelPendingRestore() { try? fm.removeItem(at: pendingRestoreURL) }

    /// Runs in `init`. Each current file is kept as `<name>.pre-restore.json` before being replaced.
    private func applyPendingRestore() {
        guard let data = try? Data(contentsOf: pendingRestoreURL) else { return }
        defer { try? fm.removeItem(at: pendingRestoreURL) }
        guard let backup = try? JSONDecoder().decode(Backup.self, from: data) else {
            note("The staged backup couldn't be read; nothing was restored.")
            return
        }
        let now = Date()
        for key in StoreKey.all where key.inBackup {
            guard let entry = backup.collections[key.name] else { continue }
            let url = fileURL(key.name)
            let keep = directory.appendingPathComponent("\(key.name).pre-restore.json")
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: keep)
                try? fm.copyItem(at: url, to: keep)
            }
            do {
                try writeFile(entry.data, name: key.name)
                meta[key.name] = Meta(version: entry.version, lastWrite: now, bytes: entry.data.count,
                                      migratedAt: meta[key.name]?.migratedAt, restoredAt: now, corruptCopies: 0)
                metaDirty = true
            } catch {
                note("\(key.title): couldn't be restored (\(error.localizedDescription)).")
            }
        }
        writeMetaIfDirty()
        note("Backup from \(backup.app) restored.")
    }

    // MARK: Lifecycle

    private func observeLifecycle() {
        let nc = NotificationCenter.default
        _ = nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self.inBackground = true; self.lock.unlock()
            self.flush()
        }
        _ = nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self.inBackground = false; self.lock.unlock()
        }
        _ = nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.flush()
        }
    }
}
