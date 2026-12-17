//
//  JellyfinCredentials.swift
//  RS Infinity
//
//  Created by rs on 16/06/2026.
//


//
//  JellyfinClient.swift
//  RS Infinity
//
//  Lightweight async/await Jellyfin client.
//  ─────────────────────────────────────────────────────────────────────────────
//  Scope
//  ├── JellyfinCredentials   – persisted server URL + auth token
//  ├── JellyfinClient        – all HTTP calls (auth, library, stream URL)
//  ├── JellyfinItem          – decoded media item (incl. UserData / watch state)
//  └── JellyfinConnectionSheet – UIViewController: connect / disconnect UI


import UIKit

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinCredentials
// MARK: - ═════════════════════════════════════════════════════════════════════

struct JellyfinCredentials: Codable, Identifiable {
    var serverURL:  String   // e.g. "http://192.168.100.10:8096"
    var userId:     String
    var token:      String   // sent as Token="…" in the Authorization header
    var username:   String
    var serverName: String

    /// A display-safe label that never leaks the raw IP.
    /// Jellyfin rarely returns a real ServerName — it usually falls back to
    /// the base URL string, so we detect that and substitute a generic label.
    var maskedName: String {
        // serverName == base URL when Jellyfin didn't return a real name
        if serverName.hasPrefix("http") || serverName.hasPrefix("HTTP") {
            return "Jellyfin Server"
        }
        return serverName
    }

    /// One account = one user on one server.
    var id: String { "\(serverURL.lowercased())|\(userId)" }

