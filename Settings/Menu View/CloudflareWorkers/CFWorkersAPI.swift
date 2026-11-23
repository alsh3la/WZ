//
//  CFWorkersAPI.swift
//  Grim · Cloudflare Workers
//
//  Cloudflare Workers REST client (works on the Workers Free plan; only an API token is needed).
//  The token is API Manager's `.cloudflareWorkers` provider (local override or keys.json on R2), used through
//  APIKeyResolver.withKey, so a revoked token gets one resync + one retry. It is never logged.
//
//    List Workers            GET    /accounts/{a}/workers/scripts
//    Account subdomain       GET    /accounts/{a}/workers/subdomain                  (→ name.<sub>.workers.dev)
//    workers.dev on / off    GET/POST /accounts/{a}/workers/scripts/{n}/subdomain    {"enabled": Bool}
//    Code (read)             GET    /accounts/{a}/workers/scripts/{n}/content/v2     (raw, or multipart for modules)
//    Code (replace)          PUT    /accounts/{a}/workers/scripts/{n}/content        (multipart; bindings untouched)
//    Create                  PUT    /accounts/{a}/workers/scripts/{n}                (multipart + metadata/bindings)
//    Delete                  DELETE /accounts/{a}/workers/scripts/{n}
//    Secrets                 GET/PUT /accounts/{a}/workers/scripts/{n}/secrets, DELETE …/secrets/{name}
//    KV namespaces           GET    /accounts/{a}/storage/kv/namespaces              (for the New Worker binding)
//
//  Token permissions: Account › Workers Scripts › Edit (Read is enough to list). Workers KV Storage › Read to
//  pick a KV namespace. Account Settings › Read lets the account be found automatically.
//

import Foundation

// MARK: - Models

nonisolated struct CFWorkerScript: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let created_on: String?
    let modified_on: String?
    let usage_model: String?
    let handlers: [String]?
    let compatibility_date: String?
    let has_modules: Bool?

    var createdDate: Date? { CFWorkersDates.parse(created_on) }
    var modifiedDate: Date? { CFWorkersDates.parse(modified_on) }
}

nonisolated struct CFWorkerSecret: Decodable, Identifiable, Hashable, Sendable {
    let name: String
    let type: String?
    var id: String { name }
}

nonisolated struct CFAccount: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String?
}

nonisolated struct CFKVNamespace: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
}

/// The Worker's code as fetched. `editable` is false for Workers made of several modules or non-UTF-8 parts:
/// replacing the content with one file would drop the others.
nonisolated struct CFWorkerCode: Sendable, Equatable {
    var fileName: String
    var isModule: Bool
    var text: String
    var editable: Bool
    var otherParts: [String]
}

nonisolated enum CFWorkersError: LocalizedError, Sendable {
    case noAccount
    case badName
    case exists(String)
    case api(Int, String)
    /// Cloudflare code 10000: the token is valid but may not use this account's Workers.
    case permission
    /// Upload Site › Keep Code, but the code is several files or service-worker syntax.
    case cannotKeepCode
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .noAccount: return "Set your Cloudflare Account ID (Workers › Account)."
        case .badName: return "Use lowercase letters, numbers and dashes (up to 63), starting and ending with a letter or number."
        case .exists(let n): return "A Worker named “\(n)” already exists."
        case .api(let status, let message): return message.isEmpty ? "Cloudflare answered HTTP \(status)." : message
        case .permission: return "Cloudflare: Authentication error (10000). The token can't use this account's Workers."
        case .cannotKeepCode: return "This Worker's code can't be re-uploaded from here (several files, or service-worker syntax). Choose Files Only, or deploy the files with Wrangler."
        case .decoding(let what): return "Unexpected answer from Cloudflare (\(what))."
        }
    }
}

