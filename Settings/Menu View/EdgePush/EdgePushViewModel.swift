//
//  EdgePushViewModel.swift
//  Grim
//
//  Edge Push state and networking (async/await). Connect (ping), push text to KV with upload
//  progress and Cancel, list keys, fetch a preview, and the Admin tools (unlock with the
//  worker's UPLOAD_TOKEN, paged key list, filter, delete, export).
//
//  The Worker URL is remembered in UserDefaults ("edgePush.workerURL"). The UPLOAD_TOKEN lives in
//  API Manager (provider .edgePush): local override > keys.json on R2. It's sent as "X-Auth-Token"
//  with every authenticated call. A token saved by older builds (EdgeTokenStore) moves over once.
//  Lock sets "edgePush.adminLocked", so a token synced from keys.json is ignored until Unlock.
//  A 401/403 on an authenticated call starts API Manager's resync / auto-heal path.
//

import SwiftUI

@MainActor
final class EdgePushViewModel: ObservableObject {

    static let defaultWorkerURL = "https://me.alsh3la.workers.dev"
    private static let urlKey = "edgePush.workerURL"
    private static let lockedKey = "edgePush.adminLocked"
    /// Cloudflare KV's value size limit.
    static let maxBytes = 25 * 1024 * 1024

    // MARK: Connection
    @Published var workerURL: String {
        didSet {
            UserDefaults.standard.set(workerURL, forKey: Self.urlKey)
            if cleanURL(workerURL) != cleanURL(oldValue) { disconnect() }
        }
    }
    @Published private(set) var isConnected = false
    @Published private(set) var isConnecting = false
    @Published private(set) var pingPOP = ""
    @Published private(set) var region: String? = nil
    @Published private(set) var latencyMS: Int? = nil
    @Published private(set) var connectionError: String? = nil

    // MARK: Upload form
    @Published var fileKey = ""
    @Published var ttl = "0"
    @Published var textContent = ""
    @Published var noOverwrite = true
    @Published var importError: String? = nil

    // MARK: Upload state
    @Published private(set) var isUploading = false
    @Published var uploadError: String? = nil
    @Published private(set) var lastUploadedKey: String? = nil
    @Published private(set) var lastUploadedURL: String? = nil
    @Published private(set) var lastUploadStats: String? = nil
    @Published private(set) var uploadProgress: Double = 0
    private var uploadTask: Task<Void, Never>?

    // MARK: KV list
    @Published private(set) var kvKeys: [EdgeListKey] = []
    @Published private(set) var isListing = false
    @Published private(set) var listError: String? = nil

    // MARK: Preview
    @Published private(set) var fetchingKey: String? = nil

    // MARK: Admin
    @Published var showAdmin = false
    @Published private(set) var adminUnlocked = false
    @Published var adminTokenInput = ""
    @Published private(set) var adminAuthError: String? = nil
    @Published private(set) var adminIsUnlocking = false
    @Published private(set) var adminAllKeys: [EdgeListKey] = []
    @Published var adminSearchQuery = ""
    @Published private(set) var adminIsLoading = false
    @Published private(set) var adminIsLoadingMore = false
    @Published private(set) var adminCursor: String? = nil
    @Published private(set) var adminListComplete = true
    @Published private(set) var adminError: String? = nil
    @Published private(set) var deletingKeys: Set<String> = []

    /// Sent with pushes, lists and deletes once Admin is unlocked ("" when locked or missing).
    private var authToken: String {
        adminLocked ? "" : (APIKeySnapshot.secret(.edgePush)?.reveal() ?? "")
    }

    /// Lock on this device. A synced token stays on R2 but isn't used until Unlock.
    private var adminLocked: Bool {
        get { UserDefaults.standard.bool(forKey: Self.lockedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.lockedKey) }
    }

    /// A token from API Manager exists (used by Unlock when the field is empty).
    var hasStoredToken: Bool { APIKeySnapshot.has(.edgePush) }

    private var keyTask: Task<Void, Never>?

