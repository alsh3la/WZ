//
//  GoogleDriveSync.swift
//  Drive sync for Bookmarks, History, Profile image, Background image, User name, RSS feeds.
//  Layout on Drive:  /root/Sync/<Target Folder>/<file>
//

import SwiftUI
import Combine

// MARK: - Targets

enum DriveSyncTarget: String, CaseIterable, Identifiable {
    case bookmarks, history, profileImage, backgroundImage, userName, rssFeeds, watchHistory, streamAddons, streamContinue, countdowns, rscod, musicPlaylists, titleBar
    var id: String { rawValue }

    var folder: String {
        switch self {
        case .titleBar: return "Title Bar"
        case .watchHistory: return "Watch History"
        case .streamAddons: return "Stream Add-ons"
        case .streamContinue: return "Stream Continue Watching"
        case .countdowns: return "Other"
        case .rscod: return "Other"
        case .musicPlaylists: return "Music Playlists"
        case .rssFeeds: return "RSS Feeds"
        case .bookmarks: return "Bookmarks"
        case .history: return "History"
        case .profileImage: return "Profile Image"
        case .backgroundImage: return "Background Image"
        case .userName: return "User Name"
        }
    }
    var fileName: String {
        switch self {
        case .titleBar: return "titlebar-config.json"
        case .watchHistory: return "watch-history.json"
        case .streamAddons: return "stream-addons.json"
        case .streamContinue: return "stream-continue.json"
        case .countdowns: return "countdowns.json"
        case .rscod: return "rscod-lists.json"
        case .musicPlaylists: return "music-playlists.json"
        case .rssFeeds: return "rss-feeds.json"
        case .bookmarks: return "bookmarks.json"
        case .history: return "history.json"
        case .profileImage: return "profile.jpg"
        case .backgroundImage: return "background.jpg"
        case .userName: return "username.txt"
        }
    }
    var mime: String {
        switch self {
        case .watchHistory, .streamAddons, .streamContinue, .countdowns, .rscod, .musicPlaylists: return "application/json"
        case .bookmarks, .history, .rssFeeds, .titleBar: return "application/json"
        case .profileImage, .backgroundImage: return "image/jpeg"
        case .userName: return "text/plain"
        }
    }
    var title: String {
        switch self {
        case .titleBar: return "Title Bar"
        case .watchHistory: return "Watch History"
        case .streamAddons: return "Stream Add-ons"
        case .streamContinue: return "Stream Continue Watching"
        case .countdowns: return "Other"
        case .rscod: return "RS COD"
        case .musicPlaylists: return "Music Playlists"
        case .rssFeeds: return "RSS Feeds"
        case .bookmarks: return "Bookmarks"
        case .history: return "History"
        case .profileImage: return "Profile Image"
        case .backgroundImage: return "Background Image"
        case .userName: return "User Name"
        }
    }
    var icon: String {
        switch self {
        case .titleBar: return "rectangle.topthird.inset.filled"
        case .watchHistory: return "play.rectangle.on.rectangle"
        case .streamAddons: return "puzzlepiece.extension"
        case .streamContinue: return "play.circle"
        case .countdowns: return "timer"
        case .rscod: return "checklist"
        case .musicPlaylists: return "music.note.list"
        case .rssFeeds: return "dot.radiowaves.left.and.right"
        case .bookmarks: return "bookmark"
        case .history: return "clock.arrow.circlepath"
        case .profileImage: return "person.crop.circle"
        case .backgroundImage: return "photo"
        case .userName: return "textformat"
        }
    }
    var drivePath: String { "/root/Sync/\(folder)" }
}

// MARK: - Hooks for stores outside AppSettingsStore
//
// Bookmarks/History are wired to BrowserSettingsStore.shared automatically
// (see DriveSyncEngine.installDefaultHooks). Override here if needed.

enum DriveSyncHooks {
    @MainActor static var exportBookmarks: (() async throws -> Data)?
    @MainActor static var importBookmarks: ((Data) async throws -> Void)?
    @MainActor static var exportHistory: (() async throws -> Data)?
    @MainActor static var importHistory: ((Data) async throws -> Void)?
}

