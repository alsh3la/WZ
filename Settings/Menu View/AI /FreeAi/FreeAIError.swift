//
//  FreeAIError.swift
//  Grim
//
//  Created by rs on 01/11/2026.
//


//
//  FreeAIEngine.swift
//  Grim
//
//  Engine-only client for the Free.ai API (https://free.ai/api/) — no UI.
//
//   • Base URL  https://api.free.ai        • Auth  Authorization: Bearer sk-free-…
//   • Chat (OpenAI-style, + SSE streaming), image, video, TTS, STT, music, stems,
//     translate, OCR, write / summarize / code / humanize / detect, models, health.
//   • Async jobs (/v1/status/{job_id}/) are polled automatically.
//   • API key lives in API Manager (provider .freeAI): local override > keys.json on R2 > the old
//     "ai.free.engine" Keychain item (migration only). FreeAIKeyStore keeps its API as a shim.
//     A 401 / 403 is reported to API Manager, which resyncs keys.json once.
//
//  Usage
//      try await FreeAIEngine.shared.setAPIKey("sk-free-…")          // once
//      let r = try await FreeAIEngine.shared.chat([.user("Hello")])  // r.text, r.usage
//      for try await piece in FreeAIEngine.shared.chatStream([.user("Hi")]) { … }
//      let url = try await FreeAIEngine.shared.generateImage("A sunset", aspectRatio: "16:9")
//      let ar  = try await FreeAIEngine.shared.translate("Hello", to: "ar")
//
//  Note: request/response field names that the docs don't spell out (stems, OCR, write,
//  humanize, detect, status payloads) are handled leniently — see FreeAIResult.
//

import Foundation

// MARK: - Errors

nonisolated enum FreeAIError: LocalizedError, Sendable {
    case missingKey
    case badURL
    case insufficientTokens(String)
    case rateLimited(retryAfter: TimeInterval?)
    case http(status: Int, message: String, errorID: String?)
    case decoding(String)
    case jobFailed(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .missingKey: return "Free.ai API key is missing."
        case .badURL: return "Invalid Free.ai URL."
        case .insufficientTokens(let m): return m.isEmpty ? "Not enough Free.ai tokens." : m
        case .rateLimited(let s): return s.map { "Rate limited. Retry in \(Int($0))s." } ?? "Rate limited."
        case .http(let status, let message, let id):
            return "Free.ai error \(status): \(message)" + (id.map { " (id: \($0))" } ?? "")
        case .decoding(let m): return "Unexpected Free.ai response: \(m)"
        case .jobFailed(let m): return m
        case .timedOut: return "Free.ai job timed out."
        }
    }
}

// MARK: - Models

nonisolated struct FreeAIUsage: Sendable {
    var tokensUsed: Double?
    var tokensCharged: Double?
    var source: String?      // "self_hosted" | "external"
    var model: String?

    init?(_ d: [String: Any]?) {
        guard let d else { return nil }
        tokensUsed = (d["tokens_used"] as? NSNumber)?.doubleValue
        tokensCharged = (d["tokens_charged"] as? NSNumber)?.doubleValue
        source = d["source"] as? String
        model = d["model"] as? String
    }
}

nonisolated struct FreeAIMessage: Sendable {
    var role: String
    var content: String
    static func system(_ s: String) -> FreeAIMessage { .init(role: "system", content: s) }
    static func user(_ s: String) -> FreeAIMessage { .init(role: "user", content: s) }
    static func assistant(_ s: String) -> FreeAIMessage { .init(role: "assistant", content: s) }
}

nonisolated struct FreeAIChatResult: Sendable {
    var text: String
    var usage: FreeAIUsage?
}

nonisolated struct FreeAIModel: Identifiable, Sendable {
    var id: String
    var name: String?
    var provider: String?
    var kind: String?
}