nonisolated enum CFWorkersDates {
    static func parse(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// Today in UTC as yyyy-MM-dd (a compatibility date Cloudflare accepts).
    static var today: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
}

// MARK: - Account ID

/// The Account ID is a public identifier, kept in UserDefaults. Order: saved here › the R2 sign-in's account ›
/// the only account the token can see (GET /accounts, saved once found).
nonisolated enum CFWorkersAccount {
    static let storageKey = "cfworkers.accountID"

    static var saved: String? {
        let v = UserDefaults.standard.string(forKey: storageKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (v?.isEmpty ?? true) ? nil : v
    }

    static func save(_ id: String?) {
        let v = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if v.isEmpty { UserDefaults.standard.removeObject(forKey: storageKey) }
        else { UserDefaults.standard.set(v, forKey: storageKey) }
    }

    static var fromR2: String? {
        guard let c = try? R2AuthManager.shared.requireCredentials() else { return nil }
        let id: String? = c.accountId
        return (id?.isEmpty ?? true) ? nil : id
    }

    static var known: String? { saved ?? fromR2 }

    /// Known ID, else asks Cloudflare (needs a token that sees exactly one account) and saves it.
    static func resolve() async throws -> String {
        if let id = known { return id }
        let id = try await APIKeyResolver.shared.withKey(.cloudflareWorkers) { key in
            try await CloudflareAPI.soleAccountId(token: key.reveal())
        }
        save(id)
        return id
    }
}

// MARK: - Client

actor CFWorkersAPI {
    static let shared = CFWorkersAPI()

    static let base = "https://api.cloudflare.com/client/v4"
    let session: URLSession

    private init() {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 30
        session = URLSession(configuration: c)
    }

    /// Lowercase letters, digits and dashes, 1–63, no leading / trailing dash.
    nonisolated static func isValidName(_ name: String) -> Bool {
        name.range(of: #"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#, options: .regularExpression) != nil
    }

    // MARK: Read

    func listWorkers() async throws -> [CFWorkerScript] {
        let a = try await CFWorkersAccount.resolve()
        return try await json([CFWorkerScript].self, "GET", "/accounts/\(a)/workers/scripts")
            .sorted { ($0.modifiedDate ?? .distantPast) > ($1.modifiedDate ?? .distantPast) }
    }

    /// The account's workers.dev subdomain ("alsh3la" → name.alsh3la.workers.dev). nil when none is set up;
    /// throws when Cloudflare refused (so "no subdomain" is never shown for a permission problem).
    func accountSubdomain() async throws -> String? {
        struct R: Decodable { let subdomain: String? }
        let a = try await CFWorkersAccount.resolve()
        do {
            return try await json(R.self, "GET", "/accounts/\(a)/workers/subdomain").subdomain
        } catch CFWorkersError.api(let status, _) where status == 404 {
            return nil
        }
    }

    // MARK: Diagnosis (after code 10000)

    /// Accounts this token can see (GET /accounts).
    func accounts() async throws -> [CFAccount] {
        try await json([CFAccount].self, "GET", "/accounts?per_page=50")
    }

    /// nil when the token verifies as active; otherwise a short reason.
    func tokenProblem() async -> String? {
        do {
            _ = try await APIKeyResolver.shared.withKey(.cloudflareWorkers) { key in
                try await CloudflareAPI.verifyToken(key.reveal(), accountId: CFWorkersAccount.known)
            }
            return nil
        } catch {
            return APIKeyRedaction.scrub((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func isOnWorkersDev(_ name: String) async throws -> Bool {
        struct R: Decodable { let enabled: Bool }
        let a = try await CFWorkersAccount.resolve()
        return try await json(R.self, "GET", "/accounts/\(a)/workers/scripts/\(Self.seg(name))/subdomain").enabled
    }

    func setWorkersDev(_ name: String, enabled: Bool) async throws {
        struct R: Decodable { let enabled: Bool }
        let a = try await CFWorkersAccount.resolve()
        let body = try JSONSerialization.data(withJSONObject: ["enabled": enabled])
        _ = try await json(R.self, "POST", "/accounts/\(a)/workers/scripts/\(Self.seg(name))/subdomain",
                           body: body, contentType: "application/json")
    }

    func secrets(_ name: String) async throws -> [CFWorkerSecret] {
        let a = try await CFWorkersAccount.resolve()
        return try await json([CFWorkerSecret].self, "GET", "/accounts/\(a)/workers/scripts/\(Self.seg(name))/secrets")
            .sorted { $0.name < $1.name }
    }

    func kvNamespaces() async throws -> [CFKVNamespace] {
        let a = try await CFWorkersAccount.resolve()
        return try await json([CFKVNamespace].self, "GET", "/accounts/\(a)/storage/kv/namespaces?per_page=100")
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// The Worker's code. Multipart answers (module Workers) are split; the entry point is picked by the
    /// `cf-entrypoint` header, else the first JavaScript part.
    func code(_ name: String, hasModules: Bool?) async throws -> CFWorkerCode {
        let a = try await CFWorkersAccount.resolve()
        let (data, http) = try await raw("GET", "/accounts/\(a)/workers/scripts/\(Self.seg(name))/content/v2")
        let type = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        let entry = http.value(forHTTPHeaderField: "cf-entrypoint")

        if type.lowercased().contains("multipart/"), let boundary = Self.boundary(type) {
            let parts = Self.multipart(data, boundary: boundary)
            guard !parts.isEmpty else { throw CFWorkersError.decoding("content") }
            let main = parts.first { $0.name == entry || $0.fileName == entry }
                ?? parts.first { $0.isScript }
                ?? parts[0]
            let text = String(data: main.body, encoding: .utf8)
            let others = parts.filter { $0 !== main }.map { $0.fileName ?? $0.name ?? "part" }
            return CFWorkerCode(fileName: main.fileName ?? main.name ?? "worker.js",
                                isModule: main.contentType?.contains("module") ?? (hasModules ?? true),
                                text: text ?? "// This file isn't UTF-8 text.",
                                editable: text != nil && others.isEmpty && main.isScript,
                                otherParts: others)
        }
        guard let text = String(data: data, encoding: .utf8) else { throw CFWorkersError.decoding("content") }
        let isModule = type.contains("module") || (hasModules ?? text.contains("export default"))
        return CFWorkerCode(fileName: entry ?? "worker.js", isModule: isModule, text: text,
                            editable: true, otherParts: [])
    }

    // MARK: Write

    /// Replaces the code only (bindings, secrets, routes and settings stay). Live as soon as it returns.
    func replaceCode(_ name: String, code: CFWorkerCode) async throws {
        let a = try await CFWorkersAccount.resolve()
        let meta: [String: Any] = code.isModule ? ["main_module": code.fileName] : ["body_part": code.fileName]
        var form = Multipart()
        form.json("metadata", meta)
        form.file(code.fileName, data: Data(code.text.utf8),
                  type: code.isModule ? "application/javascript+module" : "application/javascript")
        var headers = [code.isModule ? "CF-WORKER-MAIN-MODULE-PART" : "CF-WORKER-BODY-PART": code.fileName]
        headers["Content-Type"] = form.contentType
        _ = try await raw("PUT", "/accounts/\(a)/workers/scripts/\(Self.seg(name))/content",
                          body: form.finish(), headers: headers)
    }

    /// Creates a new module Worker. Refuses a name that exists (a PUT would replace its bindings).
    func create(_ name: String, code: String, kv: (binding: String, namespaceID: String)?, existing: [String]) async throws {
        guard Self.isValidName(name) else { throw CFWorkersError.badName }
        guard !existing.contains(name) else { throw CFWorkersError.exists(name) }
        let a = try await CFWorkersAccount.resolve()
        var meta: [String: Any] = ["main_module": "worker.js", "compatibility_date": CFWorkersDates.today]
        if let kv {
            meta["bindings"] = [["type": "kv_namespace", "name": kv.binding, "namespace_id": kv.namespaceID]]
        }
        var form = Multipart()
        form.json("metadata", meta)
        form.file("worker.js", data: Data(code.utf8), type: "application/javascript+module")
        _ = try await raw("PUT", "/accounts/\(a)/workers/scripts/\(Self.seg(name))",
                          body: form.finish(), headers: ["Content-Type": form.contentType])
    }

    func delete(_ name: String) async throws {
        let a = try await CFWorkersAccount.resolve()
        _ = try await raw("DELETE", "/accounts/\(a)/workers/scripts/\(Self.seg(name))")
    }

    /// Adds or replaces a secret. The value is sent once and never kept or logged.
    func putSecret(_ worker: String, name: String, value: String) async throws {
        let a = try await CFWorkersAccount.resolve()
        let body = try JSONSerialization.data(withJSONObject: ["name": name, "text": value, "type": "secret_text"])
        _ = try await raw("PUT", "/accounts/\(a)/workers/scripts/\(Self.seg(worker))/secrets",
                          body: body, headers: ["Content-Type": "application/json"])
    }

    func deleteSecret(_ worker: String, name: String) async throws {
        let a = try await CFWorkersAccount.resolve()
        _ = try await raw("DELETE", "/accounts/\(a)/workers/scripts/\(Self.seg(worker))/secrets/\(Self.seg(name))")
    }

    // MARK: Transport

    struct APIErrorDTO: Decodable { let code: Int?; let message: String? }
    struct ErrorsOnly: Decodable { let errors: [APIErrorDTO]? }
    struct Envelope<T: Decodable>: Decodable {
        let success: Bool?
        let errors: [APIErrorDTO]?
        let result: T?
    }

    func json<T: Decodable>(_ type: T.Type, _ method: String, _ path: String,
                                    body: Data? = nil, contentType: String? = nil) async throws -> T {
        var headers: [String: String] = [:]
        if let contentType { headers["Content-Type"] = contentType }
        let (data, _) = try await raw(method, path, body: body, headers: headers)
        guard let env = try? JSONDecoder().decode(Envelope<T>.self, from: data), let result = env.result else {
            throw CFWorkersError.decoding(path.split(separator: "/").last.map(String.init) ?? path)
        }
        return result
    }

    /// One authenticated call through API Manager. Bad-token answers become `APIKeyError.unauthorized`
    /// (resync + retry once); a missing permission is reported as Cloudflare's own message instead.
    func raw(_ method: String, _ path: String, body: Data? = nil,
                     headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: Self.base + path) else { throw URLError(.badURL) }
        let session = self.session
        return try await APIKeyResolver.shared.withKey(.cloudflareWorkers) { key in
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.setValue("Bearer \(key.reveal())", forHTTPHeaderField: "Authorization")
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            req.httpBody = body
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard (200..<300).contains(http.statusCode) else {
                let env = try? JSONDecoder().decode(ErrorsOnly.self, from: data)
                let first = env?.errors?.first
                if Self.isBadToken(status: http.statusCode, code: first?.code, message: first?.message) {
                    throw APIKeyError.unauthorized(.cloudflareWorkers, http.statusCode)
                }
                if first?.code == 10000 { throw CFWorkersError.permission }
                let message = (env?.errors ?? []).compactMap { e in
                    e.message.map { m in e.code.map { "\(m) (\($0))" } ?? m }
                }.joined(separator: " · ")
                throw CFWorkersError.api(http.statusCode, APIKeyRedaction.scrub(message))
            }
            return (data, http)
        }
    }

    /// 401, or Cloudflare's invalid-token codes (6003 / 6111 / 9106 / 9109) or messages. Code 10000
    /// ("Authentication error") usually means a missing permission, so it is not treated as a bad token.
    private nonisolated static func isBadToken(status: Int, code: Int?, message: String?) -> Bool {
        if status == 401 { return true }
        if let code, [6003, 6111, 9106, 9109].contains(code) { return true }
        let m = (message ?? "").lowercased()
        return m.contains("invalid api token") || m.contains("invalid access token")
    }

    nonisolated static func seg(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
    }

    // MARK: Multipart

    struct Multipart {
        let boundary = "grim-" + UUID().uuidString
        private var data = Data()
        var contentType: String { "multipart/form-data; boundary=\(boundary)" }

        mutating func json(_ name: String, _ object: [String: Any]) {
            let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
            part(name: name, fileName: "\(name).json", type: "application/json", body: body)
        }

        mutating func file(_ name: String, data: Data, type: String) {
            part(name: name, fileName: name, type: type, body: data)
        }

        /// A plain form field (no filename), e.g. a base64 asset keyed by its hash.
        mutating func field(_ name: String, value: Data, type: String) {
            data.append(Data("--\(boundary)\r\n".utf8))
            data.append(Data("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(name)\"\r\n".utf8))
            data.append(Data("Content-Type: \(type)\r\n\r\n".utf8))
            data.append(value)
            data.append(Data("\r\n".utf8))
        }

        private mutating func part(name: String, fileName: String, type: String, body: Data) {
            data.append(Data("--\(boundary)\r\n".utf8))
            data.append(Data("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(fileName)\"\r\n".utf8))
            data.append(Data("Content-Type: \(type)\r\n\r\n".utf8))
            data.append(body)
            data.append(Data("\r\n".utf8))
        }

        func finish() -> Data { data + Data("--\(boundary)--\r\n".utf8) }
    }

    private final class Part {
        var name: String?
        var fileName: String?
        var contentType: String?
        var body = Data()
        var isScript: Bool {
            let t = (contentType ?? "").lowercased()
            let f = (fileName ?? name ?? "").lowercased()
            return t.contains("javascript") || f.hasSuffix(".js") || f.hasSuffix(".mjs") || f.hasSuffix(".cjs")
        }
    }

    private nonisolated static func boundary(_ contentType: String) -> String? {
        for piece in contentType.split(separator: ";") {
            let kv = piece.trimmingCharacters(in: .whitespaces)
            if kv.lowercased().hasPrefix("boundary=") {
                return String(kv.dropFirst("boundary=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return nil
    }

    private nonisolated static func multipart(_ data: Data, boundary: String) -> [Part] {
        let delimiter = Data("--\(boundary)".utf8)
        let headerEnd = Data("\r\n\r\n".utf8)
        var parts: [Part] = []
        var cursor = data.startIndex
        guard let first = data.range(of: delimiter, in: cursor..<data.endIndex) else { return [] }
        cursor = first.upperBound
        while cursor < data.endIndex {
            if data[cursor...].starts(with: Data("--".utf8)) { break }   // closing delimiter
            guard let next = data.range(of: delimiter, in: cursor..<data.endIndex) else { break }
            var chunk = data[cursor..<next.lowerBound]
            if chunk.starts(with: Data("\r\n".utf8)) { chunk = chunk.dropFirst(2) }
            if chunk.suffix(2) == Data("\r\n".utf8) { chunk = chunk.dropLast(2) }
            if let split = chunk.range(of: headerEnd) {
                let part = Part()
                let head = String(decoding: chunk[chunk.startIndex..<split.lowerBound], as: UTF8.self)
                for line in head.components(separatedBy: "\r\n") {
                    let lower = line.lowercased()
                    if lower.hasPrefix("content-disposition:") {
                        part.name = Self.attribute("name", in: line)
                        part.fileName = Self.attribute("filename", in: line)
                    } else if lower.hasPrefix("content-type:") {
                        part.contentType = String(line.dropFirst("content-type:".count)).trimmingCharacters(in: .whitespaces)
                    }
                }
                part.body = Data(chunk[split.upperBound...])
                parts.append(part)
            }
            cursor = next.upperBound
        }
        return parts
    }

    private nonisolated static func attribute(_ key: String, in line: String) -> String? {
        // `name="…"` must not match inside `filename="…"`.
        guard let r = line.range(of: "(?<![A-Za-z])" + key + "=\"", options: [.regularExpression, .caseInsensitive])
        else { return nil }
        let rest = line[r.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }
}
