//
//  GeminiClient.swift
//  Gemini engine — REST client (streaming + one-shot + model list)
//
//    POST /v1beta/models/{model}:streamGenerateContent?alt=sse
//    POST /v1beta/models/{model}:generateContent
//    GET  /v1beta/models
//
//  The key goes in the `x-goog-api-key` header, never in the URL (URLs end up in logs).
//  A bad key (401 / 403, or 400 API_KEY_INVALID) is reported to API Manager, which resyncs
//  keys.json once; GeminiKeychain.load() then returns the new key on the next request.
//

import Foundation

protocol GeminiBackend: Sendable {
    func stream(model: String, request: GeminiRequest) -> AsyncThrowingStream<GeminiStreamEvent, Error>
    func generate(model: String, request: GeminiRequest) async throws -> GeminiStreamEvent
    func listModels() async throws -> [GeminiModelInfo]
}

final class GeminiClient: GeminiBackend, @unchecked Sendable {

    struct Config: Sendable {
        var baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!
        var timeout: TimeInterval = 90
        /// Extra attempts after a 429 / 5xx that arrived BEFORE any data.
        var maxRetries = 2
        var retryBaseDelay: TimeInterval = 0.8
    }

    private let session: URLSession
    private let config: Config
    private let apiKey: @Sendable () -> String?

    init(session: URLSession = .shared, config: Config = Config(), apiKey: @escaping @Sendable () -> String?) {
        self.session = session
        self.config = config
        self.apiKey = apiKey
    }

    // MARK: Requests

    private func urlRequest(path: String, method: String, body: Data?, query: [URLQueryItem] = []) throws -> URLRequest {
        guard let key = apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { throw GeminiError.missingKey }
        var comps = URLComponents(url: config.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        comps.queryItems = query.isEmpty ? nil : query
        var request = URLRequest(url: comps.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: config.timeout)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    private static func modelPath(_ model: String, action: String) -> String {
        let id = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
        return "models/\(id):\(action)"
    }

    private func delay(for attempt: Int) -> UInt64 {
        UInt64(config.retryBaseDelay * pow(2, Double(attempt - 1)) * 1_000_000_000)
    }

    // MARK: Streaming

    func stream(model: String, request: GeminiRequest) -> AsyncThrowingStream<GeminiStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let body = try JSONEncoder().encode(request)
                    var attempt = 0
                    while true {
                        let req = try urlRequest(path: Self.modelPath(model, action: "streamGenerateContent"), method: "POST",
                                                 body: body, query: [URLQueryItem(name: "alt", value: "sse")])
                        let (bytes, response) = try await session.bytes(for: req)
                        guard let http = response as? HTTPURLResponse else { throw GeminiError.network("no HTTP response") }

                        if http.statusCode != 200 {
                            var data = Data()
                            for try await byte in bytes { data.append(byte); if data.count >= 8192 { break } }
                            Self.reportIfBadKey(status: http.statusCode, body: data)
                            let error = GeminiError.from(status: http.statusCode, body: data)
                            if error.isRetryable, attempt < config.maxRetries {
                                attempt += 1
                                try await Task.sleep(nanoseconds: delay(for: attempt))
                                continue
                            }
                            throw error
                        }

                        for try await line in bytes.lines {
                            guard line.hasPrefix("data:") else { continue }
                            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            guard !payload.isEmpty, payload != "[DONE]" else { continue }
                            if let event = try Self.decodeEvent(Data(payload.utf8)) { continuation.yield(event) }
                        }
                        continuation.finish()
                        return
                    }
                } catch is CancellationError {
                    continuation.finish(throwing: GeminiError.cancelled)
                } catch {
                    continuation.finish(throwing: Self.map(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// A chunk is a response; an error object mid-stream becomes a thrown error.
    static func decodeEvent(_ data: Data) throws -> GeminiStreamEvent? {
        if let response = try? JSONDecoder().decode(GeminiResponse.self, from: data),
           response.candidates != nil || response.promptFeedback != nil || response.usageMetadata != nil {
            return GeminiStreamEvent(response)
        }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], obj["error"] != nil {
            let code = ((obj["error"] as? [String: Any])?["code"] as? Int) ?? 500
            throw GeminiError.from(status: code, body: data)
        }
        return nil
    }

    // MARK: One-shot

    func generate(model: String, request: GeminiRequest) async throws -> GeminiStreamEvent {
        let body = try JSONEncoder().encode(request)
        var attempt = 0
        while true {
            do {
                let req = try urlRequest(path: Self.modelPath(model, action: "generateContent"), method: "POST", body: body)
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else { throw GeminiError.network("no HTTP response") }
                guard http.statusCode == 200 else {
                    Self.reportIfBadKey(status: http.statusCode, body: data)
                    throw GeminiError.from(status: http.statusCode, body: data)
                }
                APIKeyNetwork.reportGoodKey(.gemini)
                return GeminiStreamEvent(try JSONDecoder().decode(GeminiResponse.self, from: data))
            } catch let error as GeminiError where error.isRetryable && attempt < config.maxRetries {
                attempt += 1
                try await Task.sleep(nanoseconds: delay(for: attempt))
            } catch {
                throw Self.map(error)
            }
        }
    }

    // MARK: Models

    func listModels() async throws -> [GeminiModelInfo] {
        var all: [GeminiModelInfo] = []
        var token: String?
        repeat {
            var query = [URLQueryItem(name: "pageSize", value: "100")]
            if let token { query.append(URLQueryItem(name: "pageToken", value: token)) }
            let req = try urlRequest(path: "models", method: "GET", body: nil, query: query)
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw GeminiError.network("no HTTP response") }
            guard http.statusCode == 200 else {
                Self.reportIfBadKey(status: http.statusCode, body: data)
                throw GeminiError.from(status: http.statusCode, body: data)
            }
            let page = try JSONDecoder().decode(GeminiModelList.self, from: data)
            all += page.models ?? []
            token = page.nextPageToken
        } while token != nil && all.count < 500
        APIKeyNetwork.reportGoodKey(.gemini)
        return all
    }

    // MARK: Errors

    /// 401, or a 400 / 403 whose body names the key (API_KEY_INVALID, API_KEY_SERVICE_BLOCKED …).
    /// A plain 403 (region, model access) is not treated as a bad key.
    static func isBadKey(status: Int, body: Data) -> Bool {
        if status == 401 { return true }
        guard status == 400 || status == 403,
              let text = String(data: body.prefix(4096), encoding: .utf8) else { return false }
        return text.contains("API_KEY_") || text.localizedCaseInsensitiveContains("API key not valid")
    }

    private static func reportIfBadKey(status: Int, body: Data) {
        if isBadKey(status: status, body: body) { APIKeyNetwork.reportBadKey(.gemini, status: status) }
    }

    static func map(_ error: Error) -> Error {
        if error is GeminiError { return error }
        if let urlError = error as? URLError {
            return urlError.code == .cancelled ? GeminiError.cancelled : GeminiError.network(urlError.localizedDescription)
        }
        if error is DecodingError { return GeminiError.network("unexpected response format") }
        return error
    }
}