enum DriveSyncError: LocalizedError {
    case nothingToUpload(String)
    case nothingOnDrive(String)
    case notWired(String)
    var errorDescription: String? {
        switch self {
        case .nothingToUpload(let t): return "\(t): nothing to upload."
        case .nothingOnDrive(let t): return "\(t): nothing on Drive yet."
        case .notWired(let t): return "\(t): sync hooks not connected (see DriveSyncHooks)."
        }
    }
}

// MARK: - RS COD lists <-> Drive ("Other" folder)

extension Notification.Name {
    /// Posted after a Drive download changed the saved RS COD lists (RScod screen reloads).
    static let rscodListsChanged = Notification.Name("RSCodListsChanged")
}

enum RSCodDriveSync {
    private static let listsKey = "RSCodLists"                 // same key RSCodViewController saves to
    private static let taskSyncListName = "📋 TASK Sync"        // Mac-owned list: never sent to Drive

    private static func localLists() throws -> [CODList] {
        guard let raw = UserDefaults.standard.data(forKey: listsKey) else { return [] }
        return try JSONDecoder().decode([CODList].self, from: raw)
    }

    static func exportLists(title: String) throws -> Data {
        let lists = try localLists().filter { $0.name != taskSyncListName }
        guard !lists.isEmpty else { throw DriveSyncError.nothingToUpload(title) }
        return try JSONEncoder().encode(lists)
    }

    /// Union with the Drive copy. Lists/categories match by id or name (case-insensitive),
    /// items by id or name. Local wins on conflict; nothing local is lost.
    static func mergeLists(_ data: Data) throws {
        let remote = try JSONDecoder().decode([CODList].self, from: data).filter { $0.name != taskSyncListName }
        var local = try localLists()
        func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

        for r in remote {
            guard let li = local.firstIndex(where: { $0.id == r.id || same($0.name, r.name) }) else {
                local.append(r); continue
            }
            for rc in r.categories {
                guard let ci = local[li].categories.firstIndex(where: { $0.id == rc.id || same($0.name, rc.name) }) else {
                    local[li].categories.append(rc); continue
                }
                var ids = Set(local[li].categories[ci].items.map(\.id))
                var names = Set(local[li].categories[ci].items.map { $0.name.lowercased() })
                for it in rc.items where !ids.contains(it.id) && !names.contains(it.name.lowercased()) {
                    local[li].categories[ci].items.append(it)
                    ids.insert(it.id); names.insert(it.name.lowercased())
                }
            }
        }
        UserDefaults.standard.set(try JSONEncoder().encode(local), forKey: listsKey)
        NotificationCenter.default.post(name: .rscodListsChanged, object: nil)
    }
}

// MARK: - Drive helpers (upsert + path)

extension GoogleDriveAPI {
    private static let v3 = "https://www.googleapis.com/drive/v3"

