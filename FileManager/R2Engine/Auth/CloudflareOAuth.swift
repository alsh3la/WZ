//
//  CloudflareOAuth.swift
//  R2Engine
//
//  • CloudflareAPI — small Native-API client: verify tokens, find the account.
//    (The OAuth sign-in that used to live here was removed.)
//
//  R2 S3 credentials are DERIVED from an API token (documented by Cloudflare):
//      Access Key ID     = the token's id          (GET /user/tokens/verify → result.id)
//      Secret Access Key = SHA-256 hex of the token value
//

import Foundation

// MARK: - Cloudflare Native API helpers

public enum CloudflareAPI {

    static let base = "https://api.cloudflare.com/client/v4"

    private struct APIError: Decodable { let code: Int?; let message: String }
    private struct Envelope<T: Decodable>: Decodable {
        let success: Bool
        let errors: [APIError]?
        let result: T?
    }

    static func perform(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw R2Error.invalidResponse }
            return (data, http)
        } catch {
            throw R2Error.from(error)
        }
    }

    private static func call<T: Decodable>(_ type: T.Type,
                                           method: String = "GET",
                                           path: String,
                                           token: String,
                                           body: [String: Any]? = nil) async throws -> T {
        guard let url = URL(string: base + path) else { throw R2Error.invalidURL(path) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, http) = try await perform(req)
        let env = try? JSONDecoder().decode(Envelope<T>.self, from: data)
        guard (200...299).contains(http.statusCode) else {
            let msg = env?.errors?.first?.message ?? String(data: data.prefix(512), encoding: .utf8) ?? ""
            throw R2Error.httpError(status: http.statusCode, body: msg,
                                    requestId: http.value(forHTTPHeaderField: "cf-ray"))
        }
        guard let env else { throw R2Error.decoding("Unexpected response from \(path)") }
        guard env.success, let result = env.result else {
            throw R2Error.api(env.errors?.first?.message ?? "Unknown Cloudflare API error.")
        }
        return result
    }

    // MARK: Token verification → S3 Access Key ID

    private struct Verified: Decodable { let id: String; let status: String? }

    /// Returns the token's id, which is the R2 Access Key ID. User-owned tokens verify at
    /// `/user/tokens/verify`; account-owned tokens at `/accounts/{id}/tokens/verify`.
    static func verifyToken(_ token: String, accountId: String?) async throws -> String {
        func check(_ v: Verified) throws -> String {
            if let s = v.status, s != "active" { throw R2Error.api("This API token is \(s).") }
            return v.id
        }
        do {
            return try check(try await call(Verified.self, path: "/user/tokens/verify", token: token))
        } catch let e as R2Error {
            switch e {
            case .cancelled, .requestTimeout, .ioError: throw e
            default:
                guard let acct = accountId?.r2Trimmed, !acct.isEmpty else { throw e }
                return try check(try await call(Verified.self,
                                                path: "/accounts/\(acct.r2PercentEncoded())/tokens/verify",
                                                token: token))
            }
        }
    }

    private struct Account: Decodable { let id: String; let name: String? }

    /// The account id, when the token can see exactly one account.
    static func soleAccountId(token: String) async throws -> String {
        let accounts = try await call([Account].self, path: "/accounts", token: token)
        guard let first = accounts.first else { throw R2Error.missingAccountId }
        guard accounts.count == 1 else {
            throw R2Error.invalidInput("This token can see \(accounts.count) accounts — enter the Account ID of the one with your R2 buckets.")
        }
        return first.id
    }
}
