//
//  ClipboardAPIError.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  ClipboardAPIClient.swift
//  Grim
//
//  Talks to the RS Toolkit Cloudflare Worker (src/index.js).
//
//    POST /api/login          {user, pass}  -> {token, exp}      (401 = wrong credentials)
//    GET  /clipboard_entries  Bearer token  -> [entry]           (401 = token missing/expired)
//    GET  /clipboard_folders  Bearer token  -> [folder]
//    POST   /api/clip         add one note     -> {entry}   (idempotent by client-supplied id)
//    PATCH  /api/clip/:id     change one note  -> {entry}   (404 = deleted elsewhere)
//    DELETE /api/clip/:id     remove one note  -> {ok}      (idempotent)
//  Writes never send the whole array, so they cannot overwrite other devices' edits.
//
//  Auth flow
//  • The token lives in the Keychain. The password is NEVER stored.
//  • When there is no token, or a request returns 401, the client clears the stale
//    token and calls `authHandler` (the app shows a login sheet and calls `login`).
//    If that succeeds the original request is retried exactly once.
//    The Worker has no refresh endpoint and the password isn't kept, so
//    "log in again" necessarily means asking the user again.
//  • Concurrent requests (entries + folders) share ONE prompt (`authTask`).
//

import Foundation
import Security

// MARK: - Errors

enum ClipboardAPIError: Error {
    case unauthorized            // still 401 after re-authenticating
    case invalidCredentials      // wrong username / password at login
    case cancelled               // the user dismissed the login sheet
    case notFound                // 404: the note no longer exists
    case rejected(String)        // 400: the server refused the change (message is user-readable)
    case badResponse(Int)        // unexpected HTTP status (-1 = no HTTP response)
    case network(Error)          // offline, timeout, …
    case decoding
}

// MARK: - Write payloads

struct ClipDraft: Encodable {
    var id:       String
    var title:    String
    var text:     String
    var folderId: String
    var pinned:   Bool
}

/// Only non-nil fields are sent (synthesized Encodable skips nil optionals).
struct ClipPatch: Encodable {
    var title:    String?
    var text:     String?
    var folderId: String?     // "" = MAIN
    var pinned:   Bool?
}

private struct EntryEnvelope: Decodable { let entry: ClipEntry }

// MARK: - Keychain (token only)

enum ClipboardKeychain {
    private static let service = "rs.cod.clipboard"
    private static let account = "api-token"