    private static func authed(_ url: URL) async throws -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue("Bearer \(try await GoogleAuth.shared.validToken())", forHTTPHeaderField: "Authorization")
        return r
    }

    private static func ok(_ resp: URLResponse, _ data: Data) throws {
        guard let http = resp as? HTTPURLResponse else { throw GoogleAuthError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            var msg = "Drive error (HTTP \(http.statusCode))"
            if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let e = o["error"] as? [String: Any], let m = e["message"] as? String { msg = m }
            throw GoogleAuthError.server(msg)
        }
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
    }

    static func findChild(name: String, parent: String, folder: Bool) async throws -> String? {
        struct Page: Decodable { struct F: Decodable { let id: String }; let files: [F] }
        var q = "name = '\(esc(name))' and '\(parent)' in parents and trashed = false"
        q += folder ? " and mimeType = 'application/vnd.google-apps.folder'"
                    : " and mimeType != 'application/vnd.google-apps.folder'"
        var c = URLComponents(string: v3 + "/files")!
        c.queryItems = [
            .init(name: "q", value: q),
            .init(name: "fields", value: "files(id)"),
            .init(name: "pageSize", value: "1"),
            .init(name: "supportsAllDrives", value: "true"),
            .init(name: "includeItemsFromAllDrives", value: "true")
        ]
        let (data, resp) = try await URLSession.shared.data(for: try await authed(c.url!))
        try ok(resp, data)
        return try JSONDecoder().decode(Page.self, from: data).files.first?.id
    }

    static func ensureFolder(name: String, parent: String) async throws -> String {
        if let id = try await findChild(name: name, parent: parent, folder: true) { return id }
        return try await createFolder(name: name, parent: parent)
    }

    /// Creates or overwrites `name` in `parent` (no duplicates).
    static func putFile(name: String, data: Data, mime: String, parent: String) async throws {
        if let id = try await findChild(name: name, parent: parent, folder: false) {
            let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files/\(id)?uploadType=media&supportsAllDrives=true")!
            var r = try await authed(url)
            r.httpMethod = "PATCH"
            r.setValue(mime, forHTTPHeaderField: "Content-Type")
            let (d, resp) = try await URLSession.shared.upload(for: r, from: data)
            try ok(resp, d)
            return
        }
        let boundary = "sync-\(UUID().uuidString)"
        let meta = try JSONSerialization.data(withJSONObject: ["name": name, "parents": [parent]])
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(meta)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: \(mime)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--".utf8))
        let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&supportsAllDrives=true")!
        var r = try await authed(url)
        r.httpMethod = "POST"
        r.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (d, resp) = try await URLSession.shared.upload(for: r, from: body)
        try ok(resp, d)
    }

    static func getFile(name: String, parent: String) async throws -> Data? {
        guard let id = try await findChild(name: name, parent: parent, folder: false) else { return nil }
        var c = URLComponents(string: v3 + "/files/\(id)")!
        c.queryItems = [.init(name: "alt", value: "media"), .init(name: "supportsAllDrives", value: "true")]
        let (data, resp) = try await URLSession.shared.data(for: try await authed(c.url!))
        try ok(resp, data)
        return data
    }
}

// MARK: - Merge helpers

extension Array where Element == BookmarkNode {
    /// Union with `remote`. Folders match by title (case-insensitive) and merge
    /// recursively; bookmarks match by URL within the same folder. Local wins on conflict.
    func merged(with remote: [BookmarkNode]) -> [BookmarkNode] {
        var result = self
        for r in remote {
            if r.isFolder {
                if let i = result.firstIndex(where: {
                    $0.isFolder && $0.title.caseInsensitiveCompare(r.title) == .orderedSame
                }) {
                    result[i].children = result[i].children.merged(with: r.children)
                } else {
                    result.append(r)
                }
            } else if let url = r.url, !result.contains(where: { $0.url == url }) {
                result.append(r)
            }
        }
        return result
    }
}

extension Array where Element == CountdownEvent {
    /// Union with `remote`, matching by id, or by title + target second (calendar imports get
    /// a fresh UUID on every device). Local wins on conflict.
    func merged(with remote: [CountdownEvent]) -> [CountdownEvent] {
        func key(_ e: CountdownEvent) -> String {
            "\(e.title.lowercased())|\(Int(e.targetDate.timeIntervalSince1970))"
        }
        var ids = Set(map(\.id))
        var keys = Set(map(key))
        var result = self
        for r in remote where !ids.contains(r.id) && !keys.contains(key(r)) {
            result.append(r)
            ids.insert(r.id)
            keys.insert(key(r))
        }
        return result
    }
}

extension BrowserSettingsStore {
    /// Union by id and by (url, visit second), newest first, capped at 500.
    func mergeHistory(_ remote: [BrowserHistoryEntry]) {
        func key(_ e: BrowserHistoryEntry) -> String { "\(e.url.absoluteString)|\(Int(e.visitedAt.timeIntervalSince1970))" }
        var ids = Set(history.map(\.id))
        var keys = Set(history.map(key))
        var all = history
        for e in remote where !ids.contains(e.id) && !keys.contains(key(e)) {
            all.append(e)
            ids.insert(e.id)
            keys.insert(key(e))
        }
        all.sort { $0.visitedAt > $1.visitedAt }
        history = Array(all.prefix(500))
    }
}