    init() {
        workerURL = UserDefaults.standard.string(forKey: Self.urlKey) ?? Self.defaultWorkerURL
        Self.migrateOldToken()
        adminUnlocked = !authToken.isEmpty
        // Ends at the first event after this screen's model is gone.
        keyTask = Task { [weak self] in
            for await event in APIKeyEvents.shared.subscribe() {
                guard let self else { return }
                guard case .keysChanged = event else { continue }
                await self.tokenMayHaveChanged()
            }
        }
    }

    /// The token saved by builds before API Manager becomes a local override, once.
    private static func migrateOldToken() {
        let old = EdgeTokenStore.load()
        guard !old.isEmpty else { return }
        if !APIKeySnapshot.has(.edgePush) {
            guard (try? APIKeyResolver.setOverrideNow(.edgePush, value: old)) != nil else { return }
        }
        EdgeTokenStore.delete()
    }

    /// A token arrived from keys.json (or was cleared / replaced in API Manager).
    private func tokenMayHaveChanged() async {
        let on = !authToken.isEmpty
        guard on != adminUnlocked else { return }
        withAnimation(.snappy) {
            adminUnlocked = on
            if !on { adminAllKeys = []; adminCursor = nil; adminListComplete = true; showAdmin = false }
        }
        if on, isConnected { await loadList() }
    }

    /// 401/403 while a stored token was sent: mark it invalid and resync once.
    private func reportIfBadToken(_ status: Int, sent: String) {
        guard status == 401 || status == 403, !sent.isEmpty else { return }
        APIKeyNetwork.reportBadKey(.edgePush, status: status)
    }

    // MARK: - Computed

    var baseURL: String? { cleanURL(workerURL) }

    var host: String? { baseURL.flatMap { URL(string: $0)?.host } }

    var canPush: Bool {
        isConnected && !isUploading
            && !textContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && contentByteCount <= Self.maxBytes
    }

    var contentByteCount: Int { textContent.utf8.count }
    var formattedByteCount: String { fmt(contentByteCount) }
    var lineCount: Int { textContent.isEmpty ? 0 : textContent.split(separator: "\n", omittingEmptySubsequences: false).count }

    var trimmedKey: String { fileKey.trimmingCharacters(in: .whitespaces) }

    var livePreviewURL: String {
        guard let base = baseURL else { return "" }
        return trimmedKey.isEmpty ? "\(base)/<auto>" : "\(base)/\(trimmedKey)"
    }

    func url(for key: String) -> String? { baseURL.map { "\($0)/\(key)" } }