    private static var baseQuery: [String: Any] {
        [kSecClass as String:       kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static var token: String? {
        get {
            var query = baseQuery
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: AnyObject?
            guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
                  let data = out as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            SecItemDelete(baseQuery as CFDictionary)
            guard let value = newValue, let data = value.data(using: .utf8) else { return }
            var add = baseQuery
            add[kSecValueData as String]      = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

// MARK: - Client

actor ClipboardAPIClient {

    /// Your Worker. Change this if you move to a custom domain.
    static let baseURL = URL(string: "https://workplace-clipboard.alsh3la991.workers.dev")!

    /// Presents the login UI. `message` is nil for a first sign-in, or an explanation
    /// (e.g. "Session expired") on re-auth. Returns true once `login` succeeded.
    typealias AuthHandler = @MainActor @Sendable (_ message: String?) async -> Bool

    private let session: URLSession
    private var authHandler: AuthHandler?
    private var authTask: Task<String, Error>?

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.requestCachePolicy        = .reloadIgnoringLocalCacheData
        cfg.waitsForConnectivity      = false
        session = URLSession(configuration: cfg)
    }

    func setAuthHandler(_ handler: AuthHandler?) { authHandler = handler }

    nonisolated var hasToken: Bool { ClipboardKeychain.token != nil }

    nonisolated func signOut() { ClipboardKeychain.token = nil }

    // MARK: Login

    /// Exchanges credentials for a token and stores it in the Keychain.
    func login(user: String, pass: String) async throws {
        var req = URLRequest(url: Self.baseURL.appendingPathComponent("api/login"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["user": user, "pass": pass])

        let (data, resp) = try await send(req)
        guard let http = resp as? HTTPURLResponse else { throw ClipboardAPIError.badResponse(-1) }

        switch http.statusCode {
        case 200:
            guard let obj   = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = obj["token"] as? String, !token.isEmpty
            else { throw ClipboardAPIError.decoding }
            ClipboardKeychain.token = token
        case 401:
            throw ClipboardAPIError.invalidCredentials
        default:
            throw ClipboardAPIError.badResponse(http.statusCode)
        }
    }

    // MARK: Fetch

    func fetchSnapshot() async throws -> ClipboardSnapshot {
        async let entries: [ClipEntry]  = list("clipboard_entries")
        async let folders: [ClipFolder] = list("clipboard_folders")
        return ClipboardSnapshot(entries: try await entries,
                                 folders: try await folders,
                                 savedAt: Date())
    }

    // MARK: Private

    private struct Call {
        let method: String
        let path: String
        var body: Data? = nil
    }

    private func list<T: Decodable>(_ path: String) async throws -> [T] {
        let data = try await request(Call(method: "GET", path: path))
        // Like the website: valid JSON that isn't an array counts as "no items".
        guard let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { throw ClipboardAPIError.decoding }
        guard json is [Any] else { return [] }
        do { return try JSONDecoder().decode([T].self, from: data) }
        catch { throw ClipboardAPIError.decoding }
    }

    // MARK: Writes (one note at a time — the Worker does the merge)

    func createNote(_ draft: ClipDraft) async throws -> ClipEntry {
        let body = try JSONEncoder().encode(draft)
        let data = try await request(Call(method: "POST", path: "api/clip", body: body))
        return try decodeEntry(data)
    }

    func updateNote(id: String, patch: ClipPatch) async throws -> ClipEntry {
        let body = try JSONEncoder().encode(patch)
        let data = try await request(Call(method: "PATCH", path: "api/clip/\(id)", body: body))
        return try decodeEntry(data)
    }

    func deleteNote(id: String) async throws {
        _ = try await request(Call(method: "DELETE", path: "api/clip/\(id)"))
    }

    private func decodeEntry(_ data: Data) throws -> ClipEntry {
        do { return try JSONDecoder().decode(EntryEnvelope.self, from: data).entry }
        catch { throw ClipboardAPIError.decoding }
    }

    /// Request with Bearer token. On 401: re-authenticate once, retry once.
    /// Safe for writes because POST is idempotent by id, PATCH sets absolute values and DELETE is idempotent.
    private func request(_ call: Call) async throws -> Data {
        var token = ClipboardKeychain.token
        if token == nil { token = try await acquireToken(replacing: nil, message: nil) }
        guard let first = token else { throw ClipboardAPIError.unauthorized }

        do {
            return try await perform(call, token: first)
        } catch ClipboardAPIError.unauthorized {
            let fresh = try await acquireToken(replacing: first,
                                               message: "Session expired. Please sign in again.")
            do {
                return try await perform(call, token: fresh)
            } catch ClipboardAPIError.unauthorized {
                if ClipboardKeychain.token == fresh { ClipboardKeychain.token = nil }
                throw ClipboardAPIError.unauthorized
            }
        }
    }

    /// Returns a usable token, prompting the user at most once for any number of
    /// concurrent callers. `stale` is the token that just got rejected (if any).
    private func acquireToken(replacing stale: String?, message: String?) async throws -> String {
        // Another request already re-authenticated while we were waiting.
        if let current = ClipboardKeychain.token, current != stale { return current }
        if let running = authTask { return try await running.value }

        if stale != nil, ClipboardKeychain.token == stale { ClipboardKeychain.token = nil }
        guard let handler = authHandler else { throw ClipboardAPIError.unauthorized }

        let task = Task<String, Error> {
            guard await handler(message), let token = ClipboardKeychain.token else {
                throw ClipboardAPIError.cancelled
            }
            return token
        }
        authTask = task
        defer { authTask = nil }
        return try await task.value
    }

    private func perform(_ call: Call, token: String) async throws -> Data {
        var req = URLRequest(url: Self.baseURL.appendingPathComponent(call.path))
        req.httpMethod = call.method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body = call.body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, resp) = try await send(req)
        guard let http = resp as? HTTPURLResponse else { throw ClipboardAPIError.badResponse(-1) }
        switch http.statusCode {
        case 200..<300: return data
        case 401:       throw ClipboardAPIError.unauthorized
        case 404:       throw ClipboardAPIError.notFound
        case 400:
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw ClipboardAPIError.rejected(msg ?? "The server rejected this change.")
        default:        throw ClipboardAPIError.badResponse(http.statusCode)
        }
    }

    private func send(_ req: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: req)
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw ClipboardAPIError.network(error)
        }
    }
}