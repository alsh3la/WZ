//
//  ReverseImageSearchCore.swift
//  RS Infinity
//

import Combine
import Foundation
import UIKit

enum ReverseSearchProvider: String, CaseIterable, Hashable, Codable {
    case yandex
    case openWebNinja
    case serpApi

    var displayName: String {
        switch self {
        case .yandex: return "Yandex (No Key)"
        case .openWebNinja: return "OpenWeb Ninja"
        case .serpApi: return "SerpApi (Google Lens)"
        }
    }

    /// Yandex is driven off its public web upload endpoint rather than a published,
    /// key-gated API, so it needs neither a key nor an ImgBB-hosted URL.
    var requiresAPIKey: Bool { self != .yandex }
}

/// Search source preference. The three key properties below are the OLD plaintext storage:
/// keys now come from APIKeyResolver (Settings › API Manager). They stay only so any other caller
/// still compiles, and are removed in P5 (see ROADMAP.md).
enum ReverseImageSearchConfig {
    private static let imgbbKeyDefaultsKey = "ReverseImageSearch.imgbbAPIKey"
    private static let openWebNinjaKeyDefaultsKey = "ReverseImageSearch.openWebNinjaAPIKey"
    private static let serpApiKeyDefaultsKey = "ReverseImageSearch.serpApiAPIKey"
    private static let providerDefaultsKey = "ReverseImageSearch.provider"

    @available(*, deprecated, message: "Use APIKeyResolver (Settings › API Manager).")
    static var imgbbAPIKey: String {
        get { UserDefaults.standard.string(forKey: imgbbKeyDefaultsKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: imgbbKeyDefaultsKey) }
    }

    @available(*, deprecated, message: "Use APIKeyResolver (Settings › API Manager).")
    static var openWebNinjaAPIKey: String {
        get { UserDefaults.standard.string(forKey: openWebNinjaKeyDefaultsKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: openWebNinjaKeyDefaultsKey) }
    }

    @available(*, deprecated, message: "Use APIKeyResolver (Settings › API Manager).")
    static var serpApiAPIKey: String {
        get { UserDefaults.standard.string(forKey: serpApiKeyDefaultsKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: serpApiKeyDefaultsKey) }
    }

