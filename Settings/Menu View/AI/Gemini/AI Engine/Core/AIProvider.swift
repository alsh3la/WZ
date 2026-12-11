//
//  AIProvider.swift
//  AI core — the reasoning-provider abstraction.
//
//  A provider turns an AIRequest into streamed text. It does NOT search, fetch or verify:
//  LiveIntelligenceEngine does that once, for every provider.
//

import Foundation

enum AIProviderID: String, Codable, CaseIterable, Identifiable, Sendable {
    case gemini
    case openAI
    case claude
    case appleFoundation

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini:          return "Gemini"
        case .openAI:          return "OpenAI"
        case .claude:          return "Claude"
        case .appleFoundation: return "Apple Intelligence (on-device)"
        }
    }

    /// Whether the provider can be used without paying. Gemini has a free tier; Apple's model runs
    /// on the device. OpenAI and Anthropic APIs are billed (OpenAI-compatible free endpoints can be
    /// configured through OpenAIProvider's base URL, but that is the user's own choice).
    var hasFreeTier: Bool {
        switch self {
        case .gemini, .appleFoundation: return true
        case .openAI, .claude:          return false
        }
    }
}

enum AIProviderAvailability: Equatable, Sendable {
    case available
    case missingKey
    case notConfigured(String)
    case unsupported(String)
    /// Paid-only provider while the app is in free-plan mode.
    case disabledByFreePlan

    var isAvailable: Bool { self == .available }

    var explanation: String {
        switch self {
        case .available:                 return "Ready"
        case .missingKey:                return "Add an API key"
        case .notConfigured(let m):      return m
        case .unsupported(let m):        return m
        case .disabledByFreePlan:        return "Paid API — off in free-plan mode"
        }
    }
}

protocol AIProvider: AnyObject, Sendable {
    var id: AIProviderID { get }
    var displayName: String { get }
    /// Rough character budget for retrieved evidence (Apple's on-device model has a small context window).
    var evidenceBudgetChars: Int { get }

    func availability() async -> AIProviderAvailability
    func stream(_ request: AIRequest) -> AsyncThrowingStream<AIStreamChunk, Error>
}

extension AIProvider {
    var displayName: String { id.displayName }
    var evidenceBudgetChars: Int { 24_000 }

    /// Collects a whole streamed answer.
    func complete(_ request: AIRequest) async throws -> String {
        var text = ""
        for try await chunk in stream(request) {
            if case .text(let t) = chunk { text += t }
        }
        guard !text.isEmpty else { throw AIProviderError.emptyResponse }
        return text
    }
}

// MARK: - Shared SSE helper for HTTP providers

enum AIServerSentEvents {
    /// Streams `data:` payloads from an SSE response, after checking the status code.
    static func dataLines(session: URLSession, request: URLRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else { throw AIProviderError.network("no HTTP response") }
                    if http.statusCode != 200 {
                        var data = Data()
                        for try await byte in bytes { data.append(byte); if data.count >= 8192 { break } }
                        throw AIProviderError.http(http.statusCode, AIProviderError.message(from: data))
                    }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard !payload.isEmpty else { continue }
                        if payload == "[DONE]" { break }
                        continuation.yield(payload)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: AIProviderError.cancelled)
                } catch let error as URLError where error.code == .cancelled {
                    continuation.finish(throwing: AIProviderError.cancelled)
                } catch let error as URLError {
                    continuation.finish(throwing: AIProviderError.network(error.localizedDescription))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
