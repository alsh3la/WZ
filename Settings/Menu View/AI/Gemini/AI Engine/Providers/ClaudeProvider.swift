//
//  ClaudeProvider.swift
//  Providers — Anthropic Messages API (streaming).
//
//    POST {base}/v1/messages   headers: x-api-key, anthropic-version: 2023-06-01
//    SSE: content_block_delta { delta: { type: "text_delta", text } }
//
//  Anthropic's API has no free tier, so this provider is OFF in free-plan mode. The model is
//  chosen by the user from GET /v1/models, never hardcoded. A proxy base URL can hold the key.
//

import Foundation

final class ClaudeProvider: AIProvider, @unchecked Sendable {
    let id: AIProviderID = .claude

    static let modelKey = "ai.claude.model"
    static let defaultBaseURL = URL(string: "https://api.anthropic.com")!
    static let apiVersion = "2023-06-01"

    private let session: URLSession
    private let freePlanOnly: @Sendable () -> Bool

    init(session: URLSession = .shared,
         freePlanOnly: @escaping @Sendable () -> Bool = { UserDefaults.standard.object(forKey: "ai.intel.freePlanOnly") as? Bool ?? true }) {
        self.session = session
        self.freePlanOnly = freePlanOnly
    }

    private var proxy: URL? { APIKeyManager.proxyBaseURL(for: .anthropic) }
    private var baseURL: URL { proxy ?? Self.defaultBaseURL }
    private var model: String? {
        let m = UserDefaults.standard.string(forKey: Self.modelKey)?.trimmingCharacters(in: .whitespaces)
        return (m?.isEmpty ?? true) ? nil : m
    }

    func availability() async -> AIProviderAvailability {
        if freePlanOnly() { return .disabledByFreePlan }
        if proxy == nil && !APIKeyManager.hasKey(for: .anthropic) { return .missingKey }
        if model == nil { return .notConfigured("Choose a Claude model in Settings") }
        return .available
    }

    private func request(path: String, body: Data?) throws -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: 90)
        r.httpMethod = body == nil ? "GET" : "POST"
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if proxy == nil {
            guard let key = APIKeyManager.key(for: .anthropic) else { throw AIProviderError.missingKey("Claude") }
            r.setValue(key, forHTTPHeaderField: "x-api-key")
        }
        r.httpBody = body
        return r
    }

    func stream(_ req: AIRequest) -> AsyncThrowingStream<AIStreamChunk, Error> {
        struct Msg: Encodable { var role: String; var content: String }
        struct Body: Encodable {
            var model: String
            var max_tokens: Int
            var system: String
            var messages: [Msg]
            var stream = true
            var temperature: Double?
        }
        struct Event: Decodable {
            struct Delta: Decodable { var type: String?; var text: String? }
            struct Usage: Decodable { var input_tokens: Int?; var output_tokens: Int? }
            var type: String
            var delta: Delta?
            var usage: Usage?
            struct E: Decodable { var message: String? }
            var error: E?
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let model = req.model ?? self.model else { throw AIProviderError.notConfigured("Choose a Claude model in Settings") }
                    let messages = req.normalizedMessages.map { Msg(role: $0.role == .user ? "user" : "assistant", content: $0.text) }
                    // Anthropic's temperature range is 0…1; Grim's slider goes to 2.
                    let body = try JSONEncoder().encode(Body(model: model, max_tokens: req.maxOutputTokens ?? 2048,
                                                             system: req.systemPrompt, messages: messages,
                                                             temperature: req.temperature.map { min(1, max(0, $0)) }))
                    for try await line in AIServerSentEvents.dataLines(session: self.session, request: try self.request(path: "v1/messages", body: body)) {
                        guard let event = try? JSONDecoder().decode(Event.self, from: Data(line.utf8)) else { continue }
                        switch event.type {
                        case "content_block_delta":
                            if event.delta?.type == "text_delta", let t = event.delta?.text { continuation.yield(.text(t)) }
                        case "message_delta":
                            if let u = event.usage { continuation.yield(.usage(promptTokens: u.input_tokens, outputTokens: u.output_tokens)) }
                        case "error":
                            throw AIProviderError.http(500, event.error?.message ?? "stream error")
                        default:
                            continue
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func listModels() async throws -> [String] {
        struct List: Decodable { struct M: Decodable { var id: String }; var data: [M] }
        let (data, response) = try await session.data(for: try request(path: "v1/models", body: nil))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw AIProviderError.http((response as? HTTPURLResponse)?.statusCode ?? 0, AIProviderError.message(from: data))
        }
        return try JSONDecoder().decode(List.self, from: data).data.map(\.id)
    }
}