    static var provider: ReverseSearchProvider {
        get { ReverseSearchProvider(rawValue: UserDefaults.standard.string(forKey: providerDefaultsKey) ?? "") ?? .openWebNinja }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: providerDefaultsKey) }
    }

    @available(*, deprecated, message: "Use APIKeyStatusCenter.shared.isAvailable(_:).")
    static var hasImgbbKey: Bool {
        !imgbbAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @available(*, deprecated, message: "Use APIKeyStatusCenter.shared.isAvailable(_:).")
    static var hasOpenWebNinjaKey: Bool {
        !openWebNinjaAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @available(*, deprecated, message: "Use APIKeyStatusCenter.shared.isAvailable(_:).")
    static var hasSerpApiKey: Bool {
        !serpApiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @available(*, deprecated, message: "Use APIKeyStatusCenter.shared.isAvailable(_:).")
    static var hasSelectedProviderKey: Bool {
        switch provider {
        case .yandex: return true
        case .openWebNinja: return hasOpenWebNinjaKey
        case .serpApi: return hasSerpApiKey
        }
    }
}

struct ImageMatch: Equatable, Codable {
    let title: String?
    let link: String
    let domain: String?
    let image: String?
    let imageWidth: Int?
    let imageHeight: Int?
    let date: String?

    enum CodingKeys: String, CodingKey {
        case title, link, domain, image, date
        case imageWidth = "image_width"
        case imageHeight = "image_height"
    }

    var sourceURL: URL? { URL(string: link) }
    var thumbnailURL: URL? { image.flatMap { URL(string: $0) } }
    var host: String { domain ?? sourceURL?.host ?? "Unknown" }
    var displayTitle: String { title ?? "Untitled" }
    var imageSizeLabel: String {
        guard let w = imageWidth, let h = imageHeight else { return "—" }
        return "\(w) × \(h)"
    }
}

enum SearchState: Equatable {
    case idle
    case uploading
    case searching
    case results([ImageMatch])
    case error(String)
}

enum ImgBBError: LocalizedError {
    case encodingFailed
    case badResponse
    case http(Int)
    case noURL

    var errorDescription: String? {
        switch self {
        case .encodingFailed: return "Couldn't prepare the image for upload."
        case .badResponse: return "Image host didn't respond correctly."
        case .http(let code): return "Image host returned HTTP \(code)."
        case .noURL: return "Image host didn't return a URL."
        }
    }
}

enum ImgBBUploader {
    /// JPEG bytes ready for upload (done on the caller's actor, so only Data crosses into the request).
    static func prepare(_ image: UIImage) throws -> Data {
        let resized = image.resizedForSearch(maxDimension: 1280)
        guard let jpegData = resized.jpegData(compressionQuality: 0.75) else { throw ImgBBError.encodingFailed }
        return jpegData
    }

    /// Uploads to ImgBB with `key` (from APIKeyResolver). 401/403, or a 400 that names the key,
    /// throws `APIKeyError.unauthorized(.imgbb, …)` so the resolver can resync and retry once.
    static func upload(jpeg jpegData: Data, key: APISecret, expirationSeconds: Int = 600) async throws -> URL {
        var components = URLComponents(string: "https://api.imgbb.com/1/upload")!
        components.queryItems = [
            URLQueryItem(name: "key", value: key.reveal()),
            URLQueryItem(name: "expiration", value: String(expirationSeconds))
        ]
        guard let url = components.url, url.scheme == "https" else { throw APIKeyError.insecureURL }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20

        let boundary = UUID().uuidString
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"image\"; filename=\"search.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ImgBBError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            let text = (String(data: data.prefix(2048), encoding: .utf8) ?? "").lowercased()
            if http.statusCode == 401 || http.statusCode == 403 || (http.statusCode == 400 && text.contains("key")) {
                throw APIKeyError.unauthorized(.imgbb, http.statusCode)
            }
            throw ImgBBError.http(http.statusCode)
        }

        struct ImgBBResponse: Decodable {
            struct DataField: Decodable { let url: String }
            let data: DataField
            let success: Bool
        }

        let decoded = try JSONDecoder().decode(ImgBBResponse.self, from: data)
        guard decoded.success, let url = URL(string: decoded.data.url) else {
            throw ImgBBError.noURL
        }
        return url
    }
}

extension UIImage {
    func resizedForSearch(maxDimension: CGFloat) -> UIImage {
        let longestSide = max(size.width, size.height)
        guard longestSide > maxDimension else { return self }

        let scale = maxDimension / longestSide
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in
            self.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    /// Yandex's upload backend enforces both a minimum *and* a maximum pixel size and
    /// rejects anything outside that band with "Incorrect avatar size" — the general
    /// `resizedForSearch` above only ever downscales, so a small or tightly-cropped photo
    /// sailed through under whatever the (undocumented) floor is and got bounced.
    ///
    /// 200–1024px per side is a conservative guess at a safe band, not a documented Yandex
    /// spec — if this error still shows up for very small or very oddly-shaped source images,
    /// these two constants are the first thing to widen.
    func resizedForYandexUpload() -> UIImage {
        let minSide: CGFloat = 200
        let maxSide: CGFloat = 1024

        let longestSide = max(size.width, size.height)
        let shortestSide = min(size.width, size.height)
        guard longestSide > 0, shortestSide > 0 else { return self }

        let scale: CGFloat
        if longestSide > maxSide {
            scale = maxSide / longestSide
        } else if shortestSide < minSide {
            scale = minSide / shortestSide
        } else {
            return self
        }

        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in
            self.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}

@MainActor
final class ReverseImageSearchService: ObservableObject {
    @Published var state: SearchState = .idle

    private var task: Task<Void, Never>?

    /// Set by the view controller so the Yandex driver has something to present its
    /// (now visible) browser sheet from. Weak since the service shouldn't own the VC.
    weak var presentingViewController: UIViewController?
    private var yandexDriver: YandexBrowserSearchDriver?

    func search(image: UIImage) {
        task?.cancel()
        let provider = ReverseImageSearchConfig.provider

        task = Task {
            do {
                let matches: [ImageMatch]

                if provider.requiresAPIKey {
                    // Fail fast with a clear message before uploading anything.
                    let resolver = APIKeyResolver.shared
                    for id in provider.requiredKeys { _ = try await resolver.require(id) }

                    state = .uploading
                    let jpeg = try ImgBBUploader.prepare(image)
                    let hostedURL = try await resolver.withKey(.imgbb) { key in
                        try await ImgBBUploader.upload(jpeg: jpeg, key: key)
                    }
                    guard !Task.isCancelled else { return }

                    state = .searching
                    matches = try await Self.reverseSearch(imageURL: hostedURL, provider: provider)
                } else {
                    // Yandex uploads the image bytes directly, so there's no separate
                    // "host it somewhere first" step at all.
                    state = .searching
                    matches = try await yandexSearch(image: image)
                }

                guard !Task.isCancelled else { return }
                state = matches.isEmpty ? .error("No matches found for this image.") : .results(matches)
            } catch {
                guard !Task.isCancelled else { return }
                // Provider bodies are embedded in some messages: never show a key.
                state = .error(APIKeyRedaction.scrub(error))
            }
        }
    }

    func cancel() {
        task?.cancel()
        state = .idle
    }

    /// Pushes a result set straight into state without uploading or searching anything —
    /// used to restore a saved search-history entry instantly.
    func showResults(_ matches: [ImageMatch]) {
        task?.cancel()
        state = matches.isEmpty ? .error("No matches found for this image.") : .results(matches)
    }

    nonisolated private static func reverseSearch(imageURL: URL, provider: ReverseSearchProvider) async throws -> [ImageMatch] {
        let resolver = APIKeyResolver.shared
        switch provider {
        case .yandex:
            // Not reachable from search(image:) since Yandex takes the raw image, but kept
            // exhaustive in case reverseSearch(imageURL:) is called directly elsewhere.
            throw NSError(domain: "ReverseImageSearch", code: -1, userInfo: [NSLocalizedDescriptionKey: "Yandex doesn't use a hosted URL."])
        case .openWebNinja:
            return try await resolver.withKey(.openWebNinja) { key in
                try await openWebNinjaSearch(imageURL: imageURL, key: key)
            }
        case .serpApi:
            return try await resolver.withKey(.serpApi) { key in
                try await serpApiSearch(imageURL: imageURL, key: key)
            }
        }
    }

    // MARK: Yandex (no key, no quota — driven through a real browser)

    /// Uploads through Yandex's *actual* web upload flow inside a `WKWebView` presented in a
    /// visible sheet — instead of reverse-engineering the private API contract by hand, or
    /// hiding the browser off-screen where a person can't see what's happening or step in if
    /// Yandex shows a verification challenge. The browser handles cookies and whatever the
    /// real upload request looks like on its own; we simulate picking a file the way a real
    /// tap would, then scrape the rendered results DOM. See `YandexBrowserSearchDriver` below.
    private func yandexSearch(image: UIImage) async throws -> [ImageMatch] {
        guard let driver = makeYandexDriverIfNeeded() else {
            throw NSError(domain: "ReverseImageSearch", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Browser search isn't ready yet — reopen the screen and try again."
            ])
        }
        return try await driver.search(image: image)
    }

    private func makeYandexDriverIfNeeded() -> YandexBrowserSearchDriver? {
        if let yandexDriver { return yandexDriver }
        guard let presentingViewController else { return nil }
        let driver = YandexBrowserSearchDriver(presentingViewController: presentingViewController)
        yandexDriver = driver
        return driver
    }

    nonisolated private static func openWebNinjaSearch(imageURL: URL, key: APISecret) async throws -> [ImageMatch] {
        var components = URLComponents(string: "https://api.openwebninja.com/reverse-image-search/reverse-image-search")!
        components.queryItems = [URLQueryItem(name: "url", value: imageURL.absoluteString)]

        var request = URLRequest(url: components.url!)
        guard request.url?.scheme == "https" else { throw APIKeyError.insecureURL }
        request.setValue(key.reveal(), forHTTPHeaderField: "x-api-key")
        request.timeoutInterval = 20

        let maxAttempts = 4
        var lastError: Error?

        for attempt in 1...maxAttempts {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1

                if (200..<300).contains(status) {
                    if let matches = try? JSONDecoder().decode([ImageMatch].self, from: data) {
                        return matches
                    }
                    struct Envelope: Decodable { let data: [ImageMatch] }
                    return try JSONDecoder().decode(Envelope.self, from: data).data
                }

                if status == 401 || status == 403 { throw APIKeyError.unauthorized(.openWebNinja, status) }

                guard status == 503 || status == 429, attempt < maxAttempts else {
                    let body = APIKeyRedaction.scrub(String(data: data, encoding: .utf8) ?? "<no body>")
                    throw NSError(
                        domain: "ReverseImageSearch",
                        code: status,
                        userInfo: [NSLocalizedDescriptionKey: "OpenWeb Ninja returned \(status): \(body.prefix(300))"]
                    )
                }

                let delay = UInt64(pow(2.0, Double(attempt))) * 500_000_000
                try await Task.sleep(nanoseconds: delay)
            } catch let error as APIKeyError {
                throw error                                   // never retry a rejected key here
            } catch let error as NSError where error.domain == "ReverseImageSearch" {
                throw error
            } catch {
                lastError = error
                guard attempt < maxAttempts else { throw error }
                let delay = UInt64(pow(2.0, Double(attempt))) * 500_000_000
                try await Task.sleep(nanoseconds: delay)
            }
        }

        throw lastError ?? URLError(.badServerResponse)
    }

    nonisolated private static func serpApiSearch(imageURL: URL, key: APISecret) async throws -> [ImageMatch] {
        var components = URLComponents(string: "https://serpapi.com/search")!
        components.queryItems = [
            URLQueryItem(name: "engine", value: "google_lens"),
            URLQueryItem(name: "url", value: imageURL.absoluteString),
            URLQueryItem(name: "api_key", value: key.reveal())
        ]
        guard let url = components.url, url.scheme == "https" else { throw APIKeyError.insecureURL }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        if status == 401 || status == 403 { throw APIKeyError.unauthorized(.serpApi, status) }
        guard (200..<300).contains(status) else {
            let body = APIKeyRedaction.scrub(String(data: data, encoding: .utf8) ?? "<no body>")
            throw NSError(
                domain: "ReverseImageSearch",
                code: status,
                userInfo: [NSLocalizedDescriptionKey: "SerpApi returned \(status): \(body.prefix(300))"]
            )
        }

        struct SerpApiResponse: Decodable {
            struct VisualMatch: Decodable {
                let title: String?
                let link: String?
                let source: String?
                let thumbnail: String?
                let image: String?
                let imageWidth: Int?
                let imageHeight: Int?
                let date: String?

                enum CodingKeys: String, CodingKey {
                    case title, link, source, thumbnail, image, date
                    case imageWidth = "image_width"
                    case imageHeight = "image_height"
                }
            }
            let visual_matches: [VisualMatch]?
        }

        let decoded = try JSONDecoder().decode(SerpApiResponse.self, from: data)
        return (decoded.visual_matches ?? []).compactMap { match in
            guard let link = match.link ?? match.image else { return nil }
            return ImageMatch(
                title: match.title,
                link: link,
                domain: match.source,
                image: match.image ?? match.thumbnail,
                imageWidth: match.imageWidth,
                imageHeight: match.imageHeight,
                date: match.date
            )
        }
    }
}

@MainActor
final class ImageLoader: ObservableObject {
    @Published var image: UIImage?
    @Published var isLoading = false

    private static let cache = NSCache<NSURL, UIImage>()
    private var task: Task<Void, Never>?

    func load(from url: URL) {
        if let cached = Self.cache.object(forKey: url as NSURL) {
            self.image = cached
            return
        }

        isLoading = true
        task?.cancel()
        task = Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                guard let uiImage = UIImage(data: data) else { return }
                Self.cache.setObject(uiImage, forKey: url as NSURL)
                if !Task.isCancelled {
                    self.image = uiImage
                }
            } catch {
                // Silently fail; placeholder will show
            }
            if !Task.isCancelled {
                self.isLoading = false
            }
        }
    }

    func cancel() {
        task?.cancel()
        image = nil
        isLoading = false
    }
}