    /// Just the host + port, e.g. "192.168.100.10:8096" — used for the
    /// "revealed" state of the Hide/Show IP toggle.
    var hostDisplay: String {
        guard let parsed = URL(string: serverURL), let host = parsed.host else {
            return serverURL
        }
        if let port = parsed.port { return "\(host):\(port)" }
        return host
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinItem
// MARK: - ═════════════════════════════════════════════════════════════════════

struct JellyfinItem: Identifiable {
    let id:            String
    let name:          String
    let type:          String        // "Movie", "Series", "Episode", "Season" …
    let seriesName:    String?
    let indexNumber:   Int?          // episode number
    let parentIndexNumber: Int?      // season number
    let overview:      String?
    let year:          Int?
    let runtimeTicks:  Int64?        // 10 000 000 ticks = 1 second
    let communityRating: Double?
    let primaryImageTag: String?
    let thumbImageTag:   String?   // landscape still — present on Episodes

    // ── Watch History / UserData ────────────────────────────────────────────
    var isPlayed:              Bool     // fully watched
    var playbackPositionTicks: Int64?   // resume position, 10_000_000 ticks = 1s
    var playedPercentage:      Double?  // 0...100, server-computed progress
    var lastPlayedDate:        Date?

    /// Returns a copy with watch state overridden — used for optimistic UI
    /// updates right after calling markPlayed/markUnplayed, without waiting
    /// on a re-fetch from the server.
    func withPlayedState(_ played: Bool) -> JellyfinItem {
        var copy = self
        copy.isPlayed              = played
        copy.playbackPositionTicks = nil
        copy.playedPercentage      = played ? 100 : 0
        copy.lastPlayedDate        = played ? Date() : nil
        return copy
    }

    /// Direct-play stream URL — pass to VLCPlayerViewController.
    func streamURL(credentials: JellyfinCredentials) -> URL? {
        URL(string: "\(credentials.serverURL)/Videos/\(id)/stream?static=true&ApiKey=\(credentials.token)")
    }

    /// Primary image URL (poster for movies/series, still for episodes).
    func imageURL(credentials: JellyfinCredentials,
                  tag: String?,
                  type: String = "Primary",
                  width: Int = 400) -> URL? {
        guard let tag else { return nil }
        return URL(string: "\(credentials.serverURL)/Items/\(id)/Images/\(type)?fillWidth=\(width)&tag=\(tag)&quality=90")
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinClient
// MARK: - ═════════════════════════════════════════════════════════════════════

final class JellyfinClient {

    // ── Singleton ─────────────────────────────────────────────────────────────

    static let shared = JellyfinClient()
    private init() { loadCredentials() }

    // ── Accounts ──────────────────────────────────────────────────────────────
    //
    // Several signed-in accounts (users and/or servers); one is active at a time and
    // every request uses it. Stored together in the keychain. The old single-account
    // entry is migrated on first launch and kept in sync as the active account.
    // Jellyfin only revokes an older token when the SAME user signs in again on this
    // device, so different users stay signed in side by side.

    /// Posted on the main thread when an account is added, switched to or removed.
    static let accountsDidChange = Notification.Name("JellyfinAccountsDidChange")

    /// The active account (nil when signed out of all).
    private(set) var credentials: JellyfinCredentials?
    /// Every signed-in account, in the order they were added.
    private(set) var accounts: [JellyfinCredentials] = []

    private let credentialsKey = "com.infinity.jellyfin.credentials.v1"
    private let credentialsAccount = "jellyfinCredentials"
    private let accountsAccount = "jellyfinAccounts.v1"

    private struct AccountStore: Codable {
        var accounts: [JellyfinCredentials]
        var activeId: String?
    }

    private func loadCredentials() {
        if let data = SecretStore.getData(accountsAccount),
           let store = try? JSONDecoder().decode(AccountStore.self, from: data) {
            accounts = store.accounts
            credentials = accounts.first { $0.id == store.activeId } ?? accounts.first
            return
        }
        // First launch with multi-account: migrate the single saved account
        // (keychain, itself auto-migrated from the old UserDefaults blob — SecretStore.swift).
        guard let data = SecretStore.migratingData(account: credentialsAccount,
                                                   legacyDefaultsKey: credentialsKey),
              let creds = try? JSONDecoder().decode(JellyfinCredentials.self, from: data)
        else { return }
        accounts = [creds]
        credentials = creds
        persistAccounts()
    }

    private func persistAccounts() {
        let store = AccountStore(accounts: accounts, activeId: credentials?.id)
        if let data = try? JSONEncoder().encode(store) {
            SecretStore.setData(data, for: accountsAccount)
        }
        // Keep the single-account entry = active account, for older code paths.
        if let creds = credentials, let data = try? JSONEncoder().encode(creds) {
            SecretStore.setData(data, for: credentialsAccount)
        } else {
            SecretStore.remove(credentialsAccount)
        }
        UserDefaults.standard.removeObject(forKey: credentialsKey)
    }

    private func notifyAccountsChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: JellyfinClient.accountsDidChange, object: nil)
        }
    }

    /// Adds the account (or refreshes its token if it already exists) and makes it active.
    private func saveCredentials(_ creds: JellyfinCredentials) {
        if let i = accounts.firstIndex(where: { $0.id == creds.id }) {
            accounts[i] = creds
        } else {
            accounts.append(creds)
        }
        credentials = creds
        persistAccounts()
        notifyAccountsChanged()
    }

    /// Makes another signed-in account the active one.
    func switchAccount(to id: String) {
        guard let acc = accounts.first(where: { $0.id == id }), acc.id != credentials?.id else { return }
        credentials = acc
        persistAccounts()
        notifyAccountsChanged()
    }

    /// Signs one account out (server session ended best-effort) and forgets it.
    /// If it was active, the next remaining account becomes active.
    func removeAccount(id: String) {
        guard let acc = accounts.first(where: { $0.id == id }) else { return }
        accounts.removeAll { $0.id == id }
        if credentials?.id == id { credentials = accounts.first }
        persistAccounts()
        notifyAccountsChanged()
        Task { await self.logoutOnServer(acc) }
    }

    /// Signs out of the ACTIVE account only; another signed-in account takes over.
    func clearCredentials() {
        guard let active = credentials else { return }
        removeAccount(id: active.id)
    }

    /// Signs out of every account.
    func signOutAll() {
        let all = accounts
        accounts = []
        credentials = nil
        persistAccounts()
        notifyAccountsChanged()
        Task { for acc in all { await self.logoutOnServer(acc) } }
    }

    private func logoutOnServer(_ acc: JellyfinCredentials) async {
        guard let url = URL(string: "\(acc.serverURL)/Sessions/Logout") else { return }
        var req = URLRequest(url: url, timeoutInterval: 5)
        req.httpMethod = "POST"
        req.setValue(authorization(token: acc.token), forHTTPHeaderField: "Authorization")
        _ = try? await URLSession.shared.data(for: req)
    }

    var isConnected: Bool { credentials != nil }

    // ── Errors ────────────────────────────────────────────────────────────────

    enum JellyfinError: LocalizedError {
        case invalidURL
        case authFailed(String)
        case httpError(Int)
        case decodingError

        var errorDescription: String? {
            switch self {
            case .invalidURL:           return "Invalid server URL."
            case .authFailed(let msg):  return "Authentication failed: \(msg)"
            case .httpError(let code):  return "Server returned HTTP \(code)."
            case .decodingError:        return "Could not parse the server response."
            }
        }
    }

    // ── Device identifier (stable, per-install) ───────────────────────────────

    private var deviceId: String {
        if let id = UserDefaults.standard.string(forKey: "com.infinity.jellyfin.deviceId") {
            return id
        }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "com.infinity.jellyfin.deviceId")
        return id
    }

