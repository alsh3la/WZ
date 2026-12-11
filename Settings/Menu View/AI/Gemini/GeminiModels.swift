//
//  GeminiModels.swift
//  Gemini engine — wire types for the Generative Language REST API (v1beta)
//
//  Only what the chat needs: text, function calling, streaming, model listing.
//

import Foundation

// MARK: - Free-form JSON (function-call arguments and results)

enum GeminiJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([GeminiJSON])
    case object([String: GeminiJSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([GeminiJSON].self) { self = .array(a) }
        else if let o = try? c.decode([String: GeminiJSON].self) { self = .object(o) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "unsupported JSON value") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null:          try c.encodeNil()
        case .bool(let b):   try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a):  try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    var string: String? {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        case .bool(let b):   return b ? "true" : "false"
        default:             return nil
        }
    }
    var int: Int? {
        switch self {
        case .number(let n): return Int(exactly: n.rounded())
        case .string(let s): return Int(s.trimmingCharacters(in: .whitespaces))
        default:             return nil
        }
    }
    var bool: Bool? {
        switch self {
        case .bool(let b):   return b
        case .string(let s): return ["true", "yes", "1"].contains(s.lowercased()) ? true : (["false", "no", "0"].contains(s.lowercased()) ? false : nil)
        case .number(let n): return n != 0
        default:             return nil
        }
    }
}

// MARK: - Conversation

struct GeminiFunctionCall: Codable, Equatable, Sendable {
    var name: String
    var args: [String: GeminiJSON]?
    var id: String?
}

struct GeminiFunctionResponse: Codable, Equatable, Sendable {
    var name: String
    var response: [String: GeminiJSON]
    var id: String?
}

struct GeminiPart: Codable, Equatable, Sendable {
    var text: String?
    /// True for the model's reasoning summary — never shown and never sent back as text.
    var thought: Bool?
    /// Opaque; must be echoed back with the function call it came with (Gemini 2.5+/3).
    var thoughtSignature: String?
    var functionCall: GeminiFunctionCall?
    var functionResponse: GeminiFunctionResponse?

    static func text(_ s: String) -> GeminiPart { GeminiPart(text: s) }
}

struct GeminiContent: Codable, Equatable, Sendable {
    var role: String?
    var parts: [GeminiPart]

    static func user(_ parts: [GeminiPart]) -> GeminiContent { GeminiContent(role: "user", parts: parts) }
    static func model(_ parts: [GeminiPart]) -> GeminiContent { GeminiContent(role: "model", parts: parts) }
}

// MARK: - Tools

final class GeminiSchema: Codable, @unchecked Sendable {
    var type: String                       // OBJECT STRING BOOLEAN INTEGER NUMBER ARRAY
    var description: String?
    var properties: [String: GeminiSchema]?
    var required: [String]?
    var items: GeminiSchema?
    var enumValues: [String]?

    enum CodingKeys: String, CodingKey { case type, description, properties, required, items, enumValues = "enum" }

    init(type: String, description: String? = nil, properties: [String: GeminiSchema]? = nil,
         required: [String]? = nil, items: GeminiSchema? = nil, enumValues: [String]? = nil) {
        self.type = type; self.description = description; self.properties = properties
        self.required = required; self.items = items; self.enumValues = enumValues
    }

    static func string(_ d: String, values: [String]? = nil) -> GeminiSchema { GeminiSchema(type: "STRING", description: d, enumValues: values) }
    static func boolean(_ d: String) -> GeminiSchema { GeminiSchema(type: "BOOLEAN", description: d) }
    static func integer(_ d: String) -> GeminiSchema { GeminiSchema(type: "INTEGER", description: d) }
    static func object(_ d: String? = nil, _ properties: [String: GeminiSchema], required: [String] = []) -> GeminiSchema {
        GeminiSchema(type: "OBJECT", description: d, properties: properties, required: required.isEmpty ? nil : required)
    }
}

struct GeminiFunctionDeclaration: Codable, Sendable {
    var name: String
    var description: String
    var parameters: GeminiSchema?
}

/// One entry of `tools`. Exactly one field is normally set per entry.
///
/// Built-in tools use the REST field names from the official docs
/// (ai.google.dev/gemini-api/docs/generate-content/google-search, checked 2026-11-26):
///     "tools": [{"google_search": {}}]      Grounding with Google Search (Gemini 2.0+; free tier only on 2.5 Flash / Flash-Lite)
///     "tools": [{"url_context": {}}]        URL context
/// The legacy `google_search_retrieval` tool (Gemini 1.5) is deliberately not modelled.
struct GeminiTool: Codable, Sendable {
    /// Empty marker object, encodes as `{}`.
    struct BuiltIn: Codable, Sendable, Equatable {}

    var functionDeclarations: [GeminiFunctionDeclaration]? = nil
    var googleSearch: BuiltIn? = nil
    var urlContext: BuiltIn? = nil