// MARK: - Engine

@MainActor
final class DriveSyncEngine: ObservableObject {
    static let shared = DriveSyncEngine()

    @Published private(set) var enabled: Set<DriveSyncTarget>
    @Published private(set) var status: [DriveSyncTarget: String] = [:]
    @Published private(set) var busy = false
    @Published private(set) var autoSyncEnabled: Bool
    @Published private(set) var lastSync: Date?
    @Published private(set) var autoStatus: String?

    private let store = AppSettingsStore.shared
    private let defaultsKey = "DriveSync.enabledTargets"
    private let autoKey = "DriveSync.autoSync24h"
    private let lastSyncKey = "DriveSync.lastSync"
    private let interval: TimeInterval = 24 * 60 * 60
    private var syncFolderID: String?
    private var historyCancellable: AnyCancellable?
    private var streamCancellable: AnyCancellable?
    private var playlistsCancellable: AnyCancellable?

    private init() {
        Self.installDefaultHooks()
        autoSyncEnabled = UserDefaults.standard.bool(forKey: autoKey)
        lastSync = UserDefaults.standard.object(forKey: lastSyncKey) as? Date
        if let raw = UserDefaults.standard.stringArray(forKey: defaultsKey) {
            enabled = Set(raw.compactMap(DriveSyncTarget.init(rawValue:)))
        } else {
            enabled = Set(DriveSyncTarget.allCases)
        }
        // Existing installs saved their list before Watch History existed: switch it on once.
        if !UserDefaults.standard.bool(forKey: "DriveSync.watchHistoryAdded") {
            UserDefaults.standard.set(true, forKey: "DriveSync.watchHistoryAdded")
            enabled.insert(.watchHistory)
            UserDefaults.standard.set(enabled.map(\.rawValue), forKey: defaultsKey)
        }
        // Existing installs: switch the two stream targets on once.
        if !UserDefaults.standard.bool(forKey: "DriveSync.streamTargetsAdded") {
            UserDefaults.standard.set(true, forKey: "DriveSync.streamTargetsAdded")
            enabled.insert(.streamAddons)
            enabled.insert(.streamContinue)
            UserDefaults.standard.set(enabled.map(\.rawValue), forKey: defaultsKey)
        }
        // Existing installs: switch Countdowns ("Other") on once.
        if !UserDefaults.standard.bool(forKey: "DriveSync.countdownsAdded") {
            UserDefaults.standard.set(true, forKey: "DriveSync.countdownsAdded")
            enabled.insert(.countdowns)
            UserDefaults.standard.set(enabled.map(\.rawValue), forKey: defaultsKey)
        }
        // Existing installs: switch RS COD ("Other" folder) on once.
        if !UserDefaults.standard.bool(forKey: "DriveSync.rscodAdded") {
            UserDefaults.standard.set(true, forKey: "DriveSync.rscodAdded")
            enabled.insert(.rscod)
            UserDefaults.standard.set(enabled.map(\.rawValue), forKey: defaultsKey)
        }
        // Existing installs: switch Music Playlists on once.
        if !UserDefaults.standard.bool(forKey: "DriveSync.musicPlaylistsAdded") {
            UserDefaults.standard.set(true, forKey: "DriveSync.musicPlaylistsAdded")
            enabled.insert(.musicPlaylists)
            UserDefaults.standard.set(enabled.map(\.rawValue), forKey: defaultsKey)
        }
        // Existing installs: switch Title Bar (style, icons, centre button, page names) on once.
        if !UserDefaults.standard.bool(forKey: "DriveSync.titleBarAdded") {
            UserDefaults.standard.set(true, forKey: "DriveSync.titleBarAdded")
            enabled.insert(.titleBar)
            UserDefaults.standard.set(enabled.map(\.rawValue), forKey: defaultsKey)
        }
        // Playlists created / edited: back up ~1 min later.
        playlistsCancellable = MusicPlaylistStore.shared.$playlists
            .dropFirst()
            .debounce(for: .seconds(60), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in Task { await self?.syncMusicPlaylistsInBackground() } }
        // Stream player closed / add-ons changed: back up ~1 min later.
        streamCancellable = NotificationCenter.default.publisher(for: .streamSyncDirty)
            .debounce(for: .seconds(60), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in Task { await self?.syncStreamInBackground() } }
        // Back up watch progress ~1 min after playback activity stops (not only every 24 h).
        historyCancellable = PlaybackProgressStore.shared.$revision
            .dropFirst()
            .debounce(for: .seconds(60), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in Task { await self?.syncWatchHistoryInBackground() } }
    }

