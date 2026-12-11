//
//  AIResponse.swift
//  AI core — streamed chunks, final response, provider errors.
//

import Foundation

enum AIStreamChunk: Sendable, Equatable {
    case text(String)
    case usage(promptTokens: Int?, outputTokens: Int?)
}

struct AIResponse: Sendable {
    /// Final answer, with [S1]-style citations already turned into links by CitationManager.
    var text: String
    var providerID: AIProviderID
    var model: String?
    /// What retrieval actually happened. Never claims a search that did not run.
    var provenance: AIProvenance
}

enum AIProviderError: LocalizedError, Equatable {
    case missingKey(String)
    case notConfigured(String)
    case unsupported(String)
    case http(Int, String)
    case network(String)
    case emptyResponse
    case cancelled

    var errorDescription: String? {
        switch self {
        case .missingKey(let p):       return "No API key for \(p)."
        case .notConfigured(let m):    return m
        case .unsupported(let m):      return m
        case .http(let code, let m):   return "The AI service returned \(code): \(m)"
        case .network(let m):          return "Network problem: \(m)"
        case .emptyResponse:           return "The AI service returned nothing."
        case .cancelled:               return "Stopped."
        }
    }

    /// Short body text for an HTTP error (`{"error":{"message":…}}` for OpenAI and Anthropic).
    static func message(from body: Data) -> String {
        struct Envelope: Decodable { struct E: Decodable { var message: String? }; var error: E? }
        if let m = (try? JSONDecoder().decode(Envelope.self, from: body))?.error?.message { return m }
        return String(data: body.prefix(300), encoding: .utf8) ?? ""
    }
}