final class ImageSaver: NSObject {
    private var completion: ((Error?) -> Void)?

    func save(_ image: UIImage, completion: @escaping (Error?) -> Void) {
        self.completion = completion
        UIImageWriteToSavedPhotosAlbum(image, self, #selector(saveCompleted(_:didFinishSavingWithError:contextInfo:)), nil)
    }

    @objc private func saveCompleted(_ image: UIImage, didFinishSavingWithError error: Error?, contextInfo: UnsafeRawPointer) {
        completion?(error)
    }
}

/// The `image`/`thumbnail` URL on an `ImageMatch` is a provider-hosted preview — Yandex's
/// results-grid tile, OpenWeb Ninja's and SerpApi's proxy-cached thumbnail — and all three are
/// capped well below the original asset's resolution. This does one extra hop before a save or
/// a full-screen view: fetch the *source page* (`match.link`) and pull the real image out of
/// its markup, so what gets saved/viewed is the actual photo rather than a search-result tile.
///
/// This is deliberately provider-agnostic — it works off `ImageMatch.sourceURL`, which every
/// provider populates the same way, so Yandex, OpenWeb Ninja, and SerpApi all benefit equally.
/// It's a best-effort upgrade, never a hard requirement: any failure along the way (page
/// unreachable, no candidate found, download fails, decode fails, candidate turns out to be no
/// bigger than what we already had) just falls back to the thumbnail that was passed in.
enum FullResolutionImageFetcher {

