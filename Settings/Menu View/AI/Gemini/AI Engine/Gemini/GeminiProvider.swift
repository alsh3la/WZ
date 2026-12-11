//
//  GeminiProvider.swift
//  Gemini — AIProvider adapter over Grim's existing GeminiClient (no second HTTP client).
//
//  The Gemini chat screen keeps its own richer loop (Documents tools, Save cards) in
//  GeminiChatModel; this adapter is what Browser workflows, Automation Lab and other
//  provider-neutral callers use.
//

import Foundation

final class GeminiProvider: AIProvider, @unchecked Sendable {
    let id: AIProviderID = .gemini

    private let backend: GeminiBackend
    private let model: @Sendable () -> String

    init(backend: GeminiBackend = GeminiClient(apiKey: { GeminiKeychain.load() }),
         model: @escaping @Sendable () -> String = { UserDefaults.standard.string(forKey: "gemini.model") ?? "gemini-flash-latest" }) {
        self.backend = backend
        self.model = model
    }

    func availability() async -> AIProviderAvailability {
        APIKeyManager.hasKey(for: .gemini) ? .available : .missingKey
    }

    func stream(_ request: AIRequest) -> AsyncThrowingStream<AIStreamChunk, Error> {
        let contents: [GeminiContent] = request.normalizedMessages.map {
            GeminiContent(role: $0.role == .user ? "user" : "model", parts: [.text($0.text)])
        }
        let gemini = GeminiRequest(
            contents: contents,
            systemInstruction: GeminiContent(parts: [.text(request.systemPrompt)]),
            tools: nil, toolConfig: nil,
            generationConfig: GeminiGenerationConfig(temperature: request.temperature, topP: nil,
                                                     maxOutputTokens: request.maxOutputTokens, thinkingConfig: nil))
        let upstream = backend.stream(model: request.model ?? model(), request: gemini)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in upstream {
                        if let block = event.blockReason { throw GeminiError.blocked(block) }
                        if !event.textDelta.isEmpty { continuation.yield(.text(event.textDelta)) }
                        if let u = event.usage {
                            continuation.yield(.usage(promptTokens: u.promptTokenCount, outputTokens: u.candidatesTokenCount))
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
}
