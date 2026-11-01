//
//  CobaltDefaults.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  CobaltAPI.swift
//  Cobalt (cobalt.tools / imputnet) client — rebuilt as a self-contained
//  module for the new app. No dependency on MediaSaverResponse / DownloadError
//  / DS: it resolves a link into direct file URLs, and the Download Manager's
//  MultipartDownloadEngine does the actual downloading.
//
//  docs: github.com/imputnet/cobalt/blob/main/docs/api.md
//

import Foundation

// MARK: - Settings keys

enum CobaltDefaults {
    static let instance = "cobalt_instance"      // API base URL (trailing slash)
    static let frontend = "cobalt_frontend"      // Turnstile widget origin, optional
    static let mode = "cobalt_mode"
    static let quality = "cobalt_quality"
    static let audioFormat = "cobalt_audio_format"
}

// MARK: - Errors

enum CobaltError: LocalizedError {
    case notConfigured
    case invalidInstanceURL
    case message(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:      return "No Cobalt instance selected — pick one in Instance settings."
        case .invalidInstanceURL: return "The Cobalt instance URL is invalid."
        case .message(let text):  return text
        }
    }
}

/// Thrown by `CobaltAPI.resolve` when the instance wants a Turnstile challenge
/// solved first. Present `CobaltTurnstileSheet`, then call `resolve` again —
/// the session token is cached inside CobaltAPI, so the retry picks it up.
struct CobaltTurnstileRequiredError: Error, LocalizedError, Sendable {
    let baseURL: String
    /// Domain the widget navigates to (what the sitekey is registered for) —
    /// distinct from `baseURL`, which is where the solved token is POSTed.
    let widgetOrigin: String
    let sitekey: String
    var errorDescription: String? { "This Cobalt instance requires a Turnstile challenge" }
}

/// Thrown by cobalt.directory fetches when Cloudflare served its own check.
struct CobaltDirectoryChallengeRequiredError: Error {
    let pageURL: URL
    let apiURL: URL
}

private struct CobaltUnauthorizedError: Error {}

// MARK: - Request options

enum CobaltMode: String, CaseIterable, Identifiable {
    case auto, audio, mute
    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto:  return "Auto"
        case .audio: return "Audio"
        case .mute:  return "Mute"
        }
    }
    var icon: String {
        switch self {
        case .auto:  return "sparkles"
        case .audio: return "music.note"
        case .mute:  return "speaker.slash.fill"
        }
    }
}

enum CobaltQuality: String, CaseIterable, Identifiable {
    case p360 = "360", p480 = "480", p720 = "720", p1080 = "1080"
    case p1440 = "1440", p2160 = "2160", maximum = "max"
    var id: String { rawValue }
    var title: String { self == .maximum ? "Max" : "\(rawValue)p" }
}

enum CobaltAudioFormat: String, CaseIterable, Identifiable {
    case best, mp3, ogg, wav, opus
    var id: String { rawValue }
    var title: String { self == .best ? "Best" : rawValue.uppercased() }
}

struct CobaltOptions: Equatable {
    var mode: CobaltMode = .auto
    var quality: CobaltQuality = .p1080
    var audioFormat: CobaltAudioFormat = .best
}

// MARK: - Result

struct CobaltFile: Identifiable, Equatable {
    enum Kind {
        case video, audio, photo, gif, other

        var icon: String {
            switch self {
            case .video: return "play.rectangle.fill"
            case .audio: return "music.note"
            case .photo: return "photo.fill"
            case .gif:   return "photo.on.rectangle.angled"
            case .other: return "doc.fill"
            }
        }
        var label: String {
            switch self {
            case .video: return "VIDEO"
            case .audio: return "AUDIO"
            case .photo: return "PHOTO"
            case .gif:   return "GIF"
            case .other: return "FILE"
            }
        }
        var fileExtension: String {
            switch self {
            case .video: return "mp4"
            case .audio: return "mp3"
            case .photo: return "jpg"
            case .gif:   return "gif"
            case .other: return "bin"
            }
        }

        static func infer(filename: String?, fallback: Kind) -> Kind {
            guard let filename,
                  case let ext = URL(fileURLWithPath: filename).pathExtension.lowercased(),
                  !ext.isEmpty else { return fallback }
            switch ext {
            case "mp3", "m4a", "ogg", "opus", "wav", "flac", "aac": return .audio
            case "jpg", "jpeg", "png", "webp", "heic":              return .photo
            case "gif":                                             return .gif
            case "mp4", "webm", "mkv", "mov", "m4v":                return .video
            default:                                                return fallback
            }
        }
    }

    let id = UUID()
    let url: URL
    var filename: String?
    var kind: Kind
    var thumbnail: URL?
}

struct CobaltResult {
    let files: [CobaltFile]
    let platform: String?
}