/// Lenient view over any JSON response: every string (and id-like number) found at the top level
/// or one–two levels inside `result` / `output` / `data` is exposed through `strings`.
nonisolated struct FreeAIResult: Sendable {
    private(set) var strings: [String: String] = [:]
    private(set) var usage: FreeAIUsage?

    init(data: Data) throws {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else {
            throw FreeAIError.decoding("not JSON")
        }
        if let dict = obj as? [String: Any] {
            Self.collect(dict, into: &strings, depth: 0)
            usage = FreeAIUsage(dict["free_ai_usage"] as? [String: Any])
        } else if let s = obj as? String {
            strings["text"] = s
        }
    }

    private static let nestedKeys: Set<String> = ["result", "results", "output", "outputs", "data"]

    private static func collect(_ d: [String: Any], into out: inout [String: String], depth: Int) {
        for (k, v) in d {
            if out[k] != nil { continue }
            if let s = v as? String { out[k] = s }
            else if let n = v as? NSNumber, k.lowercased().contains("id") { out[k] = n.stringValue }
        }
        guard depth < 2 else { return }
        for (k, v) in d where nestedKeys.contains(k) {
            if let sub = v as? [String: Any] { collect(sub, into: &out, depth: depth + 1) }
            else if let arr = v as? [Any], let first = arr.first as? [String: Any] { collect(first, into: &out, depth: depth + 1) }
            else if let arr = v as? [Any], let first = arr.first as? String, out["url"] == nil { out["url"] = first }
        }
    }

    func string(_ key: String) -> String? { strings[key] }
    func url(_ key: String) -> URL? { strings[key].flatMap { URL(string: $0) } }

    var jobID: String? { strings["job_id"] ?? strings["id"] ?? strings["task_id"] }
    var status: String? { strings["status"]?.lowercased() }
    var errorMessage: String? { strings["error"] ?? strings["message"] ?? strings["detail"] }

    var imageURL: URL? { url("image_url") ?? url("output_url") ?? url("url") }
    var videoURL: URL? { url("video_url") ?? url("output_url") ?? url("url") }
    var audioURL: URL? { url("audio_url") ?? url("output_url") ?? url("url") }
    var text: String? {
        for k in ["text", "translation", "translated_text", "summary", "content", "output", "result"] {
            if let v = strings[k] { return v }
        }
        return nil
    }

    private var hasPayload: Bool {
        text != nil || ["image_url", "video_url", "audio_url", "output_url", "url", "vocals_url", "instrumental_url"]
            .contains { strings[$0] != nil }
    }
    private static let pending: Set<String> = ["queued", "pending", "processing", "running", "in_progress", "starting", "submitted"]
    private static let success: Set<String> = ["completed", "complete", "succeeded", "success", "done", "finished"]
    private static let failure: Set<String> = ["failed", "error", "cancelled", "canceled"]

    var failed: Bool { status.map { Self.failure.contains($0) } ?? false }
    var finished: Bool {
        if let s = status {
            if Self.success.contains(s) { return true }
            if Self.pending.contains(s) { return false }
        }
        return hasPayload
    }
}

// MARK: - Key store (Keychain)

nonisolated enum FreeAIKeyStore {
    /// The key API Manager resolves for Free.ai (nil when there is none).
    static func load() -> String? { APIKeySnapshot.secret(.freeAI)?.reveal() }

    /// Saves a local override (Keychain, this device only).
    static func save(_ key: String) { try? APIKeyResolver.setOverrideNow(.freeAI, value: key) }

    /// Clears the local override. A key from keys.json on R2 still applies afterwards.
    static func delete() { try? APIKeyResolver.setOverrideNow(.freeAI, value: nil) }
}

// MARK: - Engine