    /// Pull (merge) + push for Watch History only. Silent unless it fails.
    private func syncWatchHistoryInBackground() async {
        guard autoSyncEnabled, enabled.contains(.watchHistory), !busy,
              GoogleAuth.shared.isSignedIn else { return }
        busy = true
        defer { busy = false }
        do { try await autoSyncTarget(.watchHistory) }
        catch { status[.watchHistory] = error.localizedDescription }
    }

    /// Pull (merge) + push for Music Playlists only. Silent unless it fails.
    private func syncMusicPlaylistsInBackground() async {
        guard autoSyncEnabled, enabled.contains(.musicPlaylists), !busy,
              GoogleAuth.shared.isSignedIn else { return }
        busy = true
        defer { busy = false }
        do { try await autoSyncTarget(.musicPlaylists) }
        catch { status[.musicPlaylists] = error.localizedDescription }
    }

    /// Pull (merge) + push for the stream add-ons and stream Continue Watching. Silent unless it fails.
    private func syncStreamInBackground() async {
        guard autoSyncEnabled, !busy, GoogleAuth.shared.isSignedIn else { return }
        busy = true
        defer { busy = false }
        for t in [DriveSyncTarget.streamAddons, .streamContinue] where enabled.contains(t) {
            do { try await autoSyncTarget(t) }
            catch { status[t] = error.localizedDescription }
        }
    }

    /// Bookmarks (full folder tree) and history <-> BrowserSettingsStore.
    /// Download MERGES the Drive copy into local data (nothing local is lost).
    private static func installDefaultHooks() {
        DriveSyncHooks.exportBookmarks = { try JSONEncoder().encode(BrowserSettingsStore.shared.bookmarks) }
        DriveSyncHooks.importBookmarks = { data in
            let remote = try JSONDecoder().decode([BookmarkNode].self, from: data)
            let store = BrowserSettingsStore.shared
            store.bookmarks = store.bookmarks.merged(with: remote)
        }
        DriveSyncHooks.exportHistory = { try JSONEncoder().encode(BrowserSettingsStore.shared.history) }
        DriveSyncHooks.importHistory = { data in
            let remote = try JSONDecoder().decode([BrowserHistoryEntry].self, from: data)
            BrowserSettingsStore.shared.mergeHistory(remote)
        }
    }

    func setEnabled(_ t: DriveSyncTarget, _ on: Bool) {
        if on { enabled.insert(t) } else { enabled.remove(t) }
        UserDefaults.standard.set(enabled.map(\.rawValue), forKey: defaultsKey)
    }

    // MARK: Auto sync (every 24 h)

    func setAutoSync(_ on: Bool) {
        autoSyncEnabled = on
        UserDefaults.standard.set(on, forKey: autoKey)
        if on { Task { await autoSyncIfDue(force: true) } }
    }

    /// Call on launch / foreground. Runs only if enabled, signed in, and 24 h have passed.
    func autoSyncIfDue(force: Bool = false) async {
        guard autoSyncEnabled, !busy, GoogleAuth.shared.isSignedIn else { return }
        if !force, let last = lastSync, Date().timeIntervalSince(last) < interval { return }
        busy = true
        defer { busy = false }
        autoStatus = "Syncing…"
        var failed: [String] = []
        for t in DriveSyncTarget.allCases where enabled.contains(t) {
            do { try await autoSyncTarget(t) } catch { failed.append(t.title) }
        }
        if failed.isEmpty {
            let now = Date()
            lastSync = now
            UserDefaults.standard.set(now, forKey: lastSyncKey)
            autoStatus = nil
        } else {
            autoStatus = "Failed: " + failed.joined(separator: ", ")
        }
    }