    enum CodingKeys: String, CodingKey {
        case functionDeclarations
        case googleSearch = "google_search"
        case urlContext = "url_context"
    }

    static var googleSearchTool: GeminiTool { GeminiTool(googleSearch: BuiltIn()) }
    static var urlContextTool: GeminiTool { GeminiTool(urlContext: BuiltIn()) }
}

struct GeminiToolConfig: Codable, Sendable {
    struct FunctionCallingConfig: Codable, Sendable {
        var mode: String                   // AUTO | ANY | NONE
        var allowedFunctionNames: [String]?
    }
    var functionCallingConfig: FunctionCallingConfig
}

struct GeminiGenerationConfig: Codable, Sendable {
    struct Thinking: Codable, Sendable {
        var thinkingBudget: Int?
        var includeThoughts: Bool?
    }
    var temperature: Double?
    var topP: Double?
    var maxOutputTokens: Int?
    var thinkingConfig: Thinking?
}

// MARK: - Grounding metadata (Grounding with Google Search)

/// `candidates[].groundingMetadata`. Every field is optional: Google omits fields freely and
/// a model may answer from its own knowledge even with the tool enabled (then this is absent).
struct GeminiGroundingMetadata: Codable, Equatable, Sendable {
    struct WebChunk: Codable, Equatable, Sendable {
        /// Usually a vertexaisearch.cloud.google.com redirect, not the publisher URL.
        var uri: String?
        /// Usually the publisher's domain (e.g. "swift.org"), not the page title.
        var title: String?
        var domain: String?
    }
    struct Chunk: Codable, Equatable, Sendable {
        var web: WebChunk?
    }
    struct Segment: Codable, Equatable, Sendable {
        var partIndex: Int?
        var startIndex: Int?
        var endIndex: Int?
        var text: String?
    }
    struct Support: Codable, Equatable, Sendable {
        var segment: Segment?
        var groundingChunkIndices: [Int]?
        /// Returned by some models only; never required.
        var confidenceScores: [Double]?
    }
    struct SearchEntryPoint: Codable, Equatable, Sendable {
        /// HTML + CSS for the Google Search Suggestions chip that the Terms require apps to show.
        var renderedContent: String?
    }

    var webSearchQueries: [String]?
    var searchEntryPoint: SearchEntryPoint?
    var groundingChunks: [Chunk]?
    var groundingSupports: [Support]?

    /// True only when Google reports that it actually searched or returned sources.
    var searchHappened: Bool {
        !(webSearchQueries ?? []).isEmpty || !(groundingChunks ?? []).isEmpty
    }

    /// Streaming sends metadata in pieces; later chunks add to earlier ones.
    mutating func merge(_ other: GeminiGroundingMetadata) {
        if let q = other.webSearchQueries { webSearchQueries = (webSearchQueries ?? []) + q.filter { !(webSearchQueries ?? []).contains($0) } }
        if other.searchEntryPoint?.renderedContent != nil { searchEntryPoint = other.searchEntryPoint }
        if let c = other.groundingChunks, !c.isEmpty {
            // Supports index into the chunk list of the SAME message, so when Google resends the
            // full list we take the newest one rather than appending.
            groundingChunks = c
        }
        if let s = other.groundingSupports, !s.isEmpty { groundingSupports = s }
    }
}

struct GeminiURLContextMetadata: Codable, Equatable, Sendable {
    struct URLMetadata: Codable, Equatable, Sendable {
        var retrievedUrl: String?
        var urlRetrievalStatus: String?
    }
    var urlMetadata: [URLMetadata]?
}

// MARK: - Request / response

struct GeminiRequest: Codable, Sendable {
    var contents: [GeminiContent]
    var systemInstruction: GeminiContent?
    var tools: [GeminiTool]?
    var toolConfig: GeminiToolConfig?
    var generationConfig: GeminiGenerationConfig?
}

struct GeminiResponse: Codable, Sendable {
    struct Candidate: Codable, Sendable {
        var content: GeminiContent?
        var finishReason: String?
        var index: Int?
        /// Present only when Grounding with Google Search actually ran for this candidate.
        var groundingMetadata: GeminiGroundingMetadata?
        /// Present when the url_context tool fetched pages.
        var urlContextMetadata: GeminiURLContextMetadata?
    }
    struct PromptFeedback: Codable, Sendable {
        var blockReason: String?
        var blockReasonMessage: String?
    }
    struct Usage: Codable, Equatable, Sendable {
        var promptTokenCount: Int?
        var candidatesTokenCount: Int?
        var totalTokenCount: Int?
        var thoughtsTokenCount: Int?
    }
    var candidates: [Candidate]?
    var promptFeedback: PromptFeedback?
    var usageMetadata: Usage?
    var modelVersion: String?
}

