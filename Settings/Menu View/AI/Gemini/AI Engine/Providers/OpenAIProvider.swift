//
//  OpenAIProvider.swift
//  Providers — OpenAI Chat Completions (streaming), or any OpenAI-compatible endpoint.
//
//  OpenAI's API has no free tier, so this provider is OFF while Settings → Live Intelligence →
//  "Free plan only" is on. The base URL is configurable, so a backend proxy (which adds the key
//  server-side) or another OpenAI-compatible service can be used instead.
//
//  The model is never hardcoded: the user picks one from GET /v1/models in Settings.
//

import Foundation

final class OpenAIProvider: AIProvider, @unchecked Sendable {
    let id: AIProviderID = .openAI

    static let modelKey = "ai.openai.model"
    static let baseURLKey = "ai.openai.baseURL"
    static let defaultBaseURL = URL(string: "https://api.openai.com/v1")!

    private let session: URLSession
    private let freePlanOnly: @Sendable () -> Bool

    init(session: URLSession = .shared,
         freePlanOnly: @escaping @Sendable () -> Bool = { UserDefaults.standard.object(forKey: "ai.intel.freePlanOnly") as? Bool ?? true }) {
        self.session = session
        self.freePlanOnly = freePlanOnly
    }

    private var proxy: URL? { APIKeyManager.proxyBaseURL(for: .openAI) }
    private var baseURL: URL {
        if let proxy { return proxy }
        if let s = UserDefaults.standard.string(forKey: Self.baseURLKey), let u = URL(string: s), u.scheme == "https" { return u }
        return Self.defaultBaseURL
    }
    private var model: String? {
        let m = UserDefaults.standard.string(forKey: Self.modelKey)?.trimmingCharacters(in: .whitespaces)
        return (m?.isEmpty ?? true) ? nil : m
    }

    func availability() async -> AIProviderAvailability {
        if freePlanOnly() && baseURL == Self.defaultBaseURL { return .disabledByFreePlan }
        if proxy == nil && !APIKeyManager.hasKey(for: .openAI) { return .missingKey }
        if model == nil { return .notConfigured("Choose an OpenAI model in Settings") }
        return .available
    }

    private func request(path: String, body: Data?) throws -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: 90)
        r.httpMethod = body == nil ? "GET" : "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if proxy == nil {
            guard let key = APIKeyManager.key(for: .openAI) else { throw AIProviderError.missingKey("OpenAI") }
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        r.httpBody = body
        return r
    }

    func stream(_ req: AIRequest) -> AsyncThrowingStream<AIStreamChunk, Error> {
        struct Msg: Encodable { var role: String; var content: String }
        struct Body: Encodable {
            var model: String
            var messages: [Msg]
            var stream = true
            var temperature: Double?
            var max_completion_tokens: Int?
        }
        struct Chunk: Decodable {
            struct Choice: Decodable { struct Delta: Decodable { var content: String? }; var delta: Delta? }
            var choices: [Choice]?
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let model = req.model ?? self.model else { throw AIProviderError.notConfigured("Choose an OpenAI model in Settings") }
                    let messages = [Msg(role: "system", content: req.systemPrompt)]
                        + req.normalizedMessages.map { Msg(role: $0.role == .user ? "user" : "assistant", content: $0.text) }
                    let body = try JSONEncoder().encode(Body(model: model, messages: messages,
                                                             temperature: req.temperature, max_completion_tokens: req.maxOutputTokens))
                    for try await line in AIServerSentEvents.dataLines(session: self.session, request: try self.request(path: "chat/completions", body: body)) {
                        guard let chunk = try? JSONDecoder().decode(Chunk.self, from: Data(line.utf8)) else { continue }
                        if let t = chunk.choices?.first?.delta?.content, !t.isEmpty { continuation.yield(.text(t)) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Model ids from GET /models (for the Settings picker).
    func listModels() async throws -> [String] {
        struct List: Decodable { struct M: Decodable { var id: String }; var data: [M] }
        let (data, response) = try await session.data(for: try request(path: "models", body: nil))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw AIProviderError.http((response as? HTTPURLResponse)?.statusCode ?? 0, AIProviderError.message(from: data))
        }
        return try JSONDecoder().decode(List.self, from: data).data.map(\.id).sorted()
    }
}