actor FreeAIEngine {
    static let shared = FreeAIEngine()

    static let baseURL = "https://api.free.ai"
    static let defaultChatModel = "qwen7b"

    private let session: URLSession
    /// Read on every request, so a key synced from R2 (or fixed after a 401) applies at once.
    var apiKey: String? { FreeAIKeyStore.load() }

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let c = URLSessionConfiguration.ephemeral
            c.timeoutIntervalForRequest = 120
            c.timeoutIntervalForResource = 600
            self.session = URLSession(configuration: c)
        }
    }

    // MARK: Key

    var hasKey: Bool { !(apiKey ?? "").isEmpty }

    func setAPIKey(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty { FreeAIKeyStore.delete() } else { FreeAIKeyStore.save(k) }
    }

    func clearAPIKey() { setAPIKey("") }

    // MARK: Chat

    func chat(_ messages: [FreeAIMessage],
              model: String = FreeAIEngine.defaultChatModel,
              temperature: Double? = nil,
              maxTokens: Int? = nil) async throws -> FreeAIChatResult {
        let body = try Self.encode(["model": model,
                                    "messages": Self.wire(messages),
                                    "temperature": temperature,
                                    "max_tokens": maxTokens])
        let data = try await perform(request("/v1/chat/", body: body))
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FreeAIError.decoding("chat")
        }
        let choice = (obj["choices"] as? [[String: Any]])?.first
        let content = (choice?["message"] as? [String: Any])?["content"] as? String
        guard let content else { throw FreeAIError.decoding(Self.errorInfo(data).message) }
        return FreeAIChatResult(text: content, usage: FreeAIUsage(obj["free_ai_usage"] as? [String: Any]))
    }

    /// One-shot convenience.
    func ask(_ prompt: String, system: String? = nil, model: String = FreeAIEngine.defaultChatModel) async throws -> String {
        var m: [FreeAIMessage] = []
        if let system { m.append(.system(system)) }
        m.append(.user(prompt))
        return try await chat(m, model: model).text
    }

    /// Streams text deltas (Server-Sent Events).
    func chatStream(_ messages: [FreeAIMessage],
                    model: String = FreeAIEngine.defaultChatModel,
                    temperature: Double? = nil,
                    maxTokens: Int? = nil) -> AsyncThrowingStream<String, Error> {
        let built: Result<URLRequest, Error> = Result {
            try request("/v1/chat/", body: Self.encode(["model": model,
                                                         "messages": Self.wire(messages),
                                                         "temperature": temperature,
                                                         "max_tokens": maxTokens,
                                                         "stream": true]))
        }
        let session = self.session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let req = try built.get()
                    let (bytes, resp) = try await session.bytes(for: req)
                    guard let http = resp as? HTTPURLResponse else { throw FreeAIError.decoding("no response") }
                    guard (200..<300).contains(http.statusCode) else {
                        var body = Data()
                        for try await b in bytes { body.append(b); if body.count >= 8192 { break } }
                        Self.reportIfBadKey(http.statusCode)
                        throw Self.error(status: http.statusCode, retryAfter: nil, data: body)
                    }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        if let piece = Self.delta(payload) { continuation.yield(piece) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Models / health

    func models() async throws -> [FreeAIModel] {
        let data = try await perform(request("/v1/models", method: "GET"))
        let obj = try JSONSerialization.jsonObject(with: data)
        let dict = obj as? [String: Any]
        let arr = (dict?["data"] as? [Any]) ?? (dict?["models"] as? [Any]) ?? (obj as? [Any]) ?? []
        return arr.compactMap { item in
            if let s = item as? String { return FreeAIModel(id: s) }
            guard let d = item as? [String: Any], let id = (d["id"] as? String) ?? (d["model"] as? String) else { return nil }
            return FreeAIModel(id: id,
                               name: d["name"] as? String,
                               provider: d["provider"] as? String,
                               kind: (d["type"] as? String) ?? (d["category"] as? String))
        }
    }

    func health() async -> Bool {
        guard let url = URL(string: Self.baseURL + "/health") else { return false }
        guard let (_, r) = try? await session.data(from: url), let h = r as? HTTPURLResponse else { return false }
        return (200..<300).contains(h.statusCode)
    }

    // MARK: Image

    func generateImage(_ prompt: String, model: String = "sdxl", aspectRatio: String? = nil) async throws -> URL {
        let r = try await call("/v1/image/generate/", ["prompt": prompt, "model": model, "aspect_ratio": aspectRatio])
        guard let u = r.imageURL else { throw FreeAIError.decoding("image_url") }
        return u
    }

    func upscaleImage(_ imageURL: URL, scale: Int = 2) async throws -> URL {
        let r = try await call("/v1/image/enhance/", ["url": imageURL.absoluteString, "image_url": imageURL.absoluteString, "scale": scale])
        guard let u = r.imageURL else { throw FreeAIError.decoding("image_url") }
        return u
    }

    func removeBackground(_ imageURL: URL) async throws -> URL {
        let r = try await call("/v1/image/remove-bg/", ["url": imageURL.absoluteString, "image_url": imageURL.absoluteString])
        guard let u = r.imageURL else { throw FreeAIError.decoding("image_url") }
        return u
    }

    // MARK: Video

    func generateVideo(_ prompt: String, duration: Int = 5, model: String? = nil, imageURL: URL? = nil) async throws -> URL {
        let r = try await call("/v1/video/generate/", ["prompt": prompt, "duration": duration, "model": model,
                                                       "image_url": imageURL?.absoluteString], timeout: 900)
        guard let u = r.videoURL else { throw FreeAIError.decoding("video_url") }
        return u
    }

    // MARK: Speech

    func speak(_ text: String, voice: String = "af_heart", model: String = "kokoro") async throws -> URL {
        let r = try await call("/v1/tts/", ["text": text, "voice": voice, "model": model])
        guard let u = r.audioURL else { throw FreeAIError.decoding("audio_url") }
        return u
    }

    func speakData(_ text: String, voice: String = "af_heart", model: String = "kokoro") async throws -> Data {
        try await download(speak(text, voice: voice, model: model))
    }

    func transcribe(audioURL: URL, model: String = "whisper", language: String? = nil) async throws -> String {
        let r = try await call("/v1/stt/transcribe/", ["url": audioURL.absoluteString, "model": model, "language": language],
                               timeout: 900)
        guard let t = r.text else { throw FreeAIError.decoding("text") }
        return t
    }

    // MARK: Music

    func generateMusic(_ prompt: String, duration: Int? = nil) async throws -> URL {
        let r = try await call("/v1/music/generate/", ["prompt": prompt, "duration": duration], timeout: 900)
        guard let u = r.audioURL else { throw FreeAIError.decoding("audio_url") }
        return u
    }

    /// Vocal / stem separation. Inspect `result.strings` for the returned stem URLs
    /// (e.g. "vocals_url", "instrumental_url").
    func separateStems(audioURL: URL) async throws -> FreeAIResult {
        try await call("/v1/music/separate/", ["url": audioURL.absoluteString, "audio_url": audioURL.absoluteString],
                       timeout: 900)
    }

    // MARK: Text tools

    func translate(_ text: String, to target: String, from source: String? = nil) async throws -> String {
        let r = try await call("/v1/translate/", ["text": text, "target": target, "source": source])
        guard let t = r.text else { throw FreeAIError.decoding("translation") }
        return t
    }

    func ocr(imageURL: URL) async throws -> String {
        let r = try await call("/v1/ocr/", ["url": imageURL.absoluteString, "image_url": imageURL.absoluteString])
        guard let t = r.text else { throw FreeAIError.decoding("text") }
        return t
    }

    func write(_ prompt: String, type: String? = nil) async throws -> String {
        let r = try await call("/v1/write/", ["prompt": prompt, "type": type])
        guard let t = r.text else { throw FreeAIError.decoding("text") }
        return t
    }

    func generateCode(_ prompt: String, language: String? = nil) async throws -> String {
        let r = try await call("/v1/code/generate/", ["prompt": prompt, "language": language])
        guard let t = r.text ?? r.string("code") else { throw FreeAIError.decoding("code") }
        return t
    }

    func summarize(_ text: String) async throws -> String {
        let r = try await call("/v1/summarize/", ["text": text])
        guard let t = r.text else { throw FreeAIError.decoding("summary") }
        return t
    }

    func humanize(_ text: String) async throws -> String {
        let r = try await call("/v1/humanize/", ["text": text])
        guard let t = r.text else { throw FreeAIError.decoding("text") }
        return t
    }

    func detectAI(_ text: String) async throws -> FreeAIResult {
        try await call("/v1/detect/", ["text": text])
    }

    // MARK: Escape hatch + jobs

    /// Any endpoint, any fields. Polls async jobs automatically.
    func raw(_ path: String, _ fields: [String: Any?], timeout: TimeInterval = 300) async throws -> FreeAIResult {
        try await call(path, fields, timeout: timeout)
    }

    func waitForJob(_ id: String, timeout: TimeInterval = 300, interval: TimeInterval = 2) async throws -> FreeAIResult {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try Task.checkCancellation()
            let data = try await perform(request("/v1/status/\(id)/", method: "GET"))
            let r = try FreeAIResult(data: data)
            if r.failed { throw FreeAIError.jobFailed(r.errorMessage ?? "Job failed.") }
            if r.finished { return r }
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
        throw FreeAIError.timedOut
    }

    func download(_ url: URL) async throws -> Data {
        let (data, resp) = try await session.data(from: url)
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw FreeAIError.http(status: h.statusCode, message: "download failed", errorID: nil)
        }
        return data
    }

    // MARK: Internals

    private func call(_ path: String, _ fields: [String: Any?], timeout: TimeInterval = 300) async throws -> FreeAIResult {
        let data = try await perform(request(path, body: Self.encode(fields)))
        let r = try FreeAIResult(data: data)
        if r.failed { throw FreeAIError.jobFailed(r.errorMessage ?? "Request failed.") }
        if r.finished { return r }
        guard let id = r.jobID else { return r }
        return try await waitForJob(id, timeout: timeout)
    }

    private func request(_ path: String, method: String = "POST", body: Data? = nil) throws -> URLRequest {
        guard let key = apiKey, !key.isEmpty else { throw FreeAIError.missingKey }
        guard let url = URL(string: Self.baseURL + path) else { throw FreeAIError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }

    private func perform(_ req: URLRequest, retry: Bool = true) async throws -> Data {
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw FreeAIError.decoding("no response") }
        if (200..<300).contains(http.statusCode) { return data }
        Self.reportIfBadKey(http.statusCode)
        let retryAfter = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "")
        if http.statusCode == 429, retry, let s = retryAfter, s <= 10 {
            try await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
            return try await perform(req, retry: false)
        }
        throw Self.error(status: http.statusCode, retryAfter: retryAfter, data: data)
    }

    private static func reportIfBadKey(_ status: Int) {
        if status == 401 || status == 403 { APIKeyNetwork.reportBadKey(.freeAI, status: status) }
    }

    private static func error(status: Int, retryAfter: TimeInterval?, data: Data) -> FreeAIError {
        let info = errorInfo(data)
        switch status {
        case 402: return .insufficientTokens(info.message)
        case 429: return .rateLimited(retryAfter: retryAfter)
        default: return .http(status: status, message: info.message, errorID: info.id)
        }
    }

    private static func errorInfo(_ data: Data) -> (message: String, id: String?) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (String(data: data, encoding: .utf8) ?? "", nil)
        }
        let id = obj["error_id"] as? String
        if let e = obj["error"] as? String { return (e, id) }
        if let e = obj["error"] as? [String: Any], let m = e["message"] as? String { return (m, (e["error_id"] as? String) ?? id) }
        if let m = obj["detail"] as? String { return (m, id) }
        if let m = obj["message"] as? String { return (m, id) }
        return (String(data: data, encoding: .utf8) ?? "", id)
    }

    private static func delta(_ payload: String) -> String? {
        guard let d = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let choice = (obj["choices"] as? [[String: Any]])?.first else { return nil }
        if let delta = choice["delta"] as? [String: Any], let c = delta["content"] as? String { return c }
        if let msg = choice["message"] as? [String: Any], let c = msg["content"] as? String { return c }
        return nil
    }

    private static func wire(_ messages: [FreeAIMessage]) -> [[String: String]] {
        messages.map { ["role": $0.role, "content": $0.content] }
    }

    private static func encode(_ fields: [String: Any?]) throws -> Data {
        let clean = fields.compactMapValues { $0 }
        return try JSONSerialization.data(withJSONObject: clean)
    }
}