/// One decoded chunk of a streamed (or a whole non-streamed) response.
struct GeminiStreamEvent: Sendable {
    var textDelta = ""                      // visible text only
    var parts: [GeminiPart] = []            // non-thought parts, exactly as received (for history)
    var calls: [GeminiFunctionCall] = []
    var finishReason: String?
    var blockReason: String?
    var usage: GeminiResponse.Usage?
    /// Grounding metadata, when Google Search actually ran.
    var grounding: GeminiGroundingMetadata?

    init() {}

    init(_ r: GeminiResponse) {
        if let block = r.promptFeedback?.blockReason { blockReason = block }
        usage = r.usageMetadata
        guard let candidate = r.candidates?.first else { return }
        finishReason = candidate.finishReason
        grounding = candidate.groundingMetadata
        for part in candidate.content?.parts ?? [] where part.thought != true {
            parts.append(part)
            if let t = part.text { textDelta += t }
            if let c = part.functionCall { calls.append(c) }
        }
    }
}

// MARK: - Models

struct GeminiModelInfo: Codable, Identifiable, Hashable, Sendable {
    var name: String
    var displayName: String?
    var description: String?
    var inputTokenLimit: Int?
    var outputTokenLimit: Int?
    var supportedGenerationMethods: [String]?

    var id: String { name }
    var shortName: String { name.hasPrefix("models/") ? String(name.dropFirst(7)) : name }
}

struct GeminiModelList: Codable, Sendable {
    var models: [GeminiModelInfo]?
    var nextPageToken: String?
}

enum GeminiModelCatalog {
    /// Text chat models only: can generate content, are Gemini models, and aren't image / audio / embedding variants.
    static func chatModels(_ all: [GeminiModelInfo]) -> [GeminiModelInfo] {
        let excluded = ["embedding", "image", "tts", "live", "audio", "aqa", "imagen", "veo", "robotics", "computer-use", "native-audio"]
        return all.filter { m in
            let name = m.shortName.lowercased()
            return name.hasPrefix("gemini")
                && (m.supportedGenerationMethods ?? ["generateContent"]).contains("generateContent")
                && !excluded.contains { name.contains($0) }
        }
        .sorted { $0.shortName > $1.shortName }
    }
}

// MARK: - Errors

enum GeminiError: LocalizedError, Equatable {
    case missingKey
    case invalidKey(String)
    case quotaExceeded(String)
    case overloaded(String)
    case badRequest(String)
    case blocked(String)
    case emptyResponse(String?)
    case network(String)
    case server(Int, String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .missingKey:               return "No Gemini API key yet."
        case .invalidKey(let m):        return "Google rejected the API key. \(m)"
        case .quotaExceeded(let m):     return "Rate limit or quota reached. \(m)"
        case .overloaded(let m):        return "Gemini is overloaded right now. \(m)"
        case .badRequest(let m):        return "The request was rejected: \(m)"
        case .blocked(let r):           return "Gemini blocked this prompt (\(r))."
        case .emptyResponse(let r):     return "Gemini returned nothing" + (r.map { " (\($0))" } ?? "") + "."
        case .network(let m):           return "Network problem: \(m)"
        case .server(let c, let m):     return "Gemini server error \(c): \(m)"
        case .cancelled:                return "Stopped."
        }
    }

    var hint: String {
        switch self {
        case .missingKey:       return "Open Settings and paste a key from Google AI Studio."
        case .invalidKey:       return "Check the key in Settings. Keys created for another Google project or with restrictions can be refused."
        case .quotaExceeded:    return "The free tier has per-minute and per-day limits. Wait a bit, or switch to a lighter (Flash) model."
        case .overloaded:       return "Try again in a moment, or switch model."
        case .badRequest:       return "The model name may be wrong or retired — pick one from the list in Settings."
        case .blocked:          return "Rephrase the request or turn off “Send document”."
        case .emptyResponse:    return "Try again, or ask in a different way."
        case .network:          return "Check your connection."
        case .server:           return "Try again later."
        case .cancelled:        return ""
        }
    }

    var isRetryable: Bool {
        switch self {
        case .overloaded, .quotaExceeded: return true
        case .server(let code, _):        return [500, 502, 503, 504].contains(code)
        default:                          return false
        }
    }

    /// `{"error": {"code": 429, "message": "...", "status": "RESOURCE_EXHAUSTED"}}`
    static func from(status: Int, body: Data) -> GeminiError {
        struct Envelope: Decodable { struct E: Decodable { var message: String?; var status: String? }; var error: E? }
        let envelope = try? JSONDecoder().decode(Envelope.self, from: body)
        let message = envelope?.error?.message ?? String(data: body.prefix(300), encoding: .utf8) ?? ""
        let lower = message.lowercased()
        switch status {
        case 400 where lower.contains("api key") || lower.contains("api_key"): return .invalidKey(message)
        case 400, 404, 413, 422:                                              return .badRequest(message)
        case 401, 403:                                                        return .invalidKey(message)
        case 429:                                                             return .quotaExceeded(message)
        case 503:                                                             return .overloaded(message)
        default:                                                              return .server(status, message)
        }
    }
}