    /// One-line status for the Profile box.
    var autoSummary: String {
        if !GoogleAuth.shared.isSignedIn { return "Sign in under Google Drive Sync" }
        if busy { return autoStatus ?? "Syncing…" }
        if let autoStatus { return autoStatus }
        if let lastSync { return "Last synced " + lastSync.formatted(date: .abbreviated, time: .shortened) }
        return autoSyncEnabled ? "Not synced yet" : "Off"
    }

    var autoFailed: Bool { autoStatus?.hasPrefix("Failed") == true }

    /// Merge targets: pull (merge) then push. Single-value targets: push if local has
    /// a value, otherwise pull. Never overwrites local data with an older Drive copy.
    private func autoSyncTarget(_ t: DriveSyncTarget) async throws {
        func tolerantPull() async throws {
            do { try await pull(t) } catch DriveSyncError.nothingOnDrive(_) {}
        }
        switch t {
        case .streamContinue:
            // Upload only: never pull / merge other devices' Continue Watching in the background.
            // (Manual "Download from Drive" in the row menu still works.)
            try await push(t)
        case .bookmarks, .history, .rssFeeds, .watchHistory, .streamAddons, .countdowns, .rscod, .musicPlaylists:
            try await tolerantPull()
            try await push(t)
        case .titleBar:
            // Single value: a customised bar goes up, a still-default one pulls from Drive.
            if TitleBarSettings.shared.config == TitleBarConfig() { try await tolerantPull() } else { try await push(t) }
        case .userName:
            if store.userName.isEmpty { try await tolerantPull() } else { try await push(t) }
        case .profileImage:
            if store.profileImage == nil { try await tolerantPull() } else { try await push(t) }
        case .backgroundImage:
            if store.backgroundImage == nil { try await tolerantPull() } else { try await push(t) }
        }
    }

    // MARK: Public

    func syncAll(upload: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        for t in DriveSyncTarget.allCases where enabled.contains(t) { await run(t, upload: upload) }
    }

    func sync(_ t: DriveSyncTarget, upload: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        await run(t, upload: upload)
    }

    // MARK: Internals

    private func run(_ t: DriveSyncTarget, upload: Bool) async {
        status[t] = upload ? "Uploading…" : "Downloading…"
        do {
            if upload { try await push(t) } else { try await pull(t, force: true) }
            let time = Date().formatted(date: .omitted, time: .shortened)
            status[t] = (upload ? "Uploaded " : "Downloaded ") + time
            if !upload, let note = StreamDriveSync.takeNote(t) { status[t] = note + " · " + time }
        } catch {
            status[t] = error.localizedDescription
        }
    }

    private func targetFolder(_ t: DriveSyncTarget) async throws -> String {
        if syncFolderID == nil {
            syncFolderID = try await GoogleDriveAPI.ensureFolder(name: "Sync", parent: "root")
        }
        return try await GoogleDriveAPI.ensureFolder(name: t.folder, parent: syncFolderID!)
    }