    static func fetch(for match: ImageMatch, fallback: UIImage) async -> UIImage {
        guard let sourceURL = match.sourceURL else { return fallback }

        do {
            let html = try await fetchHTML(sourceURL)
            guard let candidateURL = bestImageURL(in: html, pageURL: sourceURL) else { return fallback }
            guard let downloaded = try await downloadImage(candidateURL) else { return fallback }
            return isUpgrade(downloaded, over: fallback) ? downloaded : fallback
        } catch {
            return fallback
        }
    }

    private static func isUpgrade(_ candidate: UIImage, over current: UIImage) -> Bool {
        let candidatePixels = candidate.size.width * candidate.size.height * candidate.scale * candidate.scale
        let currentPixels = current.size.width * current.size.height * current.scale * current.scale
        return candidatePixels > currentPixels
    }

    private static func fetchHTML(_ url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        // A desktop-ish UA gets a fuller (non-AMP, non-stripped-down) page from most sites,
        // which tends to carry richer og:image / twitter:image metadata than the mobile markup.
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw URLError(.cannotDecodeContentData)
        }
        return html
    }

    /// Looks for the real image in priority order: `og:image:secure_url`, `og:image`,
    /// `twitter:image`, then — if none of those metadata tags are present — the first
    /// plausible-looking `<img>` src on the page. Regex-based on purpose: we only need one URL
    /// out of the page, so a full HTML parser would be a lot of dependency for very little gain.
    private static func bestImageURL(in html: String, pageURL: URL) -> URL? {
        let metaPatterns = [
            #"<meta[^>]+property=["']og:image:secure_url["'][^>]+content=["']([^"']+)["']"#,
            #"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:image:secure_url["']"#,
            #"<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']"#,
            #"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:image["']"#,
            #"<meta[^>]+name=["']twitter:image["'][^>]+content=["']([^"']+)["']"#,
            #"<meta[^>]+content=["']([^"']+)["'][^>]+name=["']twitter:image["']"#
        ]

        for pattern in metaPatterns {
            if let raw = firstCapture(of: pattern, in: html), let url = resolve(raw, against: pageURL) {
                return url
            }
        }

        guard let regex = try? NSRegularExpression(pattern: #"<img[^>]+src=["']([^"']+)["']"#, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(html.startIndex..., in: html)
        for match in regex.matches(in: html, options: [], range: range) {
            guard let r = Range(match.range(at: 1), in: html) else { continue }
            let src = String(html[r])
            let lower = src.lowercased()
            // Skip obvious non-photo assets (site chrome, sprites, tracking pixels).
            if lower.contains("sprite") || lower.contains("icon") || lower.contains("logo") || lower.hasSuffix(".svg") {
                continue
            }
            if let url = resolve(src, against: pageURL) { return url }
        }
        return nil
    }

    private static func firstCapture(of pattern: String, in html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(html.startIndex..., in: html)
        guard
            let match = regex.firstMatch(in: html, options: [], range: range),
            let r = Range(match.range(at: 1), in: html)
        else { return nil }
        return String(html[r]).replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func resolve(_ raw: String, against pageURL: URL) -> URL? {
        if raw.hasPrefix("//") { return URL(string: "https:" + raw) }
        return URL(string: raw, relativeTo: pageURL)?.absoluteURL
    }

    private static func downloadImage(_ url: URL) async throws -> UIImage? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return UIImage(data: data)
    }
}

/// One completed search, cheap enough to keep around: a small downsampled thumbnail
/// (not the original photo) plus the matches that came back for it.
struct SearchHistoryEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let provider: ReverseSearchProvider
    let thumbnailData: Data
    let matches: [ImageMatch]