    /// Value for the standard `Authorization` header.
    /// Jellyfin now ships with `EnableLegacyAuthorization = false`, which makes the
    /// server ignore `X-Emby-Authorization`, `X-Emby-Token` and `api_key`.
    /// Without client info, /Users/AuthenticateByName throws → HTTP 400.
    func authorization(token: String? = nil) -> String {
        var h = "MediaBrowser Client=\"RS Infinity\", Device=\"iPhone\", DeviceId=\"\(deviceId)\", Version=\"1.0\""
        if let token, !token.isEmpty { h += ", Token=\"\(token)\"" }
        return h
    }

    // ── Auth ──────────────────────────────────────────────────────────────────

    /// Authenticates with username + password.
    /// On success, persists credentials and returns them.
    @discardableResult
    func authenticate(serverURL: String,
                      username:  String,
                      password:  String) async throws -> JellyfinCredentials {

        // Normalise URL: strip trailing slash
        let base = serverURL.trimmingCharacters(in: .init(charactersIn: "/"))

        guard let url = URL(string: "\(base)/Users/AuthenticateByName") else {
            throw JellyfinError.invalidURL
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(authorization(), forHTTPHeaderField: "Authorization")

        let body = ["Username": username, "Pw": password]
        req.httpBody = try? JSONEncoder().encode(body)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw JellyfinError.decodingError }

        if http.statusCode == 401 { throw JellyfinError.authFailed("Wrong username or password.") }
        guard (200..<300).contains(http.statusCode) else { throw JellyfinError.httpError(http.statusCode) }

        guard let json       = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token      = json["AccessToken"] as? String,
              let userDict   = json["User"]        as? [String: Any],
              let userId     = userDict["Id"]      as? String
        else { throw JellyfinError.decodingError }

        let serverName = (userDict["ServerName"] as? String) ?? base
        let creds = JellyfinCredentials(
            serverURL:  base,
            userId:     userId,
            token:      token,
            username:   username,
            serverName: serverName
        )
        saveCredentials(creds)
        return creds
    }

    // ── Library ───────────────────────────────────────────────────────────────

    /// Returns the user's media libraries (views), e.g. Movies, TV Shows.
    func libraries() async throws -> [JellyfinItem] {
        guard let creds = credentials else { throw JellyfinError.authFailed("Not connected.") }
        let url = "\(creds.serverURL)/Users/\(creds.userId)/Views"
        return try await get(urlString: url, creds: creds, itemsKey: "Items")
    }

    /// Returns all items inside a library folder (parentId).
    /// Pass `parentId: nil` to list all movies/episodes directly.
    func items(parentId: String? = nil,
               types:    [String] = ["Movie", "Episode"],
               limit:    Int = 200,
               startIndex: Int = 0,
               sortBy: String = "SortName",
               sortOrder: String = "Ascending") async throws -> [JellyfinItem] {

        guard let creds = credentials else { throw JellyfinError.authFailed("Not connected.") }

        var components = URLComponents(
            string: "\(creds.serverURL)/Users/\(creds.userId)/Items")!
        var queryItems: [URLQueryItem] = [
            .init(name: "IncludeItemTypes", value: types.joined(separator: ",")),
            .init(name: "Recursive",        value: "true"),
            .init(name: "Fields",           value: "Overview,CommunityRating,RunTimeTicks,ImageTags"),
            .init(name: "Limit",            value: "\(limit)"),
            .init(name: "StartIndex",       value: "\(startIndex)"),
            .init(name: "SortBy",           value: sortBy),
            .init(name: "SortOrder",        value: sortOrder),
        ]
        if let pid = parentId {
            queryItems.append(.init(name: "ParentId", value: pid))
        }
        components.queryItems = queryItems

        guard let urlString = components.url?.absoluteString else { throw JellyfinError.invalidURL }
        return try await get(urlString: urlString, creds: creds, itemsKey: "Items")
    }

    /// Returns episodes for a specific TV series, optionally filtered by season.
    func episodes(seriesId: String, seasonNumber: Int? = nil) async throws -> [JellyfinItem] {
        guard let creds = credentials else { throw JellyfinError.authFailed("Not connected.") }

        var urlStr = "\(creds.serverURL)/Shows/\(seriesId)/Episodes?UserId=\(creds.userId)&Fields=Overview,RunTimeTicks,ImageTags,UserData"
        if let s = seasonNumber { urlStr += "&Season=\(s)" }

        return try await get(urlString: urlStr, creds: creds, itemsKey: "Items")
    }