    private func payload(_ t: DriveSyncTarget) async throws -> Data {
        switch t {
        case .watchHistory:
            return try PlaybackProgressStore.shared.exportHistory()
        case .streamAddons:
            return try await StreamDriveSync.exportAddons()
        case .streamContinue:
            throw DriveSyncError.notWired(t.title)   // per-device files: handled in push()
        case .countdowns:
            let events = CountdownView.loadEvents()
            guard !events.isEmpty else { throw DriveSyncError.nothingToUpload(t.title) }
            return try JSONEncoder().encode(events)
        case .rscod:
            return try RSCodDriveSync.exportLists(title: t.title)
        case .musicPlaylists:
            guard !MusicPlaylistStore.shared.playlists.isEmpty else { throw DriveSyncError.nothingToUpload(t.title) }
            return try MusicPlaylistStore.shared.exportData()
        case .titleBar:
            return try JSONEncoder().encode(TitleBarSettings.shared.config)
        case .userName:
            let n = store.userName
            guard !n.isEmpty else { throw DriveSyncError.nothingToUpload(t.title) }
            return Data(n.utf8)
        case .profileImage:
            guard let d = store.profileImage?.jpegData(compressionQuality: 0.9) else { throw DriveSyncError.nothingToUpload(t.title) }
            return d
        case .backgroundImage:
            guard let d = store.backgroundImage?.jpegData(compressionQuality: 0.9) else { throw DriveSyncError.nothingToUpload(t.title) }
            return d
        case .rssFeeds:
            guard !RSSFeedEngine.shared.feeds.isEmpty else { throw DriveSyncError.nothingToUpload(t.title) }
            return try RSSFeedEngine.shared.exportFeedsData()
        case .bookmarks:
            guard let hook = DriveSyncHooks.exportBookmarks else { throw DriveSyncError.notWired(t.title) }
            return try await hook()
        case .history:
            guard let hook = DriveSyncHooks.exportHistory else { throw DriveSyncError.notWired(t.title) }
            return try await hook()
        }
    }

    private func push(_ t: DriveSyncTarget) async throws {
        let folder = try await targetFolder(t)
        if t == .streamContinue {
            try await StreamDriveSync.pushContinue(folder: folder)
            return
        }
        let data = try await payload(t)
        try await GoogleDriveAPI.putFile(name: t.fileName, data: data, mime: t.mime, parent: folder)
    }

    /// `force`: manual Download, re-asks about files you already skipped.
    private func pull(_ t: DriveSyncTarget, force: Bool = false) async throws {
        let folder = try await targetFolder(t)
        if t == .streamContinue {
            // Other devices' files go to an approval alert (StreamSyncCoordinator).
            try await StreamDriveSync.pullContinue(folder: folder, force: force)
            return
        }
        guard let data = try await GoogleDriveAPI.getFile(name: t.fileName, parent: folder) else {
            throw DriveSyncError.nothingOnDrive(t.title)
        }
        switch t {
        case .watchHistory:
            try PlaybackProgressStore.shared.mergeHistory(data)
        case .streamAddons:
            try await StreamDriveSync.mergeAddons(data)
        case .streamContinue:
            break   // handled above
        case .countdowns:
            let remote = try JSONDecoder().decode([CountdownEvent].self, from: data)
            let merged = CountdownView.loadEvents().merged(with: remote)
            CountdownView.saveEvents(merged)
            NotificationManager.rescheduleAll(merged)
        case .rscod:
            try RSCodDriveSync.mergeLists(data)
        case .musicPlaylists:
            try MusicPlaylistStore.shared.merge(from: data)
        case .titleBar:
            let remote = try JSONDecoder().decode(TitleBarConfig.self, from: data)
            TitleBarSettings.shared.update { $0 = remote }
        case .userName:
            store.setUserName(String(decoding: data, as: UTF8.self))
        case .profileImage:
            guard let img = UIImage(data: data) else { throw SettingsImportError.invalidImageData }
            store.setProfileImage(img)
        case .backgroundImage:
            guard let img = UIImage(data: data) else { throw SettingsImportError.invalidImageData }
            store.setBackgroundImage(img)
        case .rssFeeds:
            try await RSSFeedEngine.shared.mergeFeeds(from: data)
        case .bookmarks:
            guard let hook = DriveSyncHooks.importBookmarks else { throw DriveSyncError.notWired(t.title) }
            try await hook(data)
        case .history:
            guard let hook = DriveSyncHooks.importHistory else { throw DriveSyncError.notWired(t.title) }
            try await hook(data)
        }
    }
}

// MARK: - View

struct DriveSyncView: View {
    @ObservedObject var settingsStore: AppSettingsStore
    var onChanged: () -> Void = {}

    @ObservedObject private var engine = DriveSyncEngine.shared
    @ObservedObject private var auth = GoogleAuth.shared
    @Environment(\.menuTokens) private var tokens
    @Environment(\.streamBottomInset) private var bottomInset   // floating tab bar height