// MARK: - Wire protocol
// status: tunnel / redirect / picker / error / local-processing

private struct CobaltResponse: Decodable {
    let status: String
    let url: String?
    let filename: String?
    let picker: [PickerItem]?
    let audio: String?
    let audioFilename: String?
    let error: ErrorBody?

    struct PickerItem: Decodable {
        let type: String?
        let url: String
        let thumb: String?
    }
    struct ErrorBody: Decodable { let code: String? }

    func toResult(sourceURL: String, options: CobaltOptions) throws -> CobaltResult {
        let platform = CobaltPlatform.detect(from: sourceURL)
        let base = platform?.lowercased() ?? "cobalt"

        switch status {
        case "tunnel", "redirect":
            guard let url, let parsed = URL(string: url) else {
                throw CobaltError.message("Cobalt returned no download link.")
            }
            let fallback: CobaltFile.Kind = options.mode == .audio ? .audio : .video
            let kind = CobaltFile.Kind.infer(filename: filename, fallback: fallback)
            let name = filename ?? "\(base)-\(Int(Date().timeIntervalSince1970)).\(kind.fileExtension)"
            return CobaltResult(files: [CobaltFile(url: parsed, filename: name, kind: kind, thumbnail: nil)],
                                platform: platform)

        case "picker":
            var files: [CobaltFile] = []
            for (index, item) in (picker ?? []).enumerated() {
                guard let parsed = URL(string: item.url) else { continue }
                let kind: CobaltFile.Kind
                switch item.type {
                case "photo": kind = .photo
                case "gif":   kind = .gif
                default:      kind = .video
                }
                files.append(CobaltFile(url: parsed,
                                        filename: "\(base)-\(index + 1).\(kind.fileExtension)",
                                        kind: kind,
                                        thumbnail: item.thumb.flatMap(URL.init(string:))))
            }
            if let audio, let parsed = URL(string: audio) {
                files.append(CobaltFile(url: parsed,
                                        filename: audioFilename ?? "\(base)-audio.mp3",
                                        kind: .audio, thumbnail: nil))
            }
            guard !files.isEmpty else { throw CobaltError.message("Cobalt returned an empty picker.") }
            return CobaltResult(files: files, platform: platform)

        case "error":
            throw CobaltError.message(CobaltAPI.friendlyMessage(for: error?.code))

        default:
            // "local-processing": the instance expects the client to remux/merge
            // streams itself. Not supported — fail clearly instead of guessing.
            throw CobaltError.message("This link needs on-device processing, which isn't supported. Try Audio or Mute mode, or pick another instance.")
        }
    }
}

enum CobaltPlatform {
    static func detect(from urlString: String) -> String? {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return nil }
        let matches: [(needle: String, name: String)] = [
            ("instagram", "Instagram"), ("tiktok", "TikTok"), ("fb.watch", "Facebook"),
            ("facebook", "Facebook"), ("twitter", "Twitter"), ("x.com", "Twitter"),
            ("snapchat", "Snapchat"), ("pinterest", "Pinterest"), ("reddit", "Reddit"),
            ("youtu.be", "YouTube"), ("youtube", "YouTube"), ("vimeo", "Vimeo"),
            ("tumblr", "Tumblr"), ("soundcloud", "SoundCloud"), ("twitch", "Twitch"),
        ]
        return matches.first { host.contains($0.needle) }?.name
    }
}

// MARK: - Server info (GET /)

struct CobaltServerInfo: Decodable {
    struct Cobalt: Decodable {
        let version: String?
        let url: String?
        let turnstileSitekey: String?
        let services: [String]?
    }
    let cobalt: Cobalt
}

// MARK: - Client

enum CobaltAPI {
    static let requestTimeout: TimeInterval = 12

    /// `waitsForConnectivity = false`: a dead instance fails fast instead of
    /// URLSession quietly parking the request.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = requestTimeout
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    // MARK: Turnstile session token cache (in-memory, per instance)

    private struct SessionToken {
        let token: String
        let expiresAt: Date
        var isValid: Bool { Date() < expiresAt.addingTimeInterval(-30) }
    }
    nonisolated(unsafe) private static var sessionTokens: [String: SessionToken] = [:]
    private static let tokenLock = NSLock()

    private static func cachedToken(for baseURL: String) -> String? {
        tokenLock.lock(); defer { tokenLock.unlock() }
        guard let t = sessionTokens[baseURL], t.isValid else { return nil }
        return t.token
    }
    private static func storeToken(_ token: String, exp: Int, for baseURL: String) {
        tokenLock.lock(); defer { tokenLock.unlock() }
        sessionTokens[baseURL] = SessionToken(token: token, expiresAt: Date().addingTimeInterval(TimeInterval(exp)))
    }
    private static func invalidateToken(for baseURL: String) {
        tokenLock.lock(); defer { tokenLock.unlock() }
        sessionTokens[baseURL] = nil
    }

