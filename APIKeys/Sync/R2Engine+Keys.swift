//
//  R2Engine+Keys.swift
//  Grim · API Keys
//
//  keys.json transport on top of the existing R2 engine (no change to R2Engine.swift):
//    • ephemeral session: no URLCache, no cookies, so signed responses are never stored
//    • conditional GET with If-None-Match (304 = unchanged)
//    • signing with a clock offset, and RequestTimeTooSkewed surfaced with the server's Date
//

import Foundation

nonisolated enum R2KeysTransportError: Error, Sendable {
    /// R2 said the request time is too far from its clock. Carries the server's Date header.
    case clockSkewed(Date?)
}

extension R2Engine {

    enum ConditionalResult: Sendable {
        case notModified
        case modified(Data, etag: String?)
    }

    /// Engine on an ephemeral session, for keys.json only.
    static func ephemeral(credentials: R2Credentials) -> R2Engine {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        return R2Engine(credentials: credentials, session: URLSession(configuration: config))
    }

    func getObjectConditional(bucket: String, key: String, ifNoneMatch: String?,
                              clockOffset: TimeInterval) async throws -> ConditionalResult {
        var request = URLRequest(url: try makeURL(bucket: bucket, key: key))
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let ifNoneMatch, !ifNoneMatch.isEmpty { request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match") }
        try signer.sign(request: &request, payload: Data(), now: Date().addingTimeInterval(clockOffset))

        let (data, http) = try await send(request)
        if http.statusCode == 304 { return .notModified }
        if (200...299).contains(http.statusCode) {
            return .modified(data, etag: http.value(forHTTPHeaderField: "ETag"))
        }
        throw Self.keysError(http, data)
    }

    /// PUTs keys.json (small, in memory, signed payload).
    func putKeysObject(bucket: String, key: String, data: Data, clockOffset: TimeInterval) async throws {
        var request = URLRequest(url: try makeURL(bucket: bucket, key: key))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        try signer.sign(request: &request, payload: data, now: Date().addingTimeInterval(clockOffset))
        request.httpBody = data
        let (body, http) = try await send(request)
        guard (200...299).contains(http.statusCode) else { throw Self.keysError(http, body) }
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let result: (Data, URLResponse)
        do { result = try await session.data(for: request) }
        catch { throw R2Error.from(error) }
        guard let http = result.1 as? HTTPURLResponse else { throw R2Error.invalidResponse }
        return (result.0, http)
    }

    private static func keysError(_ http: HTTPURLResponse, _ body: Data) -> Error {
        let text = String(data: body.prefix(8192), encoding: .utf8) ?? ""
        if text.contains("<Code>RequestTimeTooSkewed</Code>") {
            let serverDate = http.value(forHTTPHeaderField: "Date")
                .flatMap { R2HTTPDateFormatter.httpFormatter.date(from: $0) }
            return R2KeysTransportError.clockSkewed(serverDate)
        }
        return R2Error.fromHTTP(status: http.statusCode, body: body,
                                requestId: http.value(forHTTPHeaderField: "cf-ray"))
    }
}
