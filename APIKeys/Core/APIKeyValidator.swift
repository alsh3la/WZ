//
//  APIKeyValidator.swift
//  Grim · API Keys
//
//  "Test key" per provider. Free checks run directly; costly ones (ImgBB) are only called
//  after the user confirms in the detail screen.
//

import Foundation

nonisolated enum APIKeyValidationResult: Sendable, Equatable {
    case valid
    case invalid(Int)
    case unknown(String)

    var label: String {
        switch self {
        case .valid: return "Valid"
        case .invalid(let code): return "Rejected (HTTP \(code))"
        case .unknown(let why): return why
        }
    }
}

nonisolated enum APIKeyValidator {

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    /// 1×1 transparent PNG.
    private static let tinyPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="

    static func validate(_ id: APIProviderID, key: APISecret?) async -> APIKeyValidationResult {
        switch id {
        case .serpApi:      return await serpApi(key)
        case .imgbb:        return await imgbb(key)
        case .cloudflare:   return await cloudflare()
        case .openWebNinja: return .unknown("No free check. Run a search to test it.")
        case .omdb:         return await omdb(key)
        case .tmdb:         return await tmdb(key)
        case .gemini:       return await gemini(key)
        case .github:       return await github()
        case .edgePush:     return await edgePush(key)
        case .cloudflareWorkers: return await cloudflareWorkers(key)
        case .freeAI:       return .unknown("No free check. Run a request to test it.")
        default:            return .unknown("No check for this provider.")
        }
    }

    private static func serpApi(_ key: APISecret?) async -> APIKeyValidationResult {
        guard let key else { return .unknown("No key to test.") }
        var c = URLComponents(string: "https://serpapi.com/account.json")!
        c.queryItems = [URLQueryItem(name: "api_key", value: key.reveal())]
        guard let url = c.url else { return .unknown("Bad URL.") }
        return await status(of: URLRequest(url: url))
    }

    private static func imgbb(_ key: APISecret?) async -> APIKeyValidationResult {
        guard let key else { return .unknown("No key to test.") }
        var c = URLComponents(string: "https://api.imgbb.com/1/upload")!
        c.queryItems = [URLQueryItem(name: "key", value: key.reveal()),
                        URLQueryItem(name: "expiration", value: "60")]
        guard let url = c.url else { return .unknown("Bad URL.") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "image", value: tinyPNG)]
        req.httpBody = Data((form.percentEncodedQuery ?? "")
            .replacingOccurrences(of: "+", with: "%2B").utf8)
        return await status(of: req, badKeyOn400: true)
    }

    private static func cloudflare() async -> APIKeyValidationResult {
        guard let creds = try? R2AuthManager.shared.requireCredentials() else { return .unknown("Not signed in to R2.") }
        guard let token = creds.apiToken, !token.isEmpty else {
            return .unknown("Signed in with access keys (no API token to verify).")
        }
        do {
            _ = try await CloudflareAPI.verifyToken(token, accountId: creds.accountId)
            return .valid
        } catch let R2Error.httpError(status, _, _) where status == 401 || status == 403 {
            return .invalid(status)
        } catch {
            return .unknown(APIKeyRedaction.scrub(error))
        }
    }

    /// OMDB answers 200 or 401 with {"Response":"False","Error":"Invalid API key!"}; a 401 can also
    /// mean "Request limit reached!", which is not a bad key.
    private static func omdb(_ key: APISecret?) async -> APIKeyValidationResult {
        guard let key else { return .unknown("No key to test.") }
        var c = URLComponents(string: "https://www.omdbapi.com/")!
        c.queryItems = [URLQueryItem(name: "apikey", value: key.reveal()),
                        URLQueryItem(name: "i", value: "tt0111161")]
        guard let url = c.url else { return .unknown("Bad URL.") }
        do {
            let (data, response) = try await session.data(from: url)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if obj?["Response"] as? String == "True" { return .valid }
            let err = (obj?["Error"] as? String) ?? "HTTP \(code)"
            if err.localizedCaseInsensitiveContains("invalid api key") { return .invalid(code == -1 ? 401 : code) }
            return .unknown(APIKeyRedaction.scrub(err))
        } catch {
            return .unknown(APIKeyRedaction.scrub(error))
        }
    }

    /// GET /3/authentication: free, accepts the v4 token (Bearer) or the v3 key (api_key=).
    private static func tmdb(_ key: APISecret?) async -> APIKeyValidationResult {
        guard let key else { return .unknown("No key to test.") }
        let value = key.reveal()
        var c = URLComponents(string: "https://api.themoviedb.org/3/authentication")!
        let bearer = value.hasPrefix("eyJ")
        if !bearer { c.queryItems = [URLQueryItem(name: "api_key", value: value)] }
        guard let url = c.url else { return .unknown("Bad URL.") }
        var req = URLRequest(url: url)
        if bearer { req.setValue("Bearer \(value)", forHTTPHeaderField: "Authorization") }
        return await status(of: req)
    }

    /// GET /v1beta/models (no tokens used). A bad key is a 400 with API_KEY_INVALID.
    private static func gemini(_ key: APISecret?) async -> APIKeyValidationResult {
        guard let key else { return .unknown("No key to test.") }
        var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1")!)
        req.setValue(key.reveal(), forHTTPHeaderField: "x-goog-api-key")
        return await status(of: req, badKeyOn400: true)
    }

    /// Re-verifies the active GitHub account (GET /user).
    private static func github() async -> APIKeyValidationResult {
        guard let id = GitHubTokenStore.activeID else { return .unknown("No GitHub account.") }
        guard let message = await GitHubAccountStore.shared.verify(id) else { return .valid }
        if message == GitHubAccountError.invalidToken.errorDescription { return .invalid(401) }
        return .unknown(APIKeyRedaction.scrub(message))
    }

    /// GET <worker>/list?limit=1 with X-Auth-Token, the same check Admin › Unlock uses.
    private static func edgePush(_ key: APISecret?) async -> APIKeyValidationResult {
        guard let key else { return .unknown("No key to test.") }
        var raw = UserDefaults.standard.string(forKey: "edgePush.workerURL") ?? ""
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            raw = await MainActor.run { EdgePushViewModel.defaultWorkerURL }
        }
        var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.lowercased().hasPrefix("http") { base = "https://" + base }
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/list?limit=1"), url.host != nil else {
            return .unknown("Set the Worker URL in Edge Push first.")
        }
        var req = URLRequest(url: url)
        req.setValue(key.reveal(), forHTTPHeaderField: "X-Auth-Token")
        return await status(of: req)
    }

    /// Token check (free): /user/tokens/verify, then /accounts/{id}/tokens/verify for account-owned tokens.
    private static func cloudflareWorkers(_ key: APISecret?) async -> APIKeyValidationResult {
        guard let key else { return .unknown("No key to test.") }
        do {
            _ = try await CloudflareAPI.verifyToken(key.reveal(), accountId: CFWorkersAccount.known)
            return .valid
        } catch let R2Error.httpError(status, _, _) where status == 401 || status == 403 {
            return .invalid(status)
        } catch {
            return .unknown(APIKeyRedaction.scrub(error))
        }
    }

    private static func status(of request: URLRequest, badKeyOn400: Bool = false) async -> APIKeyValidationResult {
        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            if (200..<300).contains(code) { return .valid }
            if code == 401 || code == 403 { return .invalid(code) }
            if badKeyOn400, code == 400,
               let text = String(data: data.prefix(2048), encoding: .utf8)?.lowercased(),
               text.contains("key") { return .invalid(code) }
            return .unknown("HTTP \(code)")
        } catch {
            return .unknown(APIKeyRedaction.scrub(error))
        }
    }
}