    // MARK: Instance / frontend URLs

    static func resolveInstanceURL() throws -> String {
        guard let url = UserDefaults.standard.string(forKey: CobaltDefaults.instance), !url.isEmpty else {
            throw CobaltError.notConfigured
        }
        return upgradedToHTTPSIfNeeded(url)
    }

    /// A plain http:// instance gets 301'd to https and URLSession downgrades
    /// the POST to a GET on that redirect (→ "405"), so upgrade up front.
    /// Local hosts are left alone.
    private static func upgradedToHTTPSIfNeeded(_ urlString: String) -> String {
        guard let url = URL(string: urlString),
              url.scheme?.lowercased() == "http",
              let host = url.host?.lowercased(),
              host != "localhost", host != "127.0.0.1", !host.hasSuffix(".local")
        else { return urlString }
        return "https" + urlString.dropFirst("http".count)
    }

    /// Where Turnstile's widget should load — NOT necessarily the API host.
    /// Official cobalt.tools instances run their API elsewhere than the
    /// frontend the sitekey is registered to.
    static func resolveFrontendURL() throws -> String {
        if let frontend = UserDefaults.standard.string(forKey: CobaltDefaults.frontend), !frontend.isEmpty {
            return upgradedToHTTPSIfNeeded(frontend)
        }
        return try resolveInstanceURL()
    }

    /// Origin/Referer as if the request came from the frontend tab; some
    /// instances check these server-side. Harmless where they don't.
    private static func applyFrontendOrigin(to request: inout URLRequest) {
        guard let frontend = try? resolveFrontendURL(),
              let frontendURL = URL(string: frontend),
              let scheme = frontendURL.scheme,
              let host = frontendURL.host else { return }
        let origin = "\(scheme)://\(host)" + (frontendURL.port.map { ":\($0)" } ?? "")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(frontend, forHTTPHeaderField: "Referer")
    }

    // MARK: Resolve

    static func resolve(url: String, baseURL: String, options: CobaltOptions) async throws -> CobaltResult {
        do {
            return try await post(url: url, baseURL: baseURL, options: options, bearer: cachedToken(for: baseURL))
        } catch is CobaltUnauthorizedError {
            invalidateToken(for: baseURL)
            guard let sitekey = try await fetchServerInfo(baseURL: baseURL).cobalt.turnstileSitekey else {
                throw CobaltError.message("This Cobalt instance requires authentication this app doesn't support — pick another instance.")
            }
            let widgetOrigin = (try? resolveFrontendURL()) ?? baseURL
            throw CobaltTurnstileRequiredError(baseURL: baseURL, widgetOrigin: widgetOrigin, sitekey: sitekey)
        }
    }