    @State private var signingIn = false
    @State private var errorText: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                header
                accountSection
                if auth.isSignedIn {
                    targetsSection
                    actionsSection
                }
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24 + bottomInset)   // last row scrolls clear of the tab bar
        }
        .menuScreenBackground(image: nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Error", isPresented: Binding(get: { errorText != nil },
                                             set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorText ?? "") }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("CLOUD · GOOGLE DRIVE")
                .font(tokens.typography.eyebrow)
                .tracking(tokens.typography.eyebrowTracking)
                .foregroundStyle(LinearGradient(colors: tokens.colors.eyebrowGradient,
                                                startPoint: .leading, endPoint: .trailing))
            Text("Drive Sync")
                .font(tokens.typography.largeTitle)
                .foregroundColor(tokens.colors.textPrimary)
        }
        .padding(.top, 4)
    }

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Account").menuSectionHeaderStyle()
            MenuGroupedSection {
                if auth.isSignedIn {
                    HStack {
                        Text(auth.email ?? "Signed in")
                            .font(tokens.typography.title)
                            .foregroundColor(tokens.colors.textPrimary)
                        Spacer()
                        Button("Sign Out", role: .destructive) { auth.signOut() }
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.destructive)
                    }
                    .padding(.vertical, tokens.spacing.rowVerticalPadding)
                    .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
                } else {
                    Button {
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
                            if signingIn { ProgressView() }
                            Text("Sign in with Google")
                                .font(tokens.typography.title)
                                .foregroundColor(tokens.colors.accent)
                            Spacer()
                        }
                        .padding(.vertical, tokens.spacing.rowVerticalPadding)
                        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
                    }
                    .buttonStyle(PressableRowStyle())
                    .disabled(signingIn)
                }
            }
        }
    }

    private var targetsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sync List").menuSectionHeaderStyle()
            MenuGroupedSection {
                ForEach(Array(DriveSyncTarget.allCases.enumerated()), id: \.element.id) { i, t in
                    targetRow(t)
                    if i < DriveSyncTarget.allCases.count - 1 { MenuRowDivider() }
                }
            }
        }
    }

    private func targetRow(_ t: DriveSyncTarget) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                    .fill(tokens.colors.accents.blue.background)
                    .frame(width: 32, height: 32)
                Image(systemName: t.icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(tokens.colors.accents.blue.foreground)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(t.title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                Text(engine.status[t] ?? t.drivePath)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Menu {
                Button { run(t, upload: true) } label: { Label("Upload to Drive", systemImage: "arrow.up.circle") }
                Button { run(t, upload: false) } label: { Label("Download from Drive", systemImage: "arrow.down.circle") }
                if t == .streamContinue {
                    Button {
                        StreamDriveSync.resetPushState()
                        run(t, upload: true)
                    } label: { Label("Re-upload Everything", systemImage: "arrow.triangle.2.circlepath") }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18))
                    .foregroundColor(tokens.colors.accent)
            }
            .disabled(engine.busy)
            Toggle("", isOn: Binding(get: { engine.enabled.contains(t) },
                                     set: { engine.setEnabled(t, $0) }))
                .labelsHidden()
                .tint(tokens.colors.accent)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
    }

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sync Enabled").menuSectionHeaderStyle()
            MenuGroupedSection {
                Button { runAll(upload: true) } label: {
                    SettingsRow(icon: "arrow.up.circle", title: "Upload All",
                                subtitle: "Overwrite Drive with this device")
                }
                .buttonStyle(PressableRowStyle())
                MenuRowDivider()
                Button { runAll(upload: false) } label: {
                    SettingsRow(icon: "arrow.down.circle", title: "Download All",
                                subtitle: "Merge bookmarks, history & playlists, replace the rest")
                }
                .buttonStyle(PressableRowStyle())
            }
            .disabled(engine.busy)

            if engine.busy {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Working…").font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                }
                .padding(.top, 6)
            }
        }
    }

    private func run(_ t: DriveSyncTarget, upload: Bool) {
        Task { await engine.sync(t, upload: upload); onChanged() }
    }

    private func runAll(upload: Bool) {
        Task { await engine.syncAll(upload: upload); onChanged() }
    }
}