    /// Constructs a direct-play stream URL for an item.
    /// This URL can be passed straight to `VLCPlayerViewController(url:)`.
    func streamURL(for item: JellyfinItem) -> URL? {
        guard let creds = credentials else { return nil }
        return item.streamURL(credentials: creds)
    }

    // ── Playback reporting (optional) ─────────────────────────────────────────

    /// Notifies the Jellyfin server that playback has started.
    func reportPlaybackStart(itemId: String) async {
        await reportPlayback(itemId: itemId, path: "Playing", body: ["ItemId": itemId, "CanSeek": true])
    }

    /// Reports current playback position (positionTicks = seconds × 10_000_000).
    func reportPlaybackProgress(itemId: String, positionTicks: Int64) async {
        await reportPlayback(itemId: itemId, path: "Progress",
                             body: ["ItemId": itemId,
                                    "PositionTicks": positionTicks,
                                    "IsPaused": false])
    }

    /// Notifies the server that playback has stopped.
    func reportPlaybackStopped(itemId: String, positionTicks: Int64) async {
        await reportPlayback(itemId: itemId, path: "Stopped",
                             body: ["ItemId": itemId, "PositionTicks": positionTicks])
    }

    // ── Playback sessions (JellyfinPlaybackSession) ───────────────────────────