    var adminFiltered: [EdgeListKey] {
        let q = adminSearchQuery.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? adminAllKeys : adminAllKeys.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var adminTotalBytes: Int { adminAllKeys.compactMap { $0.metadata?.size }.reduce(0, +) }

    var adminHasMore: Bool { !adminListComplete && adminCursor != nil }

    private func cleanURL(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.lowercased().hasPrefix("http") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        return URL(string: s)?.host == nil ? nil : s
    }

    // MARK: - Requests

    private func request(_ path: String, method: String = "GET", token: String? = nil) -> URLRequest? {
        guard let base = baseURL, let url = URL(string: "\(base)/\(path)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let t = token ?? authToken
        if !t.isEmpty { req.setValue(t, forHTTPHeaderField: "X-Auth-Token") }
        return req
    }

    private func send(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    private static func encodePath(_ key: String) -> String {
        key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key
    }

    private static func encodeQuery(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: - Connect

    func connect() async {
        guard baseURL != nil, let req = request("ping", token: "") else {
            connectionError = "Enter a valid Worker URL, e.g. https://name.workers.dev."
            return
        }
        isConnecting = true
        isConnected = false
        connectionError = nil
        defer { isConnecting = false }

        let t0 = Date()
        do {
            let (data, http) = try await send(req)
            guard http.statusCode == 200 else {
                connectionError = "The worker answered HTTP \(http.statusCode)."
                return
            }
            guard let ping = try? JSONDecoder().decode(EdgePingResponse.self, from: data), ping.ok else {
                connectionError = "This URL answered, but it isn't an Edge Push worker (no /ping)."
                return
            }
            latencyMS = Int(Date().timeIntervalSince(t0) * 1000)
            pingPOP = (ping.pop ?? "EDGE").uppercased()
            region = ping.region
            isConnected = true
            await loadList()
        } catch {
            connectionError = "Can't reach the worker: \(Self.message(error))"
        }
    }

    private func disconnect() {
        isConnected = false
        pingPOP = ""; region = nil; latencyMS = nil; connectionError = nil
        kvKeys = []; listError = nil
        adminAllKeys = []; adminCursor = nil; adminListComplete = true
    }

    // MARK: - Push

    func startPush() {
        guard canPush else { return }
        uploadTask = Task { await push() }
    }

    func cancelPush() { uploadTask?.cancel() }

    private func push() async {
        guard var req = request("upload", method: "POST") else { return }
        let key = trimmedKey.isEmpty ? nil : trimmedKey
        let ttlValue = Int(ttl.trimmingCharacters(in: .whitespaces)) ?? 0

        var body: [String: Any] = ["content": textContent, "overwrite": !noOverwrite]
        if let key { body["key"] = key }
        if ttlValue >= 60 { body["ttl"] = ttlValue }      // KV minimum; smaller = keep forever
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
            uploadError = "Couldn't encode the content."
            return
        }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        isUploading = true
        uploadError = nil
        uploadProgress = 0
        defer { isUploading = false; uploadTask = nil }

        let total = Double(bodyData.count)
        let delegate = GitHubUploadProgressDelegate { [weak self] sent in
            let fraction = total > 0 ? Double(sent) / total : 0
            Task { @MainActor in self?.uploadProgress = min(fraction, 0.97) }
        }

        let t0 = Date()
        do {
            let (data, response) = try await URLSession.shared.upload(for: req, from: bodyData, delegate: delegate)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let parsed = try? JSONDecoder().decode(EdgeUploadResponse.self, from: data)

            if code == 409 {
                fail("“\(key ?? "This key")” already exists. Turn off Overwrite Protection or use another key.")
                return
            }
            if code == 401 || code == 403 {
                reportIfBadToken(code, sent: req.value(forHTTPHeaderField: "X-Auth-Token") ?? "")
                fail("The worker rejected the upload. Unlock Admin with its UPLOAD_TOKEN.")
                return
            }
            if let err = parsed?.error { fail(err); return }
            guard (200..<300).contains(code), let storedKey = parsed?.key else {
                fail("Unexpected response from the worker (HTTP \(code)).")
                return
            }

            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            withAnimation(.smooth(duration: 0.25)) { uploadProgress = 1 }
            lastUploadedKey = storedKey
            lastUploadedURL = parsed?.url ?? url(for: storedKey)
            lastUploadStats = "\(fmt(parsed?.size ?? contentByteCount)) in \(ms) ms"
            if trimmedKey.isEmpty { fileKey = storedKey }

            Task {
                try? await Task.sleep(for: .milliseconds(600))
                withAnimation(.smooth(duration: 0.25)) { self.uploadProgress = 0 }
            }
            await loadList()
        } catch {
            if (error as? URLError)?.code == .cancelled || Task.isCancelled {
                fail("Push cancelled.")
            } else {
                fail(Self.message(error))
            }
        }
    }

    private func fail(_ message: String) {
        uploadError = message
        withAnimation(.smooth(duration: 0.2)) { uploadProgress = 0 }
    }

    /// Clears the form for the next push.
    func reset() {
        fileKey = ""
        textContent = ""
        ttl = "0"
        lastUploadedKey = nil
        lastUploadedURL = nil
        lastUploadStats = nil
        uploadError = nil
        importError = nil
    }

    /// Loads a UTF-8 text file into the editor (Content → Import).
    func importFile(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                guard data.count <= Self.maxBytes else {
                    importError = "\(url.lastPathComponent) is \(fmt(data.count)). KV values are limited to 25 MB."
                    return
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    importError = "\(url.lastPathComponent) isn't UTF-8 text."
                    return
                }
                textContent = text
                importError = nil
                if trimmedKey.isEmpty { fileKey = url.lastPathComponent }
            } catch {
                importError = Self.message(error)
            }
        case .failure(let error):
            importError = Self.message(error)
        }
    }

    // MARK: - List

    func loadList() async {
        guard isConnected, let req = request("list") else { return }
        isListing = true
        listError = nil
        defer { isListing = false }
        do {
            let (data, http) = try await send(req)
            guard http.statusCode == 200 else {
                reportIfBadToken(http.statusCode, sent: req.value(forHTTPHeaderField: "X-Auth-Token") ?? "")
                listError = http.statusCode == 401
                    ? "This worker needs the UPLOAD_TOKEN to list keys. Unlock Admin below."
                    : "The worker answered HTTP \(http.statusCode)."
                return
            }
            let parsed = try JSONDecoder().decode(EdgeListResponse.self, from: data)
            if let err = parsed.error { listError = err; return }
            withAnimation(.snappy) { kvKeys = parsed.keys ?? [] }
        } catch {
            listError = Self.message(error)
        }
    }

    // MARK: - Preview

    /// GET /<key>?raw=1. Large values are cut to 20,000 characters for display.
    func fetchPreview(_ key: String) async -> EdgePreview? {
        guard let req = request("\(Self.encodePath(key))?raw=1", token: "") else { return nil }
        fetchingKey = key
        defer { fetchingKey = nil }
        let t0 = Date()
        do {
            let (data, http) = try await send(req)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            guard http.statusCode == 200 else {
                return EdgePreview(key: key, content: "HTTP \(http.statusCode)", milliseconds: ms,
                                   bytes: data.count, truncated: false, failed: true)
            }
            let text = String(data: data, encoding: .utf8) ?? "(\(fmt(data.count)) of binary data)"
            let limit = 20_000
            return EdgePreview(key: key, content: text.count > limit ? String(text.prefix(limit)) : text,
                               milliseconds: ms, bytes: data.count, truncated: text.count > limit, failed: false)
        } catch {
            return EdgePreview(key: key, content: Self.message(error), milliseconds: 0,
                               bytes: 0, truncated: false, failed: true)
        }
    }

    // MARK: - Admin

    /// Checks the typed token (or, with the field empty, the one in API Manager) and unlocks.
    func adminUnlock() async {
        let typed = adminTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let usingStored = typed.isEmpty
        let input = usingStored ? (APIKeySnapshot.secret(.edgePush)?.reveal() ?? "") : typed
        guard !input.isEmpty else { adminAuthError = "Paste the worker's UPLOAD_TOKEN first."; return }
        guard let req = request("list?limit=100", token: input) else {
            adminAuthError = "Enter a valid Worker URL first."
            return
        }
        adminIsUnlocking = true
        adminAuthError = nil
        defer { adminIsUnlocking = false }
        do {
            let (data, http) = try await send(req)
            if http.statusCode == 401 || http.statusCode == 403 {
                if usingStored { reportIfBadToken(http.statusCode, sent: input) }
                adminAuthError = usingStored
                    ? "The saved token was rejected. Paste the worker's UPLOAD_TOKEN."
                    : "Wrong token. Use the worker's UPLOAD_TOKEN."
                return
            }
            guard http.statusCode == 200,
                  let parsed = try? JSONDecoder().decode(EdgeListResponse.self, from: data) else {
                adminAuthError = "Unexpected response from the worker (HTTP \(http.statusCode))."
                return
            }
            if !usingStored {
                guard (try? APIKeyResolver.setOverrideNow(.edgePush, value: input)) != nil else {
                    adminAuthError = "Couldn't save the token in the Keychain."
                    return
                }
            }
            adminLocked = false
            adminTokenInput = ""
            withAnimation(.snappy) { adminUnlocked = true }
            applyAdminPage(parsed, append: false)
            await loadList()
        } catch {
            adminAuthError = Self.message(error)
        }
    }

    /// Forgets the token on this device: clears the local override and ignores a synced one
    /// until the next Unlock. Publish from API Manager to remove it from keys.json too.
    func adminLock() {
        adminLocked = true
        try? APIKeyResolver.setOverrideNow(.edgePush, value: nil)
        EdgeTokenStore.delete()
        withAnimation(.snappy) {
            adminUnlocked = false
            adminAllKeys = []; adminCursor = nil; adminListComplete = true
            adminError = nil; showAdmin = false
        }
    }

    func adminRefresh() async { await adminLoadPage(cursor: nil, append: false) }

    func adminLoadMore() async {
        guard let cursor = adminCursor else { return }
        await adminLoadPage(cursor: cursor, append: true)
    }

    private func adminLoadPage(cursor: String?, append: Bool) async {
        var path = "list?limit=100"
        if let cursor { path += "&cursor=\(Self.encodeQuery(cursor))" }
        guard let req = request(path) else { return }
        if append { adminIsLoadingMore = true } else { adminIsLoading = true }
        adminError = nil
        defer { adminIsLoading = false; adminIsLoadingMore = false }
        do {
            let (data, http) = try await send(req)
            guard http.statusCode == 200 else {
                reportIfBadToken(http.statusCode, sent: req.value(forHTTPHeaderField: "X-Auth-Token") ?? "")
                adminError = http.statusCode == 401
                    ? "The worker no longer accepts this token. Lock and unlock again."
                    : "The worker answered HTTP \(http.statusCode)."
                return
            }
            let parsed = try JSONDecoder().decode(EdgeListResponse.self, from: data)
            if let err = parsed.error { adminError = err; return }
            applyAdminPage(parsed, append: append)
        } catch {
            adminError = Self.message(error)
        }
    }

    private func applyAdminPage(_ page: EdgeListResponse, append: Bool) {
        let incoming = page.keys ?? []
        withAnimation(.snappy) {
            if append {
                let known = Set(adminAllKeys.map(\.name))
                adminAllKeys += incoming.filter { !known.contains($0.name) }
            } else {
                adminAllKeys = incoming
            }
        }
        adminCursor = page.cursor
        adminListComplete = page.list_complete ?? true
    }

    /// DELETE /<key>. Returns an error message, or nil on success.
    @discardableResult
    func adminDelete(_ key: String) async -> String? {
        guard let req = request(Self.encodePath(key), method: "DELETE") else { return "Invalid Worker URL." }
        deletingKeys.insert(key)
        defer { deletingKeys.remove(key) }
        do {
            let (_, http) = try await send(req)
            guard (200..<300).contains(http.statusCode) else {
                reportIfBadToken(http.statusCode, sent: req.value(forHTTPHeaderField: "X-Auth-Token") ?? "")
                return http.statusCode == 401 ? "Not allowed: unlock Admin first." : "Delete failed (HTTP \(http.statusCode))."
            }
            withAnimation(.snappy) {
                adminAllKeys.removeAll { $0.name == key }
                kvKeys.removeAll { $0.name == key }
            }
            if lastUploadedKey == key { lastUploadedKey = nil; lastUploadedURL = nil; lastUploadStats = nil }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return nil
        } catch {
            return Self.message(error)
        }
    }

    func adminExportJSON() -> String {
        let payload = adminAllKeys.map { k -> [String: Any] in
            var d: [String: Any] = ["name": k.name]
            if let m = k.metadata {
                if let s = m.size { d["size"] = s }
                if let c = m.createdAt { d["createdAt"] = c }
                if let t = m.contentType { d["contentType"] = t }
            }
            return d
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else { return "[]" }
        return str
    }

    // MARK: - Formatting

    func fmt(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    func fmtDate(_ iso: String?) -> String {
        guard let iso else { return "unknown" }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = f.date(from: iso)
        if date == nil {
            f.formatOptions = [.withInternetDateTime]
            date = f.date(from: iso)
        }
        guard let date else { return iso }
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .abbreviated
        return rel.localizedString(for: date, relativeTo: Date())
    }

    func meta(_ key: EdgeListKey) -> String {
        var parts: [String] = []
        if let s = key.metadata?.size { parts.append(fmt(s)) }
        if let c = key.metadata?.createdAt { parts.append(fmtDate(c)) }
        if let t = key.metadata?.contentType, !t.isEmpty { parts.append(t) }
        return parts.joined(separator: " · ")
    }
}