    var thumbnail: UIImage? { UIImage(data: thumbnailData) }
    var resultCountLabel: String {
        matches.count == 1 ? "1 match" : "\(matches.count) matches"
    }
}

/// Lightweight local persistence for recent searches. Deliberately not backed by
/// InboxStore — history here is disposable "what did I search recently" scrollback,
/// not something the person explicitly chose to keep, so it lives in its own
/// UserDefaults-backed ring buffer capped at `maxEntries`.
@MainActor
final class SearchHistoryStore {
    static let shared = SearchHistoryStore()

    private let defaultsKey = "ReverseImageSearch.history"
    private let maxEntries = 25
    private let thumbnailMaxDimension: CGFloat = 160

    private(set) var entries: [SearchHistoryEntry] = []

    private init() {
        load()
    }

    func record(image: UIImage, provider: ReverseSearchProvider, matches: [ImageMatch]) {
        let thumb = image.resizedForSearch(maxDimension: thumbnailMaxDimension)
        guard let data = thumb.jpegData(compressionQuality: 0.6) else { return }

        let entry = SearchHistoryEntry(id: UUID(), date: Date(), provider: provider, thumbnailData: data, matches: matches)
        entries.insert(entry, at: 0)
        if entries.count > maxEntries {
            entries.removeLast(entries.count - maxEntries)
        }
        persist()
    }

    func remove(_ entry: SearchHistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        persist()
    }

    func clearAll() {
        entries.removeAll()
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([SearchHistoryEntry].self, from: data) else { return }
        entries = decoded
    }
}