    /// `POST /` on the instance's API host (v10+ API; the old /api/json is gone).
    private static func post(url: String, baseURL: String, options: CobaltOptions, bearer: String?) async throws -> CobaltResult {
        guard let requestURL = URL(string: baseURL) else { throw CobaltError.invalidInstanceURL }

        var request = URLRequest(url: requestURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        applyFrontendOrigin(to: &request)
        request.timeoutInterval = requestTimeout
        let body: [String: String] = [
            "url": url,
            "downloadMode": options.mode.rawValue,
            "videoQuality": options.quality.rawValue,
            "audioFormat": options.audioFormat.rawValue,
        ]
        request.httpBody = try JSONEncoder().encode(body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError {
            switch urlError.code {
            case .timedOut:
                throw CobaltError.message("The Cobalt instance didn't respond in time.")
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .dnsLookupFailed:
                throw CobaltError.message("The Cobalt instance is unreachable.")
            case .notConnectedToInternet:
                throw CobaltError.message("No internet connection.")
            case .cancelled:
                throw CobaltError.message("Request cancelled.")
            default:
                throw CobaltError.message("Cobalt request failed: \(urlError.localizedDescription)")
            }
        }

        guard let http = response as? HTTPURLResponse else {
            throw CobaltError.message("Invalid response from the Cobalt instance.")
        }
        if http.statusCode == 401 || http.statusCode == 403 { throw CobaltUnauthorizedError() }

        guard (200...299).contains(http.statusCode) else {
            // Cobalt answers ordinary failures as a JSON error body on HTTP 400 —
            // including auth.* codes, which is what a missing/expired bearer
            // actually looks like (not a 401).
            if let decoded = try? JSONDecoder().decode(CobaltResponse.self, from: data) {
                if decoded.status == "error", let code = decoded.error?.code, code.hasPrefix("error.api.auth.") {
                    throw CobaltUnauthorizedError()
                }
                return try decoded.toResult(sourceURL: url, options: options)
            }
            throw CobaltError.message(diagnoseNonJSONBody(data: data, response: http))
        }

        do {
            return try JSONDecoder().decode(CobaltResponse.self, from: data).toResult(sourceURL: url, options: options)
        } catch is DecodingError {
            throw CobaltError.message(diagnoseNonJSONBody(data: data, response: http))
        }
    }

    // MARK: Error text

    static func friendlyMessage(for code: String?) -> String {
        guard let code, !code.isEmpty else { return "Cobalt returned an error." }
        let table: [(needle: String, text: String)] = [
            ("link.invalid", "That link isn't valid, or points to something Cobalt can't process (e.g. a profile instead of a post)."),
            ("link.unsupported", "Cobalt doesn't support that service."),
            ("service.unsupported", "Cobalt doesn't support that service."),
            ("rate_exceeded", "This instance is rate-limiting you — try again shortly or pick another instance."),
            ("content.too_long", "That media is too long for this instance."),
            ("content.video.unavailable", "That video is unavailable."),
            ("content.video.age", "That video is age-restricted."),
            ("content.video.private", "That video is private."),
            ("content.post.unavailable", "That post is unavailable."),
            ("fetch.fail", "The instance couldn't fetch that media — try again or pick another instance."),
            ("fetch.empty", "Nothing downloadable was found at that link."),
            ("youtube.login", "YouTube is asking this instance to sign in — try another instance."),
            ("api.unreachable", "The instance's API is unreachable."),
        ]
        if let match = table.first(where: { code.contains($0.needle) }) { return match.text }
        return code
    }

    private static func diagnoseNonJSONBody(data: Data, response: HTTPURLResponse) -> String {
        let contentType = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        let trimmed = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty { return "The instance returned an empty response (HTTP \(response.statusCode))." }

        let lower = trimmed.lowercased()
        if contentType.contains("text/html") || lower.hasPrefix("<!doctype") || lower.hasPrefix("<html") {
            return "The instance returned a web page instead of JSON — check the URL in Instance settings (it may be a frontend, or a maintenance page)."
        }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            return "The instance sent JSON in an unexpected format: \(trimmed.prefix(160))"
        }
        return "The instance sent an unrecognized response (HTTP \(response.statusCode)): \(trimmed.prefix(160))"
    }

    // MARK: Server info / session / liveness

    /// `GET /` — basic server info, including the Turnstile sitekey if protected.
    static func fetchServerInfo(baseURL: String) async throws -> CobaltServerInfo {
        guard let requestURL = URL(string: baseURL) else { throw CobaltError.invalidInstanceURL }
        var request = URLRequest(url: requestURL)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        applyFrontendOrigin(to: &request)
        request.timeoutInterval = requestTimeout
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw CobaltError.message("Couldn't reach the instance for server info.")
        }
        do {
            return try JSONDecoder().decode(CobaltServerInfo.self, from: data)
        } catch is DecodingError {
            throw CobaltError.message(diagnoseNonJSONBody(data: data, response: http))
        }
    }

    /// `POST /session` — trades a solved Turnstile token for a short-lived JWT,
    /// cached here so the next `resolve` just works.
    static func submitTurnstileToken(_ cfTurnstileResponse: String, baseURL: String) async throws {
        guard let base = URL(string: baseURL) else { throw CobaltError.invalidInstanceURL }
        var request = URLRequest(url: base.appendingPathComponent("session"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(cfTurnstileResponse, forHTTPHeaderField: "cf-turnstile-response")
        applyFrontendOrigin(to: &request)
        request.timeoutInterval = requestTimeout

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError {
            throw CobaltError.message("Couldn't reach the instance: \(urlError.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw CobaltError.message("Invalid response from the Cobalt instance.")
        }

        struct SessionResponse: Decodable { let token: String; let exp: Int }
        struct SessionErrorResponse: Decodable { let error: CobaltResponse.ErrorBody? }

        guard (200...299).contains(http.statusCode) else {
            if let code = (try? JSONDecoder().decode(SessionErrorResponse.self, from: data))?.error?.code {
                throw CobaltError.message("Turnstile challenge rejected: \(code)")
            }
            throw CobaltError.message("Turnstile challenge rejected (HTTP \(http.statusCode)).")
        }
        let decoded = try JSONDecoder().decode(SessionResponse.self, from: data)
        storeToken(decoded.token, exp: decoded.exp, for: baseURL)
    }

    /// Live check beyond the directory's own (possibly stale) crawl.
    static func testInstance(baseURL: String, timeout: TimeInterval = 6) async -> Bool {
        guard let url = URL(string: baseURL) else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = timeout
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else { return false }
        return (try? JSONDecoder().decode(CobaltServerInfo.self, from: data)) != nil
    }
}