    /// Sends one /Sessions/Playing report. Returns true on HTTP 2xx (8 s timeout).
    @discardableResult
    func sendPlaybackReport(path: String, body: [String: Any]) async -> Bool {
        guard let creds = credentials,
              let url = URL(string: "\(creds.serverURL)/Sessions/Playing/\(path)") else { return false }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(authorization(token: creds.token), forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (_, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
    }

    /// Fresh resume point (ticks) and source bitrate (bits/s) for an item. nil if unreachable.
    func playbackInfo(itemId: String) async -> (resumeTicks: Int64?, bitrate: Int?)? {
        guard let creds = credentials,
              let url = URL(string: "\(creds.serverURL)/Users/\(creds.userId)/Items/\(itemId)") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 3)
        req.setValue(authorization(token: creds.token), forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let userData = json["UserData"] as? [String: Any]
        let ticks    = (userData?["PlaybackPositionTicks"] as? NSNumber)?.int64Value
        let sources  = json["MediaSources"] as? [[String: Any]]
        let bitrate  = (sources?.first?["Bitrate"] as? NSNumber)?.intValue
        return (ticks.flatMap { $0 > 0 ? $0 : nil }, bitrate.flatMap { $0 > 0 ? $0 : nil })
    }

    // Stop reports that couldn't be delivered (offline) are kept and re-sent the next
    // time a Jellyfin playback starts, so a dropped connection never loses where you stopped.
    private var pendingReportsKey: String { "com.infinity.jellyfin.pendingStopReports.v1" }

    func queuePendingReport(path: String, body: [String: Any]) {
        var list = UserDefaults.standard.array(forKey: pendingReportsKey) as? [[String: Any]] ?? []
        list.append(["path": path, "body": body])
        UserDefaults.standard.set(Array(list.suffix(50)), forKey: pendingReportsKey)
    }

    /// Re-sends queued reports; keeps the ones that still fail.
    func flushPendingReports() async {
        let list = UserDefaults.standard.array(forKey: pendingReportsKey) as? [[String: Any]] ?? []
        guard !list.isEmpty else { return }
        var left: [[String: Any]] = []
        for entry in list {
            guard let path = entry["path"] as? String,
                  let body = entry["body"] as? [String: Any] else { continue }
            let sent = await sendPlaybackReport(path: path, body: body)
            if !sent { left.append(entry) }
        }
        UserDefaults.standard.set(left, forKey: pendingReportsKey)
    }

    // ── Watch History (mark played / unplayed) ────────────────────────────────

    /// Marks an item as fully watched. Also used to manually add an item to history.
    @discardableResult
    func markPlayed(itemId: String) async -> Bool {
        await setPlayedState(itemId: itemId, played: true)
    }

    /// Marks an item as unwatched — this is also how Jellyfin removes an item
    /// from "Continue Watching" / watch history.
    @discardableResult
    func markUnplayed(itemId: String) async -> Bool {
        await setPlayedState(itemId: itemId, played: false)
    }

    @discardableResult
    private func setPlayedState(itemId: String, played: Bool) async -> Bool {
        guard let creds = credentials,
              let url = URL(string: "\(creds.serverURL)/Users/\(creds.userId)/PlayedItems/\(itemId)")
        else { return false }

        var req = URLRequest(url: url)
        req.httpMethod = played ? "POST" : "DELETE"
        req.setValue(authorization(token: creds.token), forHTTPHeaderField: "Authorization")

        guard let (_, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse
        else { return false }
        return (200..<300).contains(http.statusCode)
    }

    private func reportPlayback(itemId: String, path: String, body: [String: Any]) async {
        guard let creds = credentials,
              let url = URL(string: "\(creds.serverURL)/Sessions/Playing/\(path)")
        else { return }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json",     forHTTPHeaderField: "Content-Type")
        req.setValue(authorization(token: creds.token), forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        _ = try? await URLSession.shared.data(for: req)
    }

    // ── Private: generic GET ──────────────────────────────────────────────────

    /// Fetches a JSON array.  If `itemsKey` is provided the array is expected at
    /// `json[itemsKey]` (Jellyfin wraps most lists in `{"Items": [...], "TotalRecordCount": N}`).
     func get(urlString: String,
                     creds: JellyfinCredentials,
                     itemsKey: String? = nil) async throws -> [JellyfinItem] {

        guard let url = URL(string: urlString) else { throw JellyfinError.invalidURL }

        var req = URLRequest(url: url)
        req.setValue(authorization(token: creds.token), forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw JellyfinError.decodingError }
        if http.statusCode == 401 { throw JellyfinError.authFailed("Session expired.") }
        guard (200..<300).contains(http.statusCode) else { throw JellyfinError.httpError(http.statusCode) }

        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            throw JellyfinError.decodingError
        }

        let rawArray: [[String: Any]]
        if let key = itemsKey {
            guard let wrapper  = json as? [String: Any],
                  let arr      = wrapper[key] as? [[String: Any]]
            else { throw JellyfinError.decodingError }
            rawArray = arr
        } else {
            guard let arr = json as? [String: Any],
                  let items = arr["Items"] as? [[String: Any]]   // Views also wraps in Items
            else { throw JellyfinError.decodingError }
            rawArray = items
        }

        return rawArray.compactMap(JellyfinItem.init(json:))
    }
}

// MARK: - JellyfinItem JSON init

 extension JellyfinItem {
    init?(json: [String: Any]) {
        guard let id   = json["Id"]   as? String,
              let name = json["Name"] as? String,
              let type = json["Type"] as? String
                
        else { return nil }

        self.id                 = id
        self.name               = name
        self.type               = type
        self.seriesName         = json["SeriesName"]         as? String
        self.indexNumber        = json["IndexNumber"]        as? Int
        self.parentIndexNumber  = json["ParentIndexNumber"]  as? Int
        self.overview           = json["Overview"]           as? String
        self.year               = json["ProductionYear"]     as? Int
        self.runtimeTicks       = (json["RunTimeTicks"]      as? NSNumber)?.int64Value
        self.communityRating    = json["CommunityRating"]    as? Double
        let imageTags           = json["ImageTags"] as? [String: String]
        self.primaryImageTag    = imageTags?["Primary"] ?? json["PrimaryImageTag"] as? String
        self.thumbImageTag      = imageTags?["Thumb"]

        // "UserData" only comes back when the request includes Fields=UserData
        // (recentItems / resumeItems / watchHistory all request it).
        let userData = json["UserData"] as? [String: Any]
        self.isPlayed              = (userData?["Played"] as? Bool) ?? false
        self.playbackPositionTicks = (userData?["PlaybackPositionTicks"] as? NSNumber)?.int64Value
        self.playedPercentage      = userData?["PlayedPercentage"] as? Double
        self.lastPlayedDate        = (userData?["LastPlayedDate"] as? String).flatMap(JellyfinItem.parseJellyfinDate)
    }

    /// Jellyfin returns .NET-style timestamps with up to 7 fractional-second
    /// digits (e.g. "2026-08-01T12:34:56.1234567Z"), which `ISO8601DateFormatter`
    /// can choke on. Trim to millisecond precision before parsing.
    static func parseJellyfinDate(_ raw: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: raw) { return d }

        if let dot = raw.firstIndex(of: "."), let z = raw.firstIndex(of: "Z") {
            let fractional = raw[raw.index(after: dot)..<z]
            let trimmed = String(fractional.prefix(3))
            let padded  = trimmed.count < 3 ? trimmed + String(repeating: "0", count: 3 - trimmed.count) : trimmed
            let fixed   = raw[..<dot] + "." + padded + "Z"
            if let d = iso.date(from: String(fixed)) { return d }
        }

        let isoNoFraction = ISO8601DateFormatter()
        isoNoFraction.formatOptions = [.withInternetDateTime]
        return isoNoFraction.date(from: raw)
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinDownloadManager
// MARK: - ═════════════════════════════════════════════════════════════════════

/// Tracks the state of a single download.
struct JellyfinDownload: Identifiable {
    enum State { case queued, downloading(progress: Double), done(localURL: URL), failed(String) }
    let id:   String           // JellyfinItem.id
    let name: String
    var state: State
}

/// Singleton that manages Jellyfin file downloads via URLSession.
/// Downloads land in Documents/JellyfinDownloads/<itemName>.mp4
@MainActor
final class JellyfinDownloadManager: NSObject, ObservableObject {

    static let shared = JellyfinDownloadManager()

    @Published private(set) var downloads: [String: JellyfinDownload] = [:]   // keyed by item.id

    private var tasks: [String: URLSessionDownloadTask] = [:]
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForResource = 3600
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    private var destinationDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir  = docs.appendingPathComponent("JellyfinDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // ── Public API ────────────────────────────────────────────────────────────

    func download(item: JellyfinItem) {
        guard let creds = JellyfinClient.shared.credentials,
              let streamURL = item.streamURL(credentials: creds)
        else { return }

        // Already in progress or done
        if let existing = downloads[item.id] {
            switch existing.state {
            case .downloading, .queued: return
            case .done: return
            case .failed: break   // allow retry
            }
        }

        var req = URLRequest(url: streamURL)
        req.setValue(JellyfinClient.shared.authorization(token: creds.token), forHTTPHeaderField: "Authorization")

        let task = session.downloadTask(with: req)
        tasks[item.id] = task
        downloads[item.id] = JellyfinDownload(id: item.id, name: item.name, state: .queued)
        task.taskDescription = "\(item.id)|\(sanitised(item.name))"
        task.resume()
    }

    func cancel(itemId: String) {
        tasks[itemId]?.cancel()
        tasks[itemId] = nil
        downloads[itemId] = nil
    }

    func delete(itemId: String) {
        cancel(itemId: itemId)
        if let url = localURL(for: itemId) { try? FileManager.default.removeItem(at: url) }
        downloads[itemId] = nil
    }

    func localURL(for itemId: String) -> URL? {
        guard case .done(let url) = downloads[itemId]?.state else { return nil }
        return url
    }

    func isDownloaded(_ itemId: String) -> Bool {
        if case .done = downloads[itemId]?.state { return true }
        return false
    }

    // ── Helpers ───────────────────────────────────────────────────────────────

    private func sanitised(_ name: String) -> String {
        name.components(separatedBy: .init(charactersIn: "/\\:*?\"<>|")).joined(separator: "_")
    }

    nonisolated private func parts(from description: String?) -> (id: String, name: String)? {
        guard let d = description, let pipe = d.firstIndex(of: "|") else { return nil }
        let id   = String(d[d.startIndex..<pipe])
        let name = String(d[d.index(after: pipe)...])
        return (id, name)
    }
}

// MARK: URLSessionDownloadDelegate
extension JellyfinDownloadManager: URLSessionDownloadDelegate {

    nonisolated func urlSession(_ session: URLSession,
                                downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        guard let (id, _) = parts(from: downloadTask.taskDescription) else { return }
        let progress = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : 0
        Task { @MainActor [weak self] in
            guard let self else { return }
            if var dl = self.downloads[id] {
                dl.state = .downloading(progress: progress)
                self.downloads[id] = dl
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession,
                                downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        guard let (id, name) = parts(from: downloadTask.taskDescription) else { return }
        // Move temp file → permanent destination on background thread, then update state
        let destDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("JellyfinDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let dest = destDir.appendingPathComponent("\(name).mp4")
        try? FileManager.default.removeItem(at: dest)   // overwrite if exists
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if var dl = self.downloads[id] {
                    dl.state = .done(localURL: dest)
                    self.downloads[id] = dl
                }
                self.tasks[id] = nil
            }
        } catch {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if var dl = self.downloads[id] {
                    dl.state = .failed(error.localizedDescription)
                    self.downloads[id] = dl
                }
                self.tasks[id] = nil
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession,
                                task: URLSessionTask,
                                didCompleteWithError error: Error?) {
        guard let error, let (id, _) = parts(from: task.taskDescription) else { return }
        // Cancelled tasks are silent; only surface real errors
        let nsErr = error as NSError
        guard nsErr.code != NSURLErrorCancelled else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if var dl = self.downloads[id] {
                dl.state = .failed(error.localizedDescription)
                self.downloads[id] = dl
            }
            self.tasks[id] = nil
        }
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinConnectionSheet  –  Connect / Disconnect UI
// MARK: - ═════════════════════════════════════════════════════════════════════

final class JellyfinConnectionSheet: UIViewController {

    // ── Callback ──────────────────────────────────────────────────────────────

    /// Fired after a successful connect or disconnect so the caller can refresh.
    var onConnected:    (() -> Void)?
    var onDisconnected: (() -> Void)?

    // ── State ─────────────────────────────────────────────────────────────────

    private var isConnected: Bool { JellyfinClient.shared.isConnected }

    // ── Subviews ──────────────────────────────────────────────────────────────

    private let grabber: UIView = {
        let v = UIView()
        v.backgroundColor          = DS.border
        v.layer.cornerRadius       = 2.5
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    private let logoImageView: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "server.rack"))
        iv.tintColor    = UIColor(hex: "#00A4DC")
        iv.contentMode  = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        return iv
    }()

    private let titleLabel: UILabel = {
        let l = UILabel()
        l.text      = "Jellyfin"
        l.font      = .systemFont(ofSize: 20, weight: .bold)
        l.textColor = DS.textPrimary
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let statusLabel: UILabel = {
        let l = UILabel()
        l.font          = .systemFont(ofSize: 13)
        l.textColor     = DS.textSecond
        l.textAlignment = .center
        l.numberOfLines = 2
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    private let serverField  = JellyfinConnectionSheet.makeField(
        placeholder: "Server URL  (e.g. http://192.168.1.10:8096)",
        kb: .URL)
    private let usernameField = JellyfinConnectionSheet.makeField(
        placeholder: "Username")
    private let passwordField: UITextField = {
        let tf = JellyfinConnectionSheet.makeField(placeholder: "Password")
        tf.isSecureTextEntry = true
        return tf
    }()

    private let connectBtn: UIButton = {
        var cfg = UIButton.Configuration.filled()
        cfg.title               = "Connect"
        cfg.baseBackgroundColor = UIColor(hex: "#00A4DC")
        cfg.baseForegroundColor = .white
        cfg.cornerStyle         = .medium
        cfg.titleTextAttributesTransformer =
            UIConfigurationTextAttributesTransformer { attrs in
                var a = attrs; a.font = .systemFont(ofSize: 15, weight: .semibold); return a }
        let b = UIButton(configuration: cfg)
        b.translatesAutoresizingMaskIntoConstraints = false
        return b
    }()

    private let disconnectBtn: UIButton = {
        var cfg = UIButton.Configuration.filled()
        cfg.title               = "Disconnect"
        cfg.baseBackgroundColor = JF.elevated
        cfg.baseForegroundColor = DS.textSecond
        cfg.cornerStyle         = .medium
        cfg.titleTextAttributesTransformer =
            UIConfigurationTextAttributesTransformer { attrs in
                var a = attrs; a.font = .systemFont(ofSize: 15, weight: .semibold); return a }
        let b = UIButton(configuration: cfg)
        b.translatesAutoresizingMaskIntoConstraints = false
        return b
    }()

    private let spinner: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .medium)
        s.color            = .white
        s.hidesWhenStopped = true
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }()

    // ── Lifecycle ─────────────────────────────────────────────────────────────

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DS.bgCard
        buildLayout()
        refreshUI()

        connectBtn.addTarget(self, action: #selector(connectTapped),    for: .touchUpInside)
        disconnectBtn.addTarget(self, action: #selector(disconnectTapped), for: .touchUpInside)

        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillShow(_:)),
            name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    // ── Layout ────────────────────────────────────────────────────────────────

    private let formStack = UIStackView()

    private func buildLayout() {
        // Header row
        let headerRow = UIStackView(arrangedSubviews: [logoImageView, titleLabel])
        headerRow.axis      = .horizontal
        headerRow.spacing   = 10
        headerRow.alignment = .center
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        // Form fields
        formStack.axis         = .vertical
        formStack.spacing      = 10
        formStack.distribution = .fill
        formStack.translatesAutoresizingMaskIntoConstraints = false
        [serverField, usernameField, passwordField].forEach {
            formStack.addArrangedSubview($0)
            $0.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }

        // Action buttons
        let btnStack = UIStackView(arrangedSubviews: [connectBtn, disconnectBtn])
        btnStack.axis         = .vertical
        btnStack.spacing      = 10
        btnStack.translatesAutoresizingMaskIntoConstraints = false
        [connectBtn, disconnectBtn].forEach {
            $0.heightAnchor.constraint(equalToConstant: 48).isActive = true
        }

        // Spinner inside connectBtn
        connectBtn.addSubview(spinner)

        [grabber, headerRow, statusLabel, formStack, btnStack].forEach {
            view.addSubview($0)
        }

        NSLayoutConstraint.activate([
            grabber.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            grabber.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            grabber.widthAnchor.constraint(equalToConstant: 36),
            grabber.heightAnchor.constraint(equalToConstant: 5),

            logoImageView.widthAnchor.constraint(equalToConstant: 28),
            logoImageView.heightAnchor.constraint(equalToConstant: 28),

            headerRow.topAnchor.constraint(equalTo: grabber.bottomAnchor, constant: 20),
            headerRow.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            statusLabel.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 6),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            formStack.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 20),
            formStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            formStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            btnStack.topAnchor.constraint(equalTo: formStack.bottomAnchor, constant: 16),
            btnStack.leadingAnchor.constraint(equalTo: formStack.leadingAnchor),
            btnStack.trailingAnchor.constraint(equalTo: formStack.trailingAnchor),

            spinner.centerXAnchor.constraint(equalTo: connectBtn.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: connectBtn.centerYAnchor),
        ])
    }

    // ── UI state ──────────────────────────────────────────────────────────────

    private func refreshUI() {
        if isConnected, let creds = JellyfinClient.shared.credentials {
            statusLabel.text      = "Connected to \(creds.maskedName)\nas \(creds.username)"
            statusLabel.textColor = JF.success
            formStack.isHidden    = true
            connectBtn.isHidden   = true
            disconnectBtn.isHidden = false
        } else {
            statusLabel.text      = "Connect to your Jellyfin server\nto stream media directly."
            statusLabel.textColor = DS.textSecond
            formStack.isHidden    = false
            connectBtn.isHidden   = false
            disconnectBtn.isHidden = true
        }
    }

    // ── Actions ───────────────────────────────────────────────────────────────

    @objc private func connectTapped() {
        let url  = serverField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let user = usernameField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pass = passwordField.text ?? ""

        guard !url.isEmpty, !user.isEmpty else {
            shake(connectBtn)
            return
        }

        setLoading(true)

        Task {
            do {
                try await JellyfinClient.shared.authenticate(
                    serverURL: url, username: user, password: pass)
                await MainActor.run { [weak self] in
                    self?.setLoading(false)
                    self?.refreshUI()
                    self?.onConnected?()
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.setLoading(false)
                    self?.showError(error.localizedDescription)
                }
            }
        }
    }

    @objc private func disconnectTapped() {
        JellyfinClient.shared.clearCredentials()
        refreshUI()
        onDisconnected?()
    }

    private func setLoading(_ loading: Bool) {
        var cfg = connectBtn.configuration ?? .filled()
        cfg.title                  = loading ? "" : "Connect"
        cfg.showsActivityIndicator = loading
        connectBtn.configuration   = cfg
        connectBtn.isEnabled       = !loading
        [serverField, usernameField, passwordField].forEach { $0.isEnabled = !loading }
    }

    private func showError(_ message: String) {
        statusLabel.text      = message
        statusLabel.textColor = JF.danger
        shake(connectBtn)
    }

    private func shake(_ view: UIView) {
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.duration       = 0.4
        anim.values         = [-8, 8, -6, 6, -4, 4, 0]
        view.layer.add(anim, forKey: "shake")
    }

    // ── Keyboard handling ─────────────────────────────────────────────────────

    @objc private func keyboardWillShow(_ n: Notification) {
        guard let frame = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        else { return }
        let inset = frame.height - view.safeAreaInsets.bottom + 16
        additionalSafeAreaInsets.bottom = max(0, inset)
    }

    @objc private func keyboardWillHide(_ n: Notification) {
        additionalSafeAreaInsets.bottom = 0
    }

    // ── Field factory ─────────────────────────────────────────────────────────

    static func makeField(placeholder: String,
                          kb: UIKeyboardType = .default) -> UITextField {
        let tf = UITextField()
        tf.placeholder     = placeholder
        tf.keyboardType    = kb
        tf.autocorrectionType    = .no
        tf.autocapitalizationType = .none
        tf.backgroundColor = JF.elevated
        tf.textColor       = DS.textPrimary
        tf.tintColor       = UIColor(hex: "#00A4DC")
        tf.layer.cornerRadius  = 10
        tf.layer.masksToBounds = true
        // Padding
        let pad = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 44))
        tf.leftView      = pad
        tf.leftViewMode  = .always
        tf.rightView     = UIView(frame: pad.frame)
        tf.rightViewMode = .always
        tf.translatesAutoresizingMaskIntoConstraints = false
        return tf
    }
}
