//
//  R2BucketAPI.swift
//  R2Engine
//
//  Bucket management.
//   • list   — Cloudflare Native API when a token is present, otherwise (or if the
//              token lacks R2 permission) falls back to S3 ListBuckets, so users who
//              only have Access Key + Secret can still see their buckets.
//   • create / get — Native API (needs token).
//   • delete — empties via the S3 API (batch DeleteObjects), then Native DELETE.
//

import Foundation

public final class R2BucketAPI: @unchecked Sendable {

    public let credentials: R2Credentials
    public let session: URLSession
    private let engine: R2Engine

    public static let validLocationHints: Set<String> = ["apac", "eeur", "enam", "weur", "wnam", "oc"]

    public init(credentials: R2Credentials, session: URLSession = .shared) throws {
        guard !credentials.accountId.r2Trimmed.isEmpty else { throw R2Error.missingAccountId }
        self.credentials = credentials
        self.session = session
        self.engine = R2Engine(credentials: credentials, session: session)
    }

    public var supportsNativeAPI: Bool { credentials.supportsBucketManagement }

    private func requireToken() throws -> String {
        guard let t = credentials.apiToken?.r2Trimmed, !t.isEmpty else { throw R2Error.missingApiToken }
        return t
    }

    // MARK: - List

    public func listBuckets() async throws -> [R2Bucket] {
        guard supportsNativeAPI else { return try await engine.listBuckets() }
        do {
            return try await listBucketsNative()
        } catch let e as R2Error {
            switch e {
            case .cancelled, .requestTimeout, .ioError: throw e
            default: return try await engine.listBuckets()   // token lacks R2 scope / shape changed
            }
        }
    }

    private func listBucketsNative() async throws -> [R2Bucket] {
        let data = try await send("GET", "/buckets", query: [URLQueryItem(name: "per_page", value: "1000")])
        let decoder = JSONDecoder()
        if let env = try? decoder.decode(Envelope<BucketList>.self, from: data), env.success, let r = env.result {
            return r.buckets.map(\.model)
        }
        let env = try decode(Envelope<[BucketDTO]>.self, from: data)
        return try unwrap(env).map(\.model)
    }

    // MARK: - Create / get

    public func createBucket(name: String, locationHint: String? = nil) async throws -> R2Bucket {
        let n = name.r2Trimmed
        try Self.validate(bucketName: n)
        var body: [String: Any] = ["name": n]
        if let hint = try Self.normalize(locationHint: locationHint) { body["locationHint"] = hint }
        let data = try await send("POST", "/buckets", body: try JSONSerialization.data(withJSONObject: body))
        return try unwrap(try decode(Envelope<BucketDTO>.self, from: data)).model
    }

    public func getBucket(name: String) async throws -> R2Bucket {
        let data = try await send("GET", "/buckets/\(name.r2PercentEncoded())")
        return try unwrap(try decode(Envelope<BucketDTO>.self, from: data)).model
    }

    // MARK: - Delete / empty

    /// `force: true` empties the bucket first (S3 batch delete), then deletes it.
    public func deleteBucket(name: String, force: Bool = false) async throws {
        _ = try requireToken()
        let n = name.r2Trimmed
        guard !n.isEmpty else { throw R2Error.bucketMissing }
        if force { try await emptyBucket(name: n) }
        _ = try await send("DELETE", "/buckets/\(n.r2PercentEncoded())")
    }

    /// Removes every object through the S3 API (1000 keys per request).
    public func emptyBucket(name: String) async throws {
        var previousFirstKey: String?
        while true {
            try Task.checkCancellation()
            let page = try await engine.listObjects(bucket: name, prefix: nil, delimiter: nil, maxKeys: 1000)
            let keys = page.objects.map(\.key)
            guard let first = keys.first else { return }
            // Guard against an endless loop if deletes silently do nothing.
            if first == previousFirstKey { throw R2Error.ioError("Bucket couldn't be emptied (objects still present).") }
            previousFirstKey = first
            try await engine.deleteObjects(bucket: name, keys: keys)
        }
    }

    // MARK: - Validation

    static func validate(bucketName n: String) throws {
        let ok = (3...63).contains(n.count)
            && n.range(of: "^[a-z0-9][a-z0-9-]*[a-z0-9]$", options: .regularExpression) != nil
        guard ok else {
            throw R2Error.invalidInput("Bucket names must be 3–63 characters: lowercase letters, numbers and hyphens, starting and ending with a letter or number.")
        }
    }

    /// Accepts "WNAM", " wnam ", "" → `"wnam"` / nil. Unknown values are rejected up front.
    static func normalize(locationHint: String?) throws -> String? {
        guard let raw = locationHint?.r2Trimmed.lowercased(), !raw.isEmpty else { return nil }
        guard validLocationHints.contains(raw) else {
            throw R2Error.invalidInput("Location hint must be one of: APAC, EEUR, ENAM, WEUR, WNAM, OC.")
        }
        return raw
    }

    // MARK: - Native API models (one envelope for every endpoint)

    private struct APIError: Decodable { let code: Int?; let message: String }

    private struct Envelope<T: Decodable>: Decodable {
        let success: Bool
        let errors: [APIError]?
        let result: T?
    }

    private struct BucketList: Decodable { let buckets: [BucketDTO] }

    private struct BucketDTO: Decodable {
        let name: String
        let creationDate: String?
        let location: String?
        enum CodingKeys: String, CodingKey { case name, creationDate = "creation_date", location }
        var model: R2Bucket {
            R2Bucket(name: name,
                     creationDate: creationDate.flatMap { R2DateFormatter.parseISO8601($0) },
                     location: location)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw R2Error.decoding(error.localizedDescription) }
    }

    private func unwrap<T>(_ env: Envelope<T>) throws -> T {
        guard env.success else { throw R2Error.api(env.errors?.first?.message ?? "Unknown Cloudflare API error.") }
        guard let r = env.result else { throw R2Error.decoding("Cloudflare response had no result.") }
        return r
    }

    // MARK: - Networking

    private func send(_ method: String, _ path: String,
                      query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        let token = try requireToken()
        let account = credentials.accountId.r2Trimmed.r2PercentEncoded()
        var comps = URLComponents(string: "https://api.cloudflare.com/client/v4/accounts/\(account)/r2\(path)")
        if !query.isEmpty { comps?.queryItems = query }
        guard let url = comps?.url else { throw R2Error.invalidURL("Cloudflare API: \(path)") }

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let j = credentials.jurisdiction?.r2Trimmed.lowercased(), !j.isEmpty, j != "default" {
            req.setValue(j, forHTTPHeaderField: "cf-r2-jurisdiction")
        }
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: req) }
        catch { throw R2Error.from(error) }
        guard let http = response as? HTTPURLResponse else { throw R2Error.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            // Cloudflare error JSON → readable message, keeping the status for reauth logic.
            let msg = (try? JSONDecoder().decode(Envelope<Empty>.self, from: data))?.errors?.first?.message
                ?? String(data: data.prefix(512), encoding: .utf8) ?? ""
            throw R2Error.httpError(status: http.statusCode, body: msg,
                                    requestId: http.value(forHTTPHeaderField: "cf-ray"))
        }
        return data
    }

    private struct Empty: Decodable {}
}