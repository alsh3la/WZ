//
//  ReverseImageSearchViewController.swift
//  RS Infinity
//
//  UIKit port of ReverseImageSearchView. Config/model/service/loader/saver
//  layers are unchanged from the SwiftUI version — only the view layer below
//  "MARK: - Views" was rewritten.
//

import UIKit
import PhotosUI
import Combine
import SwiftUI
import TipKit
import WebKit

// MARK: - Configuration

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

enum ReverseImageSearchConfig {
    private static let imgbbKeyDefaultsKey = "ReverseImageSearch.imgbbAPIKey"
    private static let openWebNinjaKeyDefaultsKey = "ReverseImageSearch.openWebNinjaAPIKey"
    private static let serpApiKeyDefaultsKey = "ReverseImageSearch.serpApiAPIKey"
    private static let providerDefaultsKey = "ReverseImageSearch.provider"

    static var imgbbAPIKey: String {
        get { UserDefaults.standard.string(forKey: imgbbKeyDefaultsKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: imgbbKeyDefaultsKey) }
    }

    static var openWebNinjaAPIKey: String {
        get { UserDefaults.standard.string(forKey: openWebNinjaKeyDefaultsKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: openWebNinjaKeyDefaultsKey) }
    }

    static var serpApiAPIKey: String {
        get { UserDefaults.standard.string(forKey: serpApiKeyDefaultsKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: serpApiKeyDefaultsKey) }
    }

    static var provider: ReverseSearchProvider {
        get { ReverseSearchProvider(rawValue: UserDefaults.standard.string(forKey: providerDefaultsKey) ?? "") ?? .openWebNinja }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: providerDefaultsKey) }
    }

    static var hasImgbbKey: Bool {
        !imgbbAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static var hasOpenWebNinjaKey: Bool {
        !openWebNinjaAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static var hasSerpApiKey: Bool {
        !serpApiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static var hasSelectedProviderKey: Bool {
        switch provider {
        case .yandex: return true
        case .openWebNinja: return hasOpenWebNinjaKey
        case .serpApi: return hasSerpApiKey
        }
    }
}

// MARK: - Data Models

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

// MARK: - Image Host (temporary public URL for the picked photo)

enum ImgBBError: LocalizedError {
    case encodingFailed
    case badResponse
    case noURL

    var errorDescription: String? {
        switch self {
        case .encodingFailed: return "Couldn't prepare the image for upload."
        case .badResponse: return "Image host didn't respond correctly."
        case .noURL: return "Image host didn't return a URL."
        }
    }
}

enum ImgBBUploader {
    static func upload(_ image: UIImage, expirationSeconds: Int = 600) async throws -> URL {
        guard ReverseImageSearchConfig.hasImgbbKey else {
            throw NSError(
                domain: "ReverseImageSearch",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Add your ImgBB API key in Settings first."]
            )
        }

        let resized = image.resizedForSearch(maxDimension: 1280)

        guard let jpegData = resized.jpegData(compressionQuality: 0.75) else {
            throw ImgBBError.encodingFailed
        }

        var components = URLComponents(string: "https://api.imgbb.com/1/upload")!
        components.queryItems = [
            URLQueryItem(name: "key", value: ReverseImageSearchConfig.imgbbAPIKey),
            URLQueryItem(name: "expiration", value: String(expirationSeconds))
        ]

        var request = URLRequest(url: components.url!)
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
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ImgBBError.badResponse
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

private extension UIImage {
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

// MARK: - Reverse Image Search Service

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
                    state = .uploading
                    let hostedURL = try await ImgBBUploader.upload(image)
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
                state = .error(error.localizedDescription)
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

    private static func reverseSearch(imageURL: URL, provider: ReverseSearchProvider) async throws -> [ImageMatch] {
        switch provider {
        case .yandex:
            // Not reachable from search(image:) since Yandex takes the raw image, but kept
            // exhaustive in case reverseSearch(imageURL:) is called directly elsewhere.
            throw NSError(domain: "ReverseImageSearch", code: -1, userInfo: [NSLocalizedDescriptionKey: "Yandex doesn't use a hosted URL."])
        case .openWebNinja:
            return try await openWebNinjaSearch(imageURL: imageURL)
        case .serpApi:
            return try await serpApiSearch(imageURL: imageURL)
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

    private static func openWebNinjaSearch(imageURL: URL) async throws -> [ImageMatch] {
        guard ReverseImageSearchConfig.hasOpenWebNinjaKey else {
            throw NSError(
                domain: "ReverseImageSearch",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Add your OpenWeb Ninja API key in Settings first."]
            )
        }

        var components = URLComponents(string: "https://api.openwebninja.com/reverse-image-search/reverse-image-search")!
        components.queryItems = [URLQueryItem(name: "url", value: imageURL.absoluteString)]

        var request = URLRequest(url: components.url!)
        request.setValue(ReverseImageSearchConfig.openWebNinjaAPIKey, forHTTPHeaderField: "x-api-key")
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

                guard status == 503 || status == 429, attempt < maxAttempts else {
                    let body = String(data: data, encoding: .utf8) ?? "<no body>"
                    throw NSError(
                        domain: "ReverseImageSearch",
                        code: status,
                        userInfo: [NSLocalizedDescriptionKey: "OpenWeb Ninja returned \(status): \(body.prefix(300))"]
                    )
                }

                let delay = UInt64(pow(2.0, Double(attempt))) * 500_000_000
                try await Task.sleep(nanoseconds: delay)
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

    private static func serpApiSearch(imageURL: URL) async throws -> [ImageMatch] {
        guard ReverseImageSearchConfig.hasSerpApiKey else {
            throw NSError(
                domain: "ReverseImageSearch",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Add your SerpApi API key in Settings first."]
            )
        }

        var components = URLComponents(string: "https://serpapi.com/search")!
        components.queryItems = [
            URLQueryItem(name: "engine", value: "google_lens"),
            URLQueryItem(name: "url", value: imageURL.absoluteString),
            URLQueryItem(name: "api_key", value: ReverseImageSearchConfig.serpApiAPIKey)
        ]

        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(status) else {
            let body = String(data: data, encoding: .utf8) ?? "<no body>"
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

// MARK: - Yandex Browser-Driven Search

/// Hosts the Yandex `WKWebView` in a plain, visible sheet — a title bar and a Cancel button,
/// nothing else. Presented and dismissed entirely by `YandexBrowserSearchDriver` around each
/// search; this class has no logic of its own beyond laying out the web view and forwarding
/// the Cancel tap.
final class YandexBrowserSheetViewController: UIViewController {
    private let webView: WKWebView
    var onCancel: (() -> Void)?

    init(webView: WKWebView) {
        self.webView = webView
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Searching Yandex…"
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped)
        )

        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    @objc private func cancelTapped() {
        onCancel?()
    }
}

/// Drives Yandex's real web upload flow inside a `WKWebView` presented in a visible sheet,
/// instead of hand-built HTTP requests against a private, undocumented API contract.
///
/// Why this approach: the raw-HTTP version had to guess the upload URL, the multipart field
/// name, required headers/cookies, and the response JSON shape — all unpublished, all liable
/// to be subtly wrong. Driving an actual `WKWebView` sidesteps that entirely: the real page
/// carries its own cookies and does the upload however it actually works internally. We
/// automate the one step a real user would do (choosing a file) and then read the rendered
/// result page back out. The browser is shown in a sheet (not hidden off-screen) specifically
/// so a person can watch it and step in if needed — see the caveats below.
///
/// Caveats, honestly:
/// - This scrapes rendered HTML by CSS-selector guesswork (`Selectors` below), since there's
///   no way to inspect Yandex's live markup from here. If results stop appearing, that's the
///   first (and likely only) place to fix — much narrower than re-guessing an entire API.
/// - Yandex may show a consent dialog or a "confirm you're human" challenge for automated-
///   looking traffic. The driver can't solve that on its own, but because the sheet is
///   visible, a person can solve it by hand — `waitForResults` gives them up to 90 seconds to.
/// - Loading a real web page is slower (seconds, not milliseconds) than a raw API call, and
///   uses more memory. That's the tradeoff for not depending on reverse-engineered internals.
@MainActor
final class YandexBrowserSearchDriver: NSObject, WKNavigationDelegate {
    /// The one place to edit if Yandex changes its page layout and scraping stops working.
    ///
    /// `fileInput` trigger and entry URL are confirmed against a real recorded automation run
    /// through Yandex's *mobile touch* UI (`yandex.com/images/touch/`), not the desktop one —
    /// `button[name="cbir"]` is the real "search by image" trigger there.
    ///
    /// `resultLinkSelector` deliberately requires `img_url=` in the href, not just `cbir_id`.
    /// The touch UI's own internal tab links (search-by-image / similar / etc.) also carry
    /// `cbir_id` and render immediately on page load — before genuine per-site match links
    /// exist — so matching on `cbir_id` alone made `waitForResults` fire early on those tab
    /// links every time. They use a plain `url` param (pointing back at your own uploaded
    /// image), not `img_url`, so `extractResults` correctly filtered them out afterward —
    /// which is why searches were completing with zero results instead of timing out.
    private enum Selectors {
        static let fileInput = "input[type=\"file\"]"
        static let resultLinkSelector = "a[href*=\"img_url=\"]"
    }

    enum DriverError: LocalizedError {
        case noPresenter
        case noFileInput
        case timedOut
        case blocked
        case cancelledByUser

        var errorDescription: String? {
            switch self {
            case .noPresenter: return "No screen available to present the browser from."
            case .noFileInput: return "Couldn't find Yandex's upload control after trying to reveal it — check the Xcode console for a page diagnostic dump (search for \"YandexBrowserSearchDriver\") to see what changed."
            case .timedOut: return "Yandex didn't return results in time."
            case .blocked: return "Yandex may be showing a verification challenge that needs a person to solve it."
            case .cancelledByUser: return "Search cancelled."
            }
        }
    }

    private weak var presentingViewController: UIViewController?
    private var webView: WKWebView?
    private weak var sheetViewController: YandexBrowserSheetViewController?
    private var navigationContinuation: CheckedContinuation<Void, Error>?
    private var userCancelled = false

    init(presentingViewController: UIViewController) {
        self.presentingViewController = presentingViewController
    }

    func search(image: UIImage) async throws -> [ImageMatch] {
        guard let presentingViewController else { throw DriverError.noPresenter }
        userCancelled = false
        let webView = await presentSheet(over: presentingViewController)
        defer { dismissSheet() }

        try await load(webView, url: URL(string: "https://yandex.com/images/touch/")!)
        try checkUserCancelled()

        guard let jpeg = image.resizedForYandexUpload().jpegData(compressionQuality: 0.6) else {
            throw ImgBBError.encodingFailed
        }

        let dispatched = try await runUploadScript(webView, base64: jpeg.base64EncodedString())
        guard dispatched else { throw DriverError.noFileInput }

        try await waitForResults(webView)
        let siteMatches = try await extractResults(webView)
        let upgradedSiteMatches = await upgradeResultsWithDetailView(webView, results: siteMatches)
        let similarMatches = await extractSimilarImages(webView)
        return upgradedSiteMatches + similarMatches
    }

    private func checkUserCancelled() throws {
        if userCancelled { throw DriverError.cancelledByUser }
    }

    /// Presents the browser in a visible sheet rather than off-screen, so a person can watch
    /// the Yandex page load — and, importantly, can solve a verification challenge themselves
    /// if Yandex shows one, since the driver has no way to do that on its own.
    private func presentSheet(over presenter: UIViewController) async -> WKWebView {
        let webView = makeOrReuseWebView()
        let sheet = YandexBrowserSheetViewController(webView: webView)
        sheet.onCancel = { [weak self] in
            guard let self else { return }
            self.userCancelled = true
            self.navigationContinuation?.resume(throwing: DriverError.cancelledByUser)
            self.navigationContinuation = nil
        }
        sheetViewController = sheet
        let nav = UINavigationController(rootViewController: sheet)
        nav.modalPresentationStyle = .pageSheet
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            presenter.present(nav, animated: true) { continuation.resume() }
        }
        return webView
    }

    private func dismissSheet() {
        guard let sheetViewController else { return }
        sheetViewController.presentingViewController?.dismiss(animated: true)
        self.sheetViewController = nil
    }

    private func makeOrReuseWebView() -> WKWebView {
        if let webView { return webView }
        let newWebView = WKWebView(frame: .zero)
        newWebView.navigationDelegate = self
        newWebView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        webView = newWebView
        return newWebView
    }

    private func load(_ webView: WKWebView, url: URL) async throws {
        try await withCheckedThrowingContinuation { continuation in
            navigationContinuation = continuation
            webView.load(URLRequest(url: url))
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.navigationContinuation?.resume()
            self.navigationContinuation = nil
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            self.navigationContinuation?.resume(throwing: error)
            self.navigationContinuation = nil
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            self.navigationContinuation?.resume(throwing: error)
            self.navigationContinuation = nil
        }
    }

    /// Simulates picking a file the way a real tap on Yandex's upload control would.
    ///
    /// The raw `input[type=file]` is very likely hidden until the camera/upload icon in the
    /// search bar is interacted with, and it may render in asynchronously by the page's own
    /// JS after the initial navigation finishes — so this tries a couple of plausible click
    /// triggers first, then polls for the input to show up, rather than checking exactly once
    /// right after page load.
    private func runUploadScript(_ webView: WKWebView, base64: String) async throws -> Bool {
        _ = try? await webView.evaluateJavaScript(Self.triggerUploadUIScript)

        guard try await waitForFileInput(webView) else {
            if let diagnostics = try? await webView.evaluateJavaScript(Self.diagnosticsScript) as? String {
                // Printed rather than swallowed: this is the actual page structure Yandex
                // served, so it's the fastest way to figure out what selector actually needs
                // to change, without needing a full Safari Web Inspector session.
                print("[YandexBrowserSearchDriver] no file input found — page diagnostics: \(diagnostics)")
            }
            return false
        }

        let script = """
        (function() {
            function b64toBlob(b64Data, contentType) {
                const byteCharacters = atob(b64Data);
                const byteNumbers = new Array(byteCharacters.length);
                for (let i = 0; i < byteCharacters.length; i++) {
                    byteNumbers[i] = byteCharacters.charCodeAt(i);
                }
                const byteArray = new Uint8Array(byteNumbers);
                return new Blob([byteArray], { type: contentType });
            }
            const input = document.querySelector('\(Selectors.fileInput)');
            if (!input) { return false; }
            const blob = b64toBlob("\(base64)", "image/jpeg");
            const file = new File([blob], "search.jpg", { type: "image/jpeg" });
            const dt = new DataTransfer();
            dt.items.add(file);
            input.files = dt.files;
            input.dispatchEvent(new Event('change', { bubbles: true }));
            return true;
        })();
        """
        let result = try await webView.evaluateJavaScript(script)
        return (result as? Bool) ?? false
    }

    /// Best-effort click on whatever looks like the "search by image" trigger. Wrapped in
    /// try/catch per-candidate in JS so a missing element never breaks the flow — if none of
    /// these match, this is simply a no-op and `waitForFileInput` still gets a chance to find
    /// an input that was visible without any click at all.
    private static let triggerUploadUIScript = """
    (function() {
        const candidates = [
            'button[name="cbir"]',
            '[aria-label*="picture" i]',
            '[aria-label*="image" i]',
            '[aria-label*="photo" i]',
            '[class*="camera" i]',
            'button[class*="cbir" i]',
            '[data-bem*="cbir"]'
        ];
        for (const sel of candidates) {
            try {
                const el = document.querySelector(sel);
                if (el) { el.click(); return sel; }
            } catch (e) {}
        }
        return null;
    })();
    """

    private static let diagnosticsScript = """
    (function() {
        const buttons = Array.from(document.querySelectorAll('button')).slice(0, 10).map(function(b) {
            return ((b.getAttribute('aria-label') || b.className || '') + '').slice(0, 40);
        });
        return JSON.stringify({
            url: location.href,
            title: document.title,
            totalInputs: document.querySelectorAll('input').length,
            fileInputs: document.querySelectorAll('input[type="file"]').length,
            sampleButtons: buttons
        });
    })();
    """

    /// Finds elements that *look* like results lists by counting outbound-link density
    /// rather than by class name, since the class-name hints are exactly what's failing.
    /// Whatever shows up in `denseContainerClassNames` here is almost certainly the real
    /// results panel — update `Selectors.resultLinkSelector` if this changes again.
    private static let extractionDiagnosticsScript = """
    (function() {
        const externalLinks = Array.from(document.querySelectorAll('a[href^="http"]')).filter(function(a) {
            return a.href.indexOf('yandex.') === -1;
        });
        const dense = Array.from(document.querySelectorAll('div,ul,ol,section,li'))
            .filter(function(el) { return el.querySelectorAll('a[href^="http"]').length >= 3; })
            .slice(0, 8)
            .map(function(el) { return (el.className || '').toString().slice(0, 60); });
        return JSON.stringify({
            url: location.href,
            title: document.title,
            totalExternalLinks: externalLinks.length,
            sampleExternalLinks: externalLinks.slice(0, 5).map(function(a) { return a.href; }),
            denseContainerClassNames: dense
        });
    })();
    """

    private func waitForFileInput(_ webView: WKWebView, timeout: TimeInterval = 20) async throws -> Bool {
        let start = Date()
        let checkScript = "document.querySelectorAll('\(Selectors.fileInput)').length > 0;"
        while Date().timeIntervalSince(start) < timeout {
            try Task.checkCancellation()
            try checkUserCancelled()
            let found = (try? await webView.evaluateJavaScript(checkScript)) as? Bool ?? false
            if found { return true }
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        return false
    }

    /// Polls (rather than waits for a single navigation event) since Yandex may update the
    /// results panel via in-page JS without a full page navigation. The timeout is generous
    /// (90s, not 15s) because the browser is now visible — a person may need those seconds to
    /// dismiss a consent dialog or clear a verification challenge before results ever appear.
    private func waitForResults(_ webView: WKWebView, timeout: TimeInterval = 90) async throws {
        let start = Date()
        let checkScript = Self.resultAnchorsHelper + "__findResultAnchors().length > 0;"
        while Date().timeIntervalSince(start) < timeout {
            try Task.checkCancellation()
            try checkUserCancelled()
            let ready = (try? await webView.evaluateJavaScript(checkScript)) as? Bool ?? false
            if ready { return }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw DriverError.timedOut
    }


    private static let resultAnchorsHelper = """
    function __findResultAnchors() {
        return Array.from(document.querySelectorAll('div[id]'))
            .filter(function(d) { return /^[0-9a-f]{16,40}$/i.test(d.id); })
            .map(function(d) { return d.querySelector(':scope > div > div > a'); })
            .filter(function(a) { return a && a.querySelector('img'); });
    }
    """


    private func extractResults(_ webView: WKWebView) async throws -> [ImageMatch] {
        let script = Self.resultAnchorsHelper + """
        (function() {
            function bestImageURL(img) {
                var candidates = [
                    img.getAttribute('data-src'),
                    img.getAttribute('data-original'),
                    img.getAttribute('data-lazy-src')
                ].filter(Boolean);

                var srcset = img.getAttribute('srcset') || img.getAttribute('data-srcset');
                if (srcset) {
                    var best = null, bestScale = 0;
                    srcset.split(',').forEach(function(entry) {
                        var parts = entry.trim().split(/\\s+/);
                        var scale = parseFloat(parts[1]) || 1;
                        if (parts[0] && scale > bestScale) { bestScale = scale; best = parts[0]; }
                    });
                    if (best) candidates.push(best);
                }

                candidates.push(img.getAttribute('src'));
                return candidates.find(Boolean) || null;
            }

            const anchors = __findResultAnchors();
            const seen = new Set();
            const results = [];
            let debugTile = null;

            anchors.forEach(function(a) {
                try {
                    const hrefRaw = a.getAttribute('href');
                    if (!hrefRaw) return;
                    const hrefURL = new URL(hrefRaw, location.origin);

                    let sourceURL = null;
                    // A real saved results page confirmed every tile's href carries the
                    // actual full-resolution asset directly — e.g.
                    // i.pinimg.com/originals/xx/xx/xx/name.jpg, or /orig on Yandex's own
                    // CDN — in `img_url` (or, on some layouts, `url`) whenever the href
                    // itself is still Yandex-internal. That's captured separately as
                    // `directImage` and preferred below over the tile's own grid preview,
                    // which is capped at a fixed small display size no matter what.
                    let directImage = null;
                    if (hrefURL.hostname && hrefURL.hostname.indexOf('yandex.') === -1) {
                        sourceURL = hrefURL.href;
                    } else {
                        directImage = hrefURL.searchParams.get('img_url') || hrefURL.searchParams.get('url');
                        sourceURL = directImage;
                    }
                    if (!sourceURL || seen.has(sourceURL)) return;
                    seen.add(sourceURL);

                    let domain = '';
                    try { domain = new URL(sourceURL).hostname; } catch (e) {}

                    const img = a.querySelector('img');
                    let thumb = img ? bestImageURL(img) : null;
                    if (thumb && thumb.indexOf('//') === 0) { thumb = 'https:' + thumb; }
                    const title = img ? (img.getAttribute('alt') || '').trim() : '';
                    const naturalW = img ? img.naturalWidth : 0;
                    const naturalH = img ? img.naturalHeight : 0;

                    if (!debugTile && img) {
                        debugTile = {
                            attributes: Array.from(img.attributes).map(function(attr) { return attr.name + '=' + attr.value.slice(0, 80); }),
                            naturalWidth: img.naturalWidth,
                            naturalHeight: img.naturalHeight,
                            htmlWidth: img.getAttribute('width'),
                            htmlHeight: img.getAttribute('height'),
                            chosenImageURL: thumb
                        };
                    }

                    // `naturalW`/`naturalH` describe the tile's own small preview, not
                    // `directImage` — so when a direct image is available its dimensions
                    // are deliberately left unknown rather than mislabeled with the
                    // preview's size.
                    results.push({
                        link: sourceURL,
                        title: title,
                        domain: domain,
                        image: directImage || thumb,
                        width: directImage ? null : (naturalW > 0 ? Math.round(naturalW) : null),
                        height: directImage ? null : (naturalH > 0 ? Math.round(naturalH) : null)
                    });
                } catch (e) {}
            });
            return JSON.stringify({ results: results.slice(0, 40), debugTile: debugTile });
        })();
        """
        guard let jsonString = try await webView.evaluateJavaScript(script) as? String,
              let data = jsonString.data(using: .utf8) else {
            return []
        }

        struct ScrapedSite: Decodable {
            let link: String
            let title: String?
            let domain: String?
            let image: String?
            let width: Int?
            let height: Int?
        }
        struct ScrapedResponse: Decodable {
            let results: [ScrapedSite]
            let debugTile: [String: JSONAny]?
        }

        let decoded = try? JSONDecoder().decode(ScrapedResponse.self, from: data)
        let sites = decoded?.results ?? []

        // Printed once per search regardless of whether results were found, so the actual
        // attributes Yandex is currently rendering on a tile (including any bigger lazy-load
        // source) are visible in the console next time the markup needs adjusting.
        if let debugTile = decoded?.debugTile {
            print("[YandexBrowserSearchDriver] sample result tile: \(debugTile)")
        }

        if sites.isEmpty {
            // The page genuinely has matches (per a real browser) but the confirmed
            // selector found none — Yandex likely changed the markup again since this
            // was last checked against a real device.
            if let diagnostics = try? await webView.evaluateJavaScript(Self.extractionDiagnosticsScript) as? String {
                print("[YandexBrowserSearchDriver] extraction found 0 sites — page diagnostics: \(diagnostics)")
            }
        }

        return sites.compactMap { site in
            guard !site.link.isEmpty else { return nil }
            return ImageMatch(
                title: (site.title?.isEmpty ?? true) ? nil : site.title,
                link: site.link,
                domain: site.domain,
                image: site.image,
                imageWidth: site.width,
                imageHeight: site.height,
                date: nil
            )
        }
    }

    // MARK: Show Results — opening into each tile for the real image

    /// `extractResults` above only ever reads a tile's own grid preview — a Yandex-hosted
    /// crop capped well below the original asset, same problem the Similar Images tab has.
    /// This does for "Show results" what `extractSimilarImages` already does for Similar
    /// Images: open a handful of the top tiles and pull something bigger out of wherever
    /// they lead.
    ///
    /// The key difference from Similar Images is *how* a tile opens. A Similar Images tile
    /// is a same-document JS overlay, so `openTileAndExtractDetail` never leaves the page.
    /// A "Show results" tile is a real `<a href>` (per `extractResults`'s own href-handling
    /// — see its doc comment above): tapping it either lands on Yandex's own larger preview
    /// page for that match, or goes straight off-site to the source. Either way this follows
    /// the link for real, reads the destination's biggest `<img>` plus (when the destination
    /// is still Yandex) an outbound "Main Source" link, then calls `goBack()` to return —
    /// intentionally, unlike `closeTileDetail`'s avoidance of `goBack()`, since this really
    /// did navigate forward and one step back is the correct way to undo that.
    ///
    /// Only ever upgrades `image`/`imageWidth`/`imageHeight` on a match — never `link`,
    /// `domain`, or `title`, which already came from the tile's own href/alt text and
    /// shouldn't be second-guessed by whatever the opened page happens to render. Bounded
    /// and best-effort like `extractSimilarImages`: only the first `maxOpen` tiles are
    /// opened (every tile would be slow, and repeated navigation risks Yandex rate-limiting
    /// or a verification challenge), and a tile that doesn't cooperate just keeps its
    /// original preview thumb instead of failing the whole search.
    private func upgradeResultsWithDetailView(_ webView: WKWebView, results: [ImageMatch], maxOpen: Int = 5) async -> [ImageMatch] {
        guard !results.isEmpty else { return results }
        var upgraded = results
        let openCount = min(results.count, maxOpen)

        for index in 0..<openCount {
            if userCancelled { break }
            let current = upgraded[index]
            // The fix in `extractResults` above already resolves `image` to the tile's
            // real source asset (in which case it equals `link`) whenever Yandex exposes
            // one directly via `img_url`/`url` on its own redirect link — confirmed to be
            // the common case on a real saved results page. Opening the tile only helps
            // the remainder, where the href was already off-Yandex to begin with and
            // there's nothing better without actually visiting it.
            guard current.image != current.link else { continue }
            guard let detail = await openResultAndExtractDetail(webView, index: index) else { continue }
            guard
                let heroSrc = detail.heroSrc,
                isBiggerCandidate(width: detail.heroWidth, height: detail.heroHeight,
                                   thanWidth: current.imageWidth, height: current.imageHeight)
            else { continue }

            upgraded[index] = ImageMatch(
                title: current.title,
                link: current.link,
                domain: current.domain,
                image: heroSrc,
                imageWidth: detail.heroWidth ?? current.imageWidth,
                imageHeight: detail.heroHeight ?? current.imageHeight,
                date: current.date
            )
        }

        return upgraded
    }

    /// A candidate with no reported size is treated as an upgrade too, since the grid
    /// preview it would otherwise replace practically never has trustworthy dimensions
    /// (see the `naturalWidth`/`naturalHeight` note on `extractResults` above).
    private func isBiggerCandidate(width: Int?, height: Int?, thanWidth currentWidth: Int?, height currentHeight: Int?) -> Bool {
        guard let width, let height else { return false }
        guard let currentWidth, let currentHeight else { return true }
        return width * height > currentWidth * currentHeight
    }

    /// Opens the `index`-th "Show results" tile by following its own link (re-selected
    /// fresh by position, same reasoning as `openTileAndExtractDetail`), waits for whatever
    /// it leads to, extracts a hero image / Main Source, then always tries to return to the
    /// grid before handing back — so a failure here never leaves the web view stranded on
    /// some other page.
    private func openResultAndExtractDetail(_ webView: WKWebView, index: Int) async -> SimilarTileDetail? {
        let startURL = await currentLocationHref(webView)

        let clickScript = Self.resultAnchorsHelper + """
        (function() {
            var anchors = __findResultAnchors();
            var anchor = anchors[\(index)];
            if (!anchor) { return false; }
            // These tiles are real <a target="_blank"> links (confirmed on a real saved
            // results page) — with no WKUIDelegate handling new-window requests, clicking
            // one as-is does nothing at all. Stripping the target first makes it navigate
            // this same web view instead, which is what the rest of this function expects.
            anchor.removeAttribute('target');
            anchor.click();
            return true;
        })();
        """
        guard (try? await webView.evaluateJavaScript(clickScript)) as? Bool == true else { return nil }

        guard await waitForLocationChange(webView, awayFrom: startURL) else { return nil }
        guard (try? await waitForTileDetail(webView)) == true else {
            await goBackToResultsGrid(webView, expecting: startURL)
            return nil
        }

        let currentHost = (await currentLocationHref(webView)).flatMap { URL(string: $0)?.host } ?? ""

        let extractScript = Self.bestImageURLHelper + """
        (function() {
            var imgs = Array.from(document.querySelectorAll('img'));
            var hero = null, heroArea = 0;
            imgs.forEach(function(img) {
                var w = img.naturalWidth || 0, h = img.naturalHeight || 0;
                if (w < 400 || h < 400) { return; }
                var area = w * h;
                if (area > heroArea) {
                    var src = __bestImageURL(img);
                    if (!src) { return; }
                    if (src.indexOf('//') === 0) { src = 'https:' + src; }
                    heroArea = area;
                    hero = { src: src, width: w, height: h };
                }
            });

            var sourceLink = Array.from(document.querySelectorAll('a[href^="http"]')).find(function(a) {
                try {
                    var h = new URL(a.href).hostname;
                    return h.indexOf('yandex.') === -1 && h !== \(jsStringLiteral(currentHost));
                } catch (e) { return false; }
            });

            var currentIsSource = location.hostname.indexOf('yandex.') === -1;

            return JSON.stringify({
                heroSrc: hero ? hero.src : null,
                heroWidth: hero ? hero.width : null,
                heroHeight: hero ? hero.height : null,
                sourceHref: sourceLink ? sourceLink.href : (currentIsSource ? location.href : null)
            });
        })();
        """

        let detail: SimilarTileDetail?
        if
            let jsonString = try? await webView.evaluateJavaScript(extractScript) as? String,
            let data = jsonString.data(using: .utf8)
        {
            detail = try? JSONDecoder().decode(SimilarTileDetail.self, from: data)
        } else {
            detail = nil
        }

        await goBackToResultsGrid(webView, expecting: startURL)
        return detail
    }

    private func currentLocationHref(_ webView: WKWebView) async -> String? {
        (try? await webView.evaluateJavaScript("location.href;")) as? String
    }

    /// Polls rather than relying on `WKNavigationDelegate`, matching every other wait in
    /// this class — a tile's own link may swap the page via history/JS rather than a
    /// classic full-page navigation, so watching `location.href` change is more reliable
    /// than trying to hook a single navigation callback.
    private func waitForLocationChange(_ webView: WKWebView, awayFrom startURL: String?, timeout: TimeInterval = 8) async -> Bool {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if userCancelled { return false }
            let ready = (try? await webView.evaluateJavaScript(
                "document.readyState === 'complete' && location.href !== \(jsStringLiteral(startURL));"
            )) as? Bool ?? false
            if ready { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return false
    }

    /// Undoes `openResultAndExtractDetail`'s forward navigation. `goBack()` is the right
    /// tool here (unlike in `closeTileDetail`) because this class is the one that drove the
    /// forward navigation in the first place, so there's no risk of unwinding past it.
    private func goBackToResultsGrid(_ webView: WKWebView, expecting startURL: String?) async {
        guard webView.canGoBack else { return }
        webView.goBack()
        let start = Date()
        while Date().timeIntervalSince(start) < 5 {
            let backHome = (try? await webView.evaluateJavaScript(
                "document.readyState === 'complete' && location.href === \(jsStringLiteral(startURL));"
            )) as? Bool ?? false
            if backHome { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    private func jsStringLiteral(_ value: String?) -> String {
        guard let value, let data = try? JSONEncoder().encode(value), let json = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return json
    }

    // MARK: Similar Images (higher-resolution supplement)

    /// The "sites containing this image" tab (`extractResults` above) is what actually gives
    /// per-site source links, but its tiles are small, fixed-size crops. Yandex's "Similar
    /// images" tab (a `nav` of tabs whose second link opens it) shows its *own* catalog — but
    /// the grid tiles there (`<img>` nested inside a `span`, per a real recorded DOM) are
    /// **also** just capped preview thumbnails, not the real asset. Opening a tile is what
    /// actually loads something bigger, so for each tile this clicks it, waits for whatever
    /// detail/lightbox view Yandex renders, and pulls out of *that*:
    ///   1. a "main source" link — an outbound (non-yandex) URL, if the detail view exposes
    ///      one, which becomes a proper site result (and can go through the same source-page
    ///      og:image fetch as everything else), or failing that
    ///   2. the largest `<img>` that appears in the detail view itself (its "hero" image, which
    ///      Yandex renders larger than any grid tile).
    /// Only if a tile's detail view can't be opened, doesn't render in time, or yields neither
    /// of the above does this fall back to that tile's own (small) grid preview — so a tile
    /// that doesn't cooperate still contributes something rather than nothing.
    ///
    /// Entirely best-effort throughout: any failure just means fewer supplementary results,
    /// never a failed search.
    private func extractSimilarImages(_ webView: WKWebView) async -> [ImageMatch] {
        guard (try? await clickSimilarImagesTab(webView)) == true else { return [] }
        guard (try? await waitForSimilarImages(webView)) == true else { return [] }
        guard let tiles = await scrapeSimilarTileSummaries(webView), !tiles.isEmpty else { return [] }

        var matches: [ImageMatch] = []
        let maxTiles = min(tiles.count, 4)

        for index in 0..<maxTiles {
            if userCancelled { break }
            if let opened = await openTileAndExtractDetail(webView, index: index) {
                matches.append(opened)
            } else {
                matches.append(tiles[index].asImageMatch())
            }
            // No need to restore the grid after the last tile — we're done reading it either way.
            if index < maxTiles - 1 {
                await closeTileDetail(webView, expectedTileCount: tiles.count)
            }
        }

        return matches
    }

    /// One tile's own grid-preview info — used both to pick which tiles to open (largest
    /// previews first) and as the fallback result if opening a given tile doesn't pan out.
    private struct SimilarTileSummary: Decodable {
        let src: String
        let width: Int
        let height: Int
        let alt: String?

        func asImageMatch() -> ImageMatch {
            ImageMatch(
                title: (alt?.isEmpty ?? true) ? "Similar Image" : alt,
                link: src,
                domain: "Yandex (Similar, preview)",
                image: src,
                imageWidth: width,
                imageHeight: height,
                date: nil
            )
        }
    }

    private func scrapeSimilarTileSummaries(_ webView: WKWebView) async -> [SimilarTileSummary]? {
        let script = Self.bestImageURLHelper + """
        (function() {
            var imgs = Array.from(document.querySelectorAll('span > img'))
                .filter(function(img) { return img.naturalWidth >= 200 && img.naturalHeight >= 200; });
            var seen = new Set();
            var out = [];
            imgs.forEach(function(img) {
                var src = __bestImageURL(img);
                if (!src) { return; }
                if (src.indexOf('//') === 0) { src = 'https:' + src; }
                if (seen.has(src)) { return; }
                seen.add(src);
                out.push({
                    src: src,
                    width: img.naturalWidth,
                    height: img.naturalHeight,
                    alt: (img.getAttribute('alt') || '').trim()
                });
            });
            out.sort(function(a, b) { return (b.width * b.height) - (a.width * a.height); });
            return JSON.stringify(out.slice(0, 6));
        })();
        """

        guard
            let jsonString = try? await webView.evaluateJavaScript(script) as? String,
            let data = jsonString.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode([SimilarTileSummary].self, from: data)
    }

    private struct SimilarTileDetail: Decodable {
        let heroSrc: String?
        let heroWidth: Int?
        let heroHeight: Int?
        let sourceHref: String?
    }

    /// Clicks the tile at `index` (re-selected fresh each time, by position, since DOM node
    /// references don't survive across separate `evaluateJavaScript` calls) and, once
    /// something bigger has rendered, extracts the main-source link or hero image from it.
    private func openTileAndExtractDetail(_ webView: WKWebView, index: Int) async -> ImageMatch? {
        let clickScript = """
        (function() {
            var tiles = Array.from(document.querySelectorAll('span > img'))
                .filter(function(img) { return img.naturalWidth >= 200 && img.naturalHeight >= 200; });
            var tile = tiles[\(index)];
            if (!tile) { return false; }
            // The "open detail" handler is usually attached a level or two above the <img>
            // itself, not on the image directly.
            var target = tile.closest('a,[role="button"],[tabindex]') || tile.parentElement || tile;
            target.click();
            return true;
        })();
        """
        guard (try? await webView.evaluateJavaScript(clickScript)) as? Bool == true else { return nil }
        guard (try? await waitForTileDetail(webView)) == true else { return nil }

        let extractScript = Self.bestImageURLHelper + """
        (function() {
            var imgs = Array.from(document.querySelectorAll('img'));
            var hero = null, heroArea = 0;
            imgs.forEach(function(img) {
                var w = img.naturalWidth || 0, h = img.naturalHeight || 0;
                if (w < 400 || h < 400) { return; }
                var area = w * h;
                if (area > heroArea) {
                    var src = __bestImageURL(img);
                    if (!src) { return; }
                    if (src.indexOf('//') === 0) { src = 'https:' + src; }
                    heroArea = area;
                    hero = { src: src, width: w, height: h };
                }
            });

            var sourceLink = Array.from(document.querySelectorAll('a[href^="http"]')).find(function(a) {
                try { return new URL(a.href).hostname.indexOf('yandex.') === -1; } catch (e) { return false; }
            });

            return JSON.stringify({
                heroSrc: hero ? hero.src : null,
                heroWidth: hero ? hero.width : null,
                heroHeight: hero ? hero.height : null,
                sourceHref: sourceLink ? sourceLink.href : null
            });
        })();
        """

        guard
            let jsonString = try? await webView.evaluateJavaScript(extractScript) as? String,
            let data = jsonString.data(using: .utf8),
            let detail = try? JSONDecoder().decode(SimilarTileDetail.self, from: data)
        else { return nil }

        // A real outbound link is the better result when we get one: it's a genuine source
        // page, which can then go through the same og:image upgrade every other result does.
        if let sourceHref = detail.sourceHref, let sourceURL = URL(string: sourceHref) {
            return ImageMatch(
                title: nil,
                link: sourceHref,
                domain: sourceURL.host,
                image: detail.heroSrc,
                imageWidth: detail.heroWidth,
                imageHeight: detail.heroHeight,
                date: nil
            )
        }

        if let heroSrc = detail.heroSrc {
            return ImageMatch(
                title: "Similar Image",
                link: heroSrc,
                domain: "Yandex (Similar, larger)",
                image: heroSrc,
                imageWidth: detail.heroWidth,
                imageHeight: detail.heroHeight,
                date: nil
            )
        }

        return nil
    }

    /// Waits for whatever Yandex renders after a tile is tapped: either a meaningfully bigger
    /// image than any grid tile (>=400px both dimensions), or an outbound source link.
    private func waitForTileDetail(_ webView: WKWebView, timeout: TimeInterval = 5) async throws -> Bool {
        let start = Date()
        let checkScript = """
        (function() {
            var hasHero = Array.from(document.querySelectorAll('img')).some(function(img) {
                return (img.naturalWidth || 0) >= 400 && (img.naturalHeight || 0) >= 400;
            });
            var hasSourceLink = Array.from(document.querySelectorAll('a[href^="http"]')).some(function(a) {
                try { return new URL(a.href).hostname.indexOf('yandex.') === -1; } catch (e) { return false; }
            });
            return hasHero || hasSourceLink;
        })();
        """
        while Date().timeIntervalSince(start) < timeout {
            try Task.checkCancellation()
            let ready = (try? await webView.evaluateJavaScript(checkScript)) as? Bool ?? false
            if ready { return true }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        return false
    }

    /// Restores the tile grid before moving on to the next one. Deliberately avoids
    /// `WKWebView.goBack()` — the detail view is presumed to be a same-document, JS-driven
    /// overlay rather than a real navigation, and calling `goBack()` on a reused web view could
    /// just as easily unwind to an unrelated earlier search. Instead this tries a handful of
    /// generic close triggers, then falls back to simply re-opening the Similar Images tab,
    /// which reliably resets things even without knowing exactly what overlay was left behind.
    /// Bounded to a few seconds either way — this never blocks the rest of the search.
    private func closeTileDetail(_ webView: WKWebView, expectedTileCount: Int) async {
        let closeScript = """
        (function() {
            var candidates = [
                '[aria-label*="close" i]',
                'button[class*="close" i]',
                '[data-bem*="close"]'
            ];
            for (var i = 0; i < candidates.length; i++) {
                try {
                    var el = document.querySelector(candidates[i]);
                    if (el) { el.click(); return true; }
                } catch (e) {}
            }
            try {
                document.activeElement && document.activeElement.blur();
                document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
            } catch (e) {}
            return false;
        })();
        """
        _ = try? await webView.evaluateJavaScript(closeScript)

        let checkScript = """
        Array.from(document.querySelectorAll('span > img'))
            .filter(function(img) { return img.naturalWidth >= 200 && img.naturalHeight >= 200; })
            .length >= \(expectedTileCount);
        """
        let start = Date()
        while Date().timeIntervalSince(start) < 4 {
            let restored = (try? await webView.evaluateJavaScript(checkScript)) as? Bool ?? false
            if restored { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }

        _ = try? await clickSimilarImagesTab(webView)
        _ = try? await waitForSimilarImages(webView, timeout: 4)
    }

    /// Prefers a tab whose visible text/aria-label mentions "similar" (or its Russian
    /// equivalent, in case the touch UI ever renders localized). Falls back to the second
    /// link inside whatever `nav` looks like the results tab bar — the structural position
    /// confirmed by hand, for when Yandex's markup carries no useful label to match on.
    private static let findSimilarImagesTabLinkHelper = """
    function __findSimilarImagesTabLink() {
        var candidates = Array.from(document.querySelectorAll('nav a, [role="tab"]'));
        var byText = candidates.find(function(a) {
            var t = ((a.textContent || '') + ' ' + (a.getAttribute('aria-label') || '')).toLowerCase();
            return t.indexOf('similar') !== -1 || t.indexOf('похож') !== -1;
        });
        if (byText) { return byText; }

        var navs = Array.from(document.querySelectorAll('nav'));
        for (var i = 0; i < navs.length; i++) {
            var links = navs[i].querySelectorAll(':scope a');
            if (links.length >= 2) { return links[1]; }
        }
        return null;
    }
    """

    private func clickSimilarImagesTab(_ webView: WKWebView) async throws -> Bool {
        let script = Self.findSimilarImagesTabLinkHelper + """
        (function() {
            var link = __findSimilarImagesTabLink();
            if (!link) { return false; }
            link.click();
            return true;
        })();
        """
        let result = try await webView.evaluateJavaScript(script)
        return (result as? Bool) ?? false
    }

    /// Same shared bestImageURL logic `extractResults` uses (lazy-load attrs / srcset before
    /// falling back to `src`), pulled out so both extraction passes can use it.
    private static let bestImageURLHelper = """
    function __bestImageURL(img) {
        var candidates = [
            img.getAttribute('data-src'),
            img.getAttribute('data-original'),
            img.getAttribute('data-lazy-src')
        ].filter(Boolean);

        var srcset = img.getAttribute('srcset') || img.getAttribute('data-srcset');
        if (srcset) {
            var best = null, bestScale = 0;
            srcset.split(',').forEach(function(entry) {
                var parts = entry.trim().split(/\\s+/);
                var scale = parseFloat(parts[1]) || 1;
                if (parts[0] && scale > bestScale) { bestScale = scale; best = parts[0]; }
            });
            if (best) candidates.push(best);
        }

        candidates.push(img.getAttribute('src'));
        return candidates.find(Boolean) || null;
    }
    """

    /// Polls (rather than a fixed sleep) since the similar-images grid renders in async after
    /// the tab click, same as the initial results grid did. Short timeout and non-throwing on
    /// expiry — this whole feature is a nice-to-have, not something worth failing the search over.
    private func waitForSimilarImages(_ webView: WKWebView, timeout: TimeInterval = 8) async throws -> Bool {
        let start = Date()
        let checkScript = """
        Array.from(document.querySelectorAll('span > img'))
            .filter(function(img) { return img.naturalWidth >= 200 && img.naturalHeight >= 200; })
            .length > 0;
        """
        while Date().timeIntervalSince(start) < timeout {
            try Task.checkCancellation()
            let ready = (try? await webView.evaluateJavaScript(checkScript)) as? Bool ?? false
            if ready { return true }
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        return false
    }
}

/// Minimal type-erased `Decodable` used only to accept the loosely-shaped `debugTile`
/// diagnostics object (mixed strings/numbers/nulls) without hand-writing a fixed schema
/// for something that only ever gets printed to the console.
enum JSONAny: Decodable, CustomStringConvertible {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONAny])
    case object([String: JSONAny])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let v = try? container.decode(String.self) { self = .string(v) }
        else if let v = try? container.decode(Double.self) { self = .number(v) }
        else if let v = try? container.decode(Bool.self) { self = .bool(v) }
        else if let v = try? container.decode([JSONAny].self) { self = .array(v) }
        else if let v = try? container.decode([String: JSONAny].self) { self = .object(v) }
        else { self = .null }
    }

    var description: String {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
        case .bool(let b): return String(b)
        case .array(let a): return "[" + a.map(\.description).joined(separator: ", ") + "]"
        case .object(let o): return "{" + o.map { "\($0.key): \($0.value.description)" }.joined(separator: ", ") + "}"
        case .null: return "null"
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

// MARK: - Save Helper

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

// MARK: - Full-Resolution Image Fetching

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

// MARK: - Search History (new feature)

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

/// Recent-searches list. Tapping an entry hands it back to the caller so the parent
/// screen can restore it instantly — no re-upload, no re-search, since the matches
/// are already sitting in the entry.
final class SearchHistoryViewController: UITableViewController {

    var onSelect: ((SearchHistoryEntry) -> Void)?

    private let store = SearchHistoryStore.shared
    private var entries: [SearchHistoryEntry] = []

    private let emptyView = ReverseImageSearchViewController.unavailableView(
        systemImage: "clock.arrow.circlepath",
        title: "No Recent Searches",
        message: "Searches you run will show up here so you can jump back to them."
    )

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Search History"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "HistoryCell")
        tableView.rowHeight = 76
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Done", style: .done, target: self, action: #selector(doneTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Clear", style: .plain, target: self, action: #selector(clearTapped))
        reload()
    }

    private func reload() {
        entries = store.entries
        tableView.reloadData()
        navigationItem.rightBarButtonItem?.isEnabled = !entries.isEmpty

        emptyView.translatesAutoresizingMaskIntoConstraints = false
        if entries.isEmpty {
            tableView.backgroundView = emptyView
        } else {
            tableView.backgroundView = nil
        }
    }

    @objc private func doneTapped() { dismiss(animated: true) }

    @objc private func clearTapped() {
        let alert = UIAlertController(title: "Clear History?", message: "This removes all recent searches from this device.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Clear", style: .destructive) { [weak self] _ in
            self?.store.clearAll()
            self?.reload()
        })
        present(alert, animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "HistoryCell", for: indexPath)
        let entry = entries[indexPath.row]

        var config = UIListContentConfiguration.subtitleCell()
        config.image = entry.thumbnail
        config.imageProperties.maximumSize = CGSize(width: 52, height: 52)
        config.imageProperties.cornerRadius = 8
        config.text = entry.resultCountLabel
        config.secondaryText = "\(entry.provider.displayName) · \(Self.relativeFormatter.localizedString(for: entry.date, relativeTo: Date()))"
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let entry = entries[indexPath.row]
        dismiss(animated: true) { [weak self] in
            self?.onSelect?(entry)
        }
    }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else { return }
        let entry = entries[indexPath.row]
        store.remove(entry)
        reload()
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()
}

// MARK: - SwiftUI Bridge

/// Lets MenuView's NavigationStack push the UIKit controller unchanged.
///
/// Important: navigationDestination embeds this representable's UIViewController
/// as a *child* inside SwiftUI's own hosting controller — it is never itself pushed
/// onto the real UINavigationController. That means its `navigationItem` (title, bar
/// buttons) has no effect on the visible nav bar; only SwiftUI's own `.navigationTitle`
/// / `.toolbar` modifiers do. So those live here instead, calling back into the
/// UIKit controller for the actual behavior.
struct ReverseImageSearchView: View {
    @State private var controller = ReverseImageSearchViewController()

    var body: some View {
        ReverseImageSearchControllerRepresentable(controller: controller)
            .navigationTitle("Reverse Image Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        controller.presentImagePicker()
                    } label: {
                        Image(systemName: "photo.badge.plus")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            controller.presentSearchHistory()
                        } label: {
                            Label("Search History", systemImage: "clock.arrow.circlepath")
                        }
                        Button {
                            controller.presentSortOptions()
                        } label: {
                            Label("Sort Results", systemImage: "arrow.up.arrow.down")
                        }
                        Divider()
                        Button {
                            controller.presentAPIKeySheet()
                        } label: {
                            Label("Search Settings", systemImage: "key")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
    }
}

private struct ReverseImageSearchControllerRepresentable: UIViewControllerRepresentable {
    let controller: ReverseImageSearchViewController

    func makeUIViewController(context: Context) -> ReverseImageSearchViewController { controller }
    func updateUIViewController(_ uiViewController: ReverseImageSearchViewController, context: Context) {}
}

// MARK: - Tips

/// Surfaces once to explain the long-press switcher on the + button, since a long-press
/// is otherwise a completely invisible affordance. Invalidated the first time someone
/// actually uses the switcher, so it never nags a second time.
struct ProviderSwitchTip: Tip {
    var title: Text {
        Text("Switch Search Source")
    }

    var message: Text? {
        Text("Long-press the + button to jump between Yandex, OpenWeb Ninja, and SerpApi.")
    }

    var image: Image? {
        Image(systemName: "hand.point.up.left.and.text")
    }
}

// MARK: - Views

final class ReverseImageSearchViewController: UIViewController {

    private let service = ReverseImageSearchService()
    private var cancellables = Set<AnyCancellable>()

    private let providerSwitchTip = ProviderSwitchTip()
    private var tipObservationTask: Task<Void, Never>?
    private weak var presentedTipController: UIViewController?

    private var selectedImage: UIImage? {
        didSet { updateHeaderImage() }
    }
    private var results: [ImageMatch] = []
    private var savedLink: String?
    private var currentSort: ResultSortOption = .relevance
    private var hasRecordedHistoryForCurrentResults = false

    /// New: lets results be reordered without re-searching. "Relevance" just means
    /// "whatever order the provider returned them in" — we don't compute our own score.
    private enum ResultSortOption: String, CaseIterable {
        case relevance = "Relevance (Default)"
        case largestImage = "Largest Image First"
        case domain = "Domain (A–Z)"

        func sort(_ matches: [ImageMatch]) -> [ImageMatch] {
            switch self {
            case .relevance:
                return matches
            case .largestImage:
                return matches.sorted { lhs, rhs in
                    let lhsArea = (lhs.imageWidth ?? 0) * (lhs.imageHeight ?? 0)
                    let rhsArea = (rhs.imageWidth ?? 0) * (rhs.imageHeight ?? 0)
                    return lhsArea > rhsArea
                }
            case .domain:
                return matches.sorted { $0.host.localizedCaseInsensitiveCompare($1.host) == .orderedAscending }
            }
        }
    }

    // MARK: Subviews

    private let apiKeyBanner = TapBannerView(
        icon: "key.fill",
        text: "Tap to add your API keys"
    )

    private let imageContainer: UIView = {
        let v = UIView()
        v.backgroundColor = .secondarySystemGroupedBackground
        v.layer.cornerRadius = 20
        v.layer.cornerCurve = .continuous
        v.layer.shadowColor = UIColor.black.cgColor
        v.layer.shadowOpacity = 0.06
        v.layer.shadowRadius = 10
        v.layer.shadowOffset = CGSize(width: 0, height: 4)
        return v
    }()
    private let dashedBorderLayer: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.strokeColor = UIColor.tertiaryLabel.cgColor
        layer.fillColor = UIColor.clear.cgColor
        layer.lineWidth = 1.5
        layer.lineDashPattern = [6, 5]
        return layer
    }()
    private let previewImageView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.layer.cornerRadius = 14
        iv.layer.cornerCurve = .continuous
        iv.clipsToBounds = true
        iv.backgroundColor = .tertiarySystemGroupedBackground
        iv.isUserInteractionEnabled = true
        return iv
    }()
    /// Small "tap to view full-screen" affordance in the corner of the preview, so the
    /// zoomable full-image viewer (which already existed for results) is discoverable
    /// for the person's own photo too, not just search matches.
    private let expandHintView: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"))
        iv.tintColor = .white
        iv.contentMode = .center
        iv.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        iv.layer.cornerRadius = 14
        iv.clipsToBounds = true
        return iv
    }()
    private let removeImageButton: UIButton = {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "xmark.circle.fill")
        config.baseForegroundColor = .white
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 22)
        let button = UIButton(configuration: config)
        button.tintColor = .systemRed
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.3
        button.layer.shadowRadius = 3
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        return button
    }()
    private let emptyStateView = ReverseImageSearchViewController.unavailableView(
        systemImage: "photo.on.rectangle.angled",
        title: "No Image",
        message: "Tap the + button to choose an image to reverse-search."
    )

    private let statusContainer: UIView = {
        let v = UIView()
        v.layer.cornerRadius = 14
        v.layer.cornerCurve = .continuous
        return v
    }()
    private let statusIconView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        return iv
    }()
    private let statusSpinner: UIActivityIndicatorView = {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.hidesWhenStopped = true
        return spinner
    }()
    private let statusLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .callout)
        label.numberOfLines = 0
        label.textAlignment = .natural
        return label
    }()

    private let tableView: UITableView = {
        let tv = UITableView(frame: .zero, style: .plain)
        tv.register(ResultCell.self, forCellReuseIdentifier: ResultCell.reuseID)
        tv.rowHeight = 104
        return tv
    }()
    private let noMatchesView = ReverseImageSearchViewController.unavailableView(
        systemImage: "magnifyingglass",
        title: "No Matches",
        message: nil
    )

    private let addButton: UIButton = {
        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .bold))
        config.baseForegroundColor = .white
        config.baseBackgroundColor = .systemBlue
        config.cornerStyle = .capsule
        let button = UIButton(configuration: config)
        button.layer.shadowColor = UIColor.systemBlue.cgColor
        button.layer.shadowOpacity = 0.5
        button.layer.shadowRadius = 8
        button.layer.shadowOffset = CGSize(width: 0, height: 3)
        return button
    }()

    /// Small colored badge pinned to the add button's corner showing which search source
    /// is active (Y / O / S). Long-pressing the button surfaces a menu to switch it.
    private let providerBadge: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 10, weight: .bold)
        label.textColor = .white
        label.textAlignment = .center
        label.layer.cornerRadius = 9
        label.clipsToBounds = true
        label.layer.borderWidth = 1.5
        label.layer.borderColor = UIColor.systemBackground.cgColor
        return label
    }()

    private var isBusy: Bool {
        switch service.state {
        case .uploading, .searching: return true
        default: return false
        }
    }

    /// Builds a native empty/unavailable-state view instead of a hand-rolled one — same
    /// visual language iOS uses system-wide, and it picks up Dynamic Type, dark mode, and
    /// accessibility behavior for free.
    fileprivate static func unavailableView(systemImage: String, title: String, message: String?) -> UIContentUnavailableView {
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: systemImage)
        config.text = title
        config.secondaryText = message
        return UIContentUnavailableView(configuration: config)
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Reverse Image Search"
        view.backgroundColor = .systemBackground

        Self.configureTipsOnce()
        buildLayout()
        wireActions()
        service.presentingViewController = self
        bindService()
        render(.idle)
        observeProviderSwitchTip()
    }

    /// TipKit expects `Tips.configure()` to run once for the process lifetime, ideally in
    /// the app's entry point. It's called here (guarded to run only once) so this view
    /// controller works standalone — move it to your `App.init()` if you'd rather configure
    /// it before any screen loads.
    private static var didConfigureTips = false
    private static func configureTipsOnce() {
        guard !didConfigureTips else { return }
        didConfigureTips = true
        try? Tips.configure([.displayFrequency(.immediate)])
    }

    private func observeProviderSwitchTip() {
        tipObservationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for await shouldDisplay in self.providerSwitchTip.shouldDisplayUpdates {
                if shouldDisplay, self.presentedTipController == nil {
                    let popover = TipUIPopoverViewController(self.providerSwitchTip, sourceItem: self.addButton)
                    self.present(popover, animated: true)
                    self.presentedTipController = popover
                } else if !shouldDisplay {
                    self.presentedTipController?.dismiss(animated: true)
                    self.presentedTipController = nil
                }
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        updateAPIKeyBanner()
        updateProviderSwitcher()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }

    // MARK: Layout

    private func buildLayout() {
        let overflowMenu = UIMenu(title: "", children: [
            UIAction(title: "Search History", image: UIImage(systemName: "clock.arrow.circlepath")) { [weak self] _ in
                self?.presentSearchHistory()
            },
            UIAction(title: "Sort Results", image: UIImage(systemName: "arrow.up.arrow.down")) { [weak self] _ in
                self?.presentSortOptions()
            },
            UIAction(title: "Search Settings", image: UIImage(systemName: "key")) { [weak self] _ in
                self?.presentAPIKeySheet()
            }
        ])
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: overflowMenu),
            UIBarButtonItem(image: UIImage(systemName: "photo.badge.plus"), style: .plain, target: self, action: #selector(presentImagePicker))
        ]

        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(self, action: #selector(pulledToRefresh), for: .valueChanged)
        tableView.refreshControl = refreshControl

        [apiKeyBanner, imageContainer, statusContainer, tableView, addButton, providerBadge].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }

        imageContainer.addSubview(previewImageView)
        imageContainer.addSubview(emptyStateView)
        previewImageView.addSubview(expandHintView)
        imageContainer.addSubview(removeImageButton)
        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        expandHintView.translatesAutoresizingMaskIntoConstraints = false
        removeImageButton.translatesAutoresizingMaskIntoConstraints = false
        imageContainer.layer.addSublayer(dashedBorderLayer)

        statusContainer.addSubview(statusIconView)
        statusContainer.addSubview(statusSpinner)
        statusContainer.addSubview(statusLabel)
        statusIconView.translatesAutoresizingMaskIntoConstraints = false
        statusSpinner.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        tableView.addSubview(noMatchesView)
        noMatchesView.translatesAutoresizingMaskIntoConstraints = false

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            apiKeyBanner.topAnchor.constraint(equalTo: guide.topAnchor),
            apiKeyBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            apiKeyBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            imageContainer.topAnchor.constraint(equalTo: apiKeyBanner.bottomAnchor, constant: 12),
            imageContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            imageContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            imageContainer.heightAnchor.constraint(equalToConstant: 220),

            previewImageView.topAnchor.constraint(equalTo: imageContainer.topAnchor, constant: 14),
            previewImageView.leadingAnchor.constraint(equalTo: imageContainer.leadingAnchor, constant: 14),
            previewImageView.trailingAnchor.constraint(equalTo: imageContainer.trailingAnchor, constant: -14),
            previewImageView.bottomAnchor.constraint(equalTo: imageContainer.bottomAnchor, constant: -14),

            expandHintView.bottomAnchor.constraint(equalTo: previewImageView.bottomAnchor, constant: -8),
            expandHintView.trailingAnchor.constraint(equalTo: previewImageView.trailingAnchor, constant: -8),
            expandHintView.widthAnchor.constraint(equalToConstant: 28),
            expandHintView.heightAnchor.constraint(equalToConstant: 28),

            removeImageButton.topAnchor.constraint(equalTo: previewImageView.topAnchor, constant: 6),
            removeImageButton.trailingAnchor.constraint(equalTo: previewImageView.trailingAnchor, constant: -6),

            emptyStateView.centerXAnchor.constraint(equalTo: imageContainer.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: imageContainer.centerYAnchor),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: imageContainer.leadingAnchor, constant: 16),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: imageContainer.trailingAnchor, constant: -16),

            statusContainer.topAnchor.constraint(equalTo: imageContainer.bottomAnchor, constant: 12),
            statusContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            statusContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            statusIconView.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor, constant: 14),
            statusIconView.centerYAnchor.constraint(equalTo: statusContainer.centerYAnchor),
            statusIconView.widthAnchor.constraint(equalToConstant: 24),
            statusIconView.heightAnchor.constraint(equalToConstant: 24),

            statusSpinner.centerXAnchor.constraint(equalTo: statusIconView.centerXAnchor),
            statusSpinner.centerYAnchor.constraint(equalTo: statusIconView.centerYAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: statusIconView.trailingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(equalTo: statusContainer.trailingAnchor, constant: -14),
            statusLabel.topAnchor.constraint(equalTo: statusContainer.topAnchor, constant: 12),
            statusLabel.bottomAnchor.constraint(equalTo: statusContainer.bottomAnchor, constant: -12),

            tableView.topAnchor.constraint(equalTo: statusContainer.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            noMatchesView.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            noMatchesView.topAnchor.constraint(equalTo: tableView.topAnchor, constant: 60),

            addButton.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            addButton.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -20),
            addButton.widthAnchor.constraint(equalToConstant: 52),
            addButton.heightAnchor.constraint(equalToConstant: 52),

            providerBadge.widthAnchor.constraint(equalToConstant: 18),
            providerBadge.heightAnchor.constraint(equalToConstant: 18),
            providerBadge.centerXAnchor.constraint(equalTo: addButton.trailingAnchor, constant: -3),
            providerBadge.centerYAnchor.constraint(equalTo: addButton.topAnchor, constant: 3)
        ])

        tableView.dataSource = self
        tableView.delegate = self
        tableView.backgroundColor = .systemGroupedBackground
        tableView.separatorStyle = .none

        apiKeyBanner.isHidden = true
        statusContainer.isHidden = true
        noMatchesView.isHidden = true
        updateHeaderImage()
        updateProviderSwitcher()

        let previewTap = UITapGestureRecognizer(target: self, action: #selector(previewTapped))
        previewImageView.addGestureRecognizer(previewTap)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dashedBorderLayer.frame = imageContainer.bounds
        dashedBorderLayer.path = UIBezierPath(roundedRect: imageContainer.bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 20).cgPath
    }

    private func wireActions() {
        apiKeyBanner.onTap = { [weak self] in self?.presentAPIKeySheet() }
        removeImageButton.addTarget(self, action: #selector(clearImage), for: .touchUpInside)
        addButton.addTarget(self, action: #selector(presentImagePicker), for: .touchUpInside)
        addButton.addTarget(self, action: #selector(addButtonTouchDown), for: .touchDown)
        addButton.addTarget(self, action: #selector(addButtonTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }

    private func bindService() {
        service.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in self?.render(state) }
            .store(in: &cancellables)
    }

    // MARK: State rendering

    private func render(_ state: SearchState) {
        addButton.isEnabled = !isBusy
        addButton.alpha = isBusy ? 0.5 : 1
        navigationItem.rightBarButtonItems?.last?.isEnabled = !isBusy // photo.badge.plus item

        switch state {
        case .idle:
            statusContainer.isHidden = true
            statusSpinner.stopAnimating()
            setResults([])

        case .uploading:
            showStatus("Uploading image…", icon: "icloud.and.arrow.up", spinning: true, isError: false)

        case .searching:
            showStatus("Searching…", icon: "sparkle.magnifyingglass", spinning: true, isError: false)

        case .results(let matches):
            statusContainer.isHidden = true
            statusSpinner.stopAnimating()
            setResults(matches)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            recordHistoryIfNeeded(matches)

        case .error(let message):
            showStatus(message, icon: "exclamationmark.triangle.fill", spinning: false, isError: true)
            setResults([])
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private func showStatus(_ text: String, icon: String, spinning: Bool, isError: Bool) {
        statusContainer.isHidden = false
        statusContainer.backgroundColor = isError ? UIColor.systemRed.withAlphaComponent(0.1) : UIColor.systemBlue.withAlphaComponent(0.08)
        statusLabel.text = text
        statusLabel.textColor = isError ? .systemRed : .label
        statusIconView.tintColor = isError ? .systemRed : .systemBlue
        statusIconView.image = UIImage(systemName: icon)

        if spinning {
            statusSpinner.startAnimating()
            statusIconView.isHidden = true
        } else {
            statusSpinner.stopAnimating()
            statusIconView.isHidden = false
        }
    }

    private func setResults(_ matches: [ImageMatch]) {
        results = currentSort.sort(matches)
        UIView.transition(with: tableView, duration: 0.25, options: .transitionCrossDissolve) {
            self.tableView.reloadData()
        }
        noMatchesView.isHidden = !(matches.isEmpty && isResultsStateActive)
        tableView.refreshControl?.endRefreshing()
    }

    /// Saves a history entry the first time a given result set finishes loading — guarded
    /// so restoring an old entry (which re-enters `.results`) doesn't create a duplicate,
    /// and so re-sorting the same results doesn't either.
    private func recordHistoryIfNeeded(_ matches: [ImageMatch]) {
        guard !hasRecordedHistoryForCurrentResults, let image = selectedImage, !matches.isEmpty else { return }
        hasRecordedHistoryForCurrentResults = true
        SearchHistoryStore.shared.record(image: image, provider: ReverseImageSearchConfig.provider, matches: matches)
    }

    func presentSortOptions() {
        let sheet = UIAlertController(title: "Sort Results", message: nil, preferredStyle: .actionSheet)
        for option in ResultSortOption.allCases {
            let isCurrent = option == currentSort
            sheet.addAction(UIAlertAction(title: isCurrent ? "✓ \(option.rawValue)" : option.rawValue, style: .default) { [weak self] _ in
                self?.applySort(option)
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.barButtonItem = navigationItem.rightBarButtonItems?.first
        }
        present(sheet, animated: true)
    }

    private func applySort(_ option: ResultSortOption) {
        guard option != currentSort else { return }
        currentSort = option
        UISelectionFeedbackGenerator().selectionChanged()
        setResults(results)
    }

    func presentSearchHistory() {
        let historyVC = SearchHistoryViewController()
        historyVC.onSelect = { [weak self] entry in
            self?.restoreHistory(entry)
        }
        present(UINavigationController(rootViewController: historyVC), animated: true)
    }

    /// Restoring is instant — no re-upload, no re-search — since the entry already has
    /// its matches. This intentionally bypasses `service.search`, so it feeds the results
    /// straight through the same rendering pipeline via `service.state`.
    private func restoreHistory(_ entry: SearchHistoryEntry) {
        service.cancel()
        selectedImage = entry.thumbnail
        hasRecordedHistoryForCurrentResults = true // already in history — don't re-record
        service.showResults(entry.matches)
    }

    @objc private func pulledToRefresh() {
        guard let image = selectedImage, !isBusy else {
            tableView.refreshControl?.endRefreshing()
            return
        }
        hasRecordedHistoryForCurrentResults = false
        service.search(image: image)
    }

    private var isResultsStateActive: Bool {
        if case .results = service.state { return true }
        return false
    }

    private func updateHeaderImage() {
        previewImageView.isHidden = selectedImage == nil
        removeImageButton.isHidden = selectedImage == nil
        expandHintView.isHidden = selectedImage == nil
        emptyStateView.isHidden = selectedImage != nil
        dashedBorderLayer.isHidden = selectedImage != nil
        previewImageView.image = selectedImage
    }

    /// New: tapping the person's own photo opens the same zoomable viewer used for
    /// result thumbnails, instead of being a dead tap target.
    @objc private func previewTapped() {
        guard let image = selectedImage else { return }
        let viewer = FullImageViewController(image: image, sourceURL: nil) { [weak self] img in
            self?.saveImage(img)
        }
        present(UINavigationController(rootViewController: viewer), animated: true)
    }

    private func updateAPIKeyBanner() {
        let provider = ReverseImageSearchConfig.provider
        let hostingReady = provider.requiresAPIKey ? ReverseImageSearchConfig.hasImgbbKey : true
        apiKeyBanner.isHidden = hostingReady && ReverseImageSearchConfig.hasSelectedProviderKey
    }

    // MARK: Provider switcher (long-press the + button)

    private func updateProviderSwitcher() {
        let current = ReverseImageSearchConfig.provider

        let actions = ReverseSearchProvider.allCases.map { provider in
            UIAction(
                title: provider.displayName,
                image: UIImage(systemName: Self.iconName(for: provider)),
                state: provider == current ? .on : .off
            ) { [weak self] _ in
                self?.switchProvider(to: provider)
            }
        }
        addButton.menu = UIMenu(title: "Search Source", options: [.displayInline], children: actions)
        addButton.showsMenuAsPrimaryAction = false // tap still picks a photo; long-press shows this menu

        UIView.transition(with: providerBadge, duration: 0.2, options: .transitionCrossDissolve) {
            self.providerBadge.text = Self.badgeLetter(for: current)
            self.providerBadge.backgroundColor = Self.badgeColor(for: current)
        }
    }

    private func popBadge() {
        UIView.animate(withDuration: 0.15, animations: {
            self.providerBadge.transform = CGAffineTransform(scaleX: 1.35, y: 1.35)
        }) { _ in
            UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.45, initialSpringVelocity: 0.8, options: []) {
                self.providerBadge.transform = .identity
            }
        }
    }

    private func switchProvider(to provider: ReverseSearchProvider) {
        guard provider != ReverseImageSearchConfig.provider else { return }
        ReverseImageSearchConfig.provider = provider
        updateProviderSwitcher()
        popBadge()
        updateAPIKeyBanner()
        UISelectionFeedbackGenerator().selectionChanged()
        providerSwitchTip.invalidate(reason: .actionPerformed)

        // Quick-switching mid-flow is the whole point of putting this on the + button,
        // so if there's already an image loaded, re-run the search against the new source.
        if let image = selectedImage {
            hasRecordedHistoryForCurrentResults = false
            service.search(image: image)
        }
    }

    private static func iconName(for provider: ReverseSearchProvider) -> String {
        switch provider {
        case .yandex: return "bolt.fill"
        case .openWebNinja: return "network"
        case .serpApi: return "magnifyingglass"
        }
    }

    private static func badgeLetter(for provider: ReverseSearchProvider) -> String {
        switch provider {
        case .yandex: return "Y"
        case .openWebNinja: return "O"
        case .serpApi: return "S"
        }
    }

    private static func badgeColor(for provider: ReverseSearchProvider) -> UIColor {
        switch provider {
        case .yandex: return .systemYellow
        case .openWebNinja: return .systemTeal
        case .serpApi: return .systemPurple
        }
    }

    // MARK: Actions

    @objc func presentImagePicker() {
            addButton.imageView?.addSymbolEffect(.bounce, options: .nonRepeating)

        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    @objc func presentAPIKeySheet() {
        let sheet = APIKeyEntryViewController()
        sheet.onDismiss = { [weak self] in self?.updateAPIKeyBanner() }
        present(UINavigationController(rootViewController: sheet), animated: true)
    }

    @objc private func clearImage() {
        selectedImage = nil
        service.cancel()
    }

    @objc private func addButtonTouchDown() {
        UIView.animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
            self.addButton.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        }
    }

    @objc private func addButtonTouchUp() {
        UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.5, initialSpringVelocity: 0.6, options: [.allowUserInteraction]) {
            self.addButton.transform = .identity
        }
    }

    deinit {
        tipObservationTask?.cancel()
    }

    private func saveImage(_ image: UIImage, match: ImageMatch? = nil) {
        ImageSaver().save(image) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    let alert = UIAlertController(title: "Save Error", message: error.localizedDescription, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .cancel))
                    self.present(alert, animated: true)
                } else {
                    InboxStore.shared.addSavedReverseImage(
                        image,
                        title: match?.displayTitle ?? "Saved Image",
                        subtitle: match?.host ?? "Reverse Image Search"
                    )
                }
            }
        }
    }
}

// MARK: - PHPickerViewControllerDelegate

extension ReverseImageSearchViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else { return }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let self, let image = object as? UIImage else { return }
            DispatchQueue.main.async {
                self.selectedImage = image
                self.hasRecordedHistoryForCurrentResults = false
                self.service.search(image: image)
            }
        }
    }
}

// MARK: - UITableViewDataSource / Delegate

extension ReverseImageSearchViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        results.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ResultCell.reuseID, for: indexPath) as! ResultCell
        let result = results[indexPath.row]
        cell.configure(with: result, isSaved: result.link == savedLink)
        cell.onSave = { [weak self] image, completion in
            guard let self else { completion(); return }
            Task {
                let best = await FullResolutionImageFetcher.fetch(for: result, fallback: image)
                self.saveImage(best, match: result)
                self.savedLink = result.link
                completion()
            }
        }
        cell.onTapThumbnail = { [weak self] image in
            guard let self else { return }
            let viewer = FullImageViewController(image: image, match: result, sourceURL: result.sourceURL) { [weak self] img in
                self?.saveImage(img, match: result)
            }
            self.present(UINavigationController(rootViewController: viewer), animated: true)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.row < results.count else { return nil }
        let result = results[indexPath.row]

        let share = UIContextualAction(style: .normal, title: "Share") { [weak self] _, _, completion in
            guard let self, let url = result.sourceURL else { completion(false); return }
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            self.present(activity, animated: true)
            completion(true)
        }
        share.backgroundColor = .systemBlue
        share.image = UIImage(systemName: "square.and.arrow.up")

        let copy = UIContextualAction(style: .normal, title: "Copy Link") { _, _, completion in
            UIPasteboard.general.string = result.link
            completion(true)
        }
        copy.backgroundColor = .systemGray
        copy.image = UIImage(systemName: "doc.on.doc")

        return UISwipeActionsConfiguration(actions: [share, copy])
    }
}

// MARK: - Result Cell

final class ResultCell: UITableViewCell {
    static let reuseID = "ResultCell"

    /// Called when the user taps Save. The completion should be invoked once the caller has
    /// finished (fetching the full-resolution image and kicking off the actual save) so the
    /// cell can stop its spinner and flip to the "saved" state.
    var onSave: ((UIImage, @escaping () -> Void) -> Void)?
    var onTapThumbnail: ((UIImage) -> Void)?

    private let loader = ImageLoader()
    private var cancellables = Set<AnyCancellable>()

    /// Card wrapper so rows read as distinct, tappable tiles with breathing room between
    /// them, instead of a flat plain-style list with hairline separators.
    private let cardView: UIView = {
        let v = UIView()
        v.backgroundColor = .secondarySystemGroupedBackground
        v.layer.cornerRadius = 16
        v.layer.cornerCurve = .continuous
        v.layer.shadowColor = UIColor.black.cgColor
        v.layer.shadowOpacity = 0.05
        v.layer.shadowRadius = 6
        v.layer.shadowOffset = CGSize(width: 0, height: 2)
        return v
    }()
    private let thumbnailView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFill
        iv.clipsToBounds = true
        iv.layer.cornerRadius = 10
        iv.backgroundColor = .tertiarySystemGroupedBackground
        iv.isUserInteractionEnabled = true
        return iv
    }()
    private let placeholderIcon: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "photo"))
        iv.tintColor = .secondaryLabel
        iv.contentMode = .scaleAspectFit
        return iv
    }()
    private let spinner = UIActivityIndicatorView(style: .medium)

    private let hostLabel: UILabel = {
        let l = UILabel()
        l.font = .preferredFont(forTextStyle: .headline)
        l.numberOfLines = 1
        return l
    }()
    private let titleLabel: UILabel = {
        let l = UILabel()
        l.font = .preferredFont(forTextStyle: .subheadline)
        l.textColor = .secondaryLabel
        l.numberOfLines = 1
        return l
    }()
    private let sizeLabel: UILabel = {
        let l = UILabel()
        l.font = .preferredFont(forTextStyle: .caption2)
        l.textColor = .secondaryLabel
        return l
    }()
    private let saveButton: UIButton = {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: "square.and.arrow.down"), for: .normal)
        b.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 20), forImageIn: .normal)
        return b
    }()
    private let saveSpinner: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .medium)
        s.hidesWhenStopped = true
        return s
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        buildLayout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildLayout() {
        selectionStyle = .none
        backgroundColor = .clear

        let textStack = UIStackView(arrangedSubviews: [hostLabel, titleLabel, sizeLabel])
        textStack.axis = .vertical
        textStack.spacing = 4

        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        [thumbnailView, placeholderIcon, spinner, textStack, saveButton, saveSpinner].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            cardView.addSubview($0)
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(thumbnailTapped))
        thumbnailView.addGestureRecognizer(tap)

        saveButton.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            thumbnailView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
            thumbnailView.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            thumbnailView.widthAnchor.constraint(equalToConstant: 76),
            thumbnailView.heightAnchor.constraint(equalToConstant: 76),

            placeholderIcon.centerXAnchor.constraint(equalTo: thumbnailView.centerXAnchor),
            placeholderIcon.centerYAnchor.constraint(equalTo: thumbnailView.centerYAnchor),
            placeholderIcon.widthAnchor.constraint(equalToConstant: 28),
            placeholderIcon.heightAnchor.constraint(equalToConstant: 28),

            spinner.centerXAnchor.constraint(equalTo: thumbnailView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: thumbnailView.centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: thumbnailView.trailingAnchor, constant: 12),
            textStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: saveButton.leadingAnchor, constant: -8),

            saveButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12),
            saveButton.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            saveButton.widthAnchor.constraint(equalToConstant: 32),

            saveSpinner.centerXAnchor.constraint(equalTo: saveButton.centerXAnchor),
            saveSpinner.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor)
        ])
    }

    func configure(with result: ImageMatch, isSaved: Bool) {
        hostLabel.text = result.host
        titleLabel.text = result.displayTitle
        sizeLabel.text = result.imageSizeLabel
        setSaved(isSaved)

        thumbnailView.image = nil
        placeholderIcon.isHidden = false
        spinner.startAnimating()

        loader.$image
            .receive(on: DispatchQueue.main)
            .sink { [weak self] image in
                guard let self else { return }
                self.thumbnailView.image = image
                self.placeholderIcon.isHidden = image != nil
                self.saveButton.isEnabled = image != nil
            }
            .store(in: &cancellables)

        loader.$isLoading
            .receive(on: DispatchQueue.main)
            .sink { [weak self] loading in
                if loading { self?.spinner.startAnimating() } else { self?.spinner.stopAnimating() }
            }
            .store(in: &cancellables)

        if let url = result.thumbnailURL {
            loader.load(from: url)
        }
    }

    private func setSaved(_ saved: Bool) {
        saveButton.tintColor = saved ? .systemGreen : .systemBlue
        saveButton.setImage(UIImage(systemName: saved ? "checkmark.circle.fill" : "square.and.arrow.down"), for: .normal)
    }

    private func setSaving(_ saving: Bool) {
        saveButton.isEnabled = !saving
        if saving {
            saveButton.setImage(nil, for: .normal)
            saveSpinner.startAnimating()
        } else {
            saveSpinner.stopAnimating()
            saveButton.setImage(UIImage(systemName: "square.and.arrow.down"), for: .normal)
        }
    }

    @objc private func saveTapped() {
        guard let image = thumbnailView.image else { return }
        setSaving(true)
        onSave?(image) { [weak self] in
            guard let self else { return }
            self.setSaving(false)
            self.setSaved(true)
        }
    }

    @objc private func thumbnailTapped() {
        guard let image = thumbnailView.image else { return }
        onTapThumbnail?(image)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancellables.removeAll()
        loader.cancel()
        onSave = nil
        onTapThumbnail = nil
        setSaving(false)
        setSaved(false)
    }
}

// MARK: - API Key Entry

final class APIKeyEntryViewController: UITableViewController {

    var onDismiss: (() -> Void)?

    private let imgbbField = UITextField()
    private let openWebNinjaField = UITextField()
    private let serpApiField = UITextField()
    private let providerControl = UISegmentedControl(items: ReverseSearchProvider.allCases.map(\.displayName))

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Search Settings"
        tableView = UITableView(frame: .zero, style: .insetGrouped)

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Cancel", style: .plain, target: self, action: #selector(cancelTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Save", style: .done, target: self, action: #selector(saveTapped))

        [imgbbField, openWebNinjaField, serpApiField].forEach { field in
            field.isSecureTextEntry = true
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.placeholder = "API Key"
            field.clearButtonMode = .never // the visibility toggle lives in rightView instead

            let toggle = UIButton(type: .system)
            toggle.setImage(UIImage(systemName: "eye"), for: .normal)
            toggle.tintColor = .secondaryLabel
            toggle.frame = CGRect(x: 0, y: 0, width: 28, height: 28)
            toggle.addAction(UIAction { [weak field, weak toggle] _ in
                guard let field, let toggle else { return }
                field.isSecureTextEntry.toggle()
                let symbol = field.isSecureTextEntry ? "eye" : "eye.slash"
                toggle.setImage(UIImage(systemName: symbol), for: .normal)
            }, for: .touchUpInside)
            field.rightView = toggle
            field.rightViewMode = .always
        }
        imgbbField.text = ReverseImageSearchConfig.imgbbAPIKey
        openWebNinjaField.text = ReverseImageSearchConfig.openWebNinjaAPIKey
        serpApiField.text = ReverseImageSearchConfig.serpApiAPIKey

        if let index = ReverseSearchProvider.allCases.firstIndex(of: ReverseImageSearchConfig.provider) {
            providerControl.selectedSegmentIndex = index
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 4 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return "ImgBB API Key"
        case 1: return "Search Source"
        case 2: return "OpenWeb Ninja API Key"
        case 3: return "SerpApi API Key"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 0: return "Free account at api.imgbb.com → About → API. Stored locally on this device only."
        case 1: return "Choose which service performs the reverse image search. Yandex needs no API key and has no request quota, but relies on Yandex's public web endpoint rather than a documented API, so it can occasionally break without notice."
        case 2: return "Get a free key at openwebninja.com → Reverse Image Search API → Try for Free. Stored locally on this device only."
        case 3: return "Free tier at serpapi.com (100 searches/month). Uses the google_lens engine. Stored locally on this device only."
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none

        let field: UIView
        switch indexPath.section {
        case 0: field = imgbbField
        case 1: field = providerControl
        case 2: field = openWebNinjaField
        default: field = serpApiField
        }

        field.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        cell.contentView.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
            field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8)
        ])
        return cell
    }

    @objc private func cancelTapped() {
        dismiss(animated: true)
    }

    @objc private func saveTapped() {
        ReverseImageSearchConfig.imgbbAPIKey = (imgbbField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ReverseImageSearchConfig.openWebNinjaAPIKey = (openWebNinjaField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ReverseImageSearchConfig.serpApiAPIKey = (serpApiField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ReverseImageSearchConfig.provider = ReverseSearchProvider.allCases[providerControl.selectedSegmentIndex]
        dismiss(animated: true) { [weak self] in self?.onDismiss?() }
    }
}

// MARK: - Full Image Viewer

final class FullImageViewController: UIViewController {

    private var image: UIImage
    private let match: ImageMatch?
    private let sourceURL: URL?
    private let onSave: (UIImage) -> Void
    private var didSave = false

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let upgradeSpinner: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .medium)
        s.hidesWhenStopped = true
        s.color = .white
        return s
    }()
    private var imageAspectConstraint: NSLayoutConstraint?

    init(image: UIImage, match: ImageMatch? = nil, sourceURL: URL?, onSave: @escaping (UIImage) -> Void) {
        self.image = image
        self.match = match
        self.sourceURL = sourceURL
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Preview"
        view.backgroundColor = .systemBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Done", style: .plain, target: self, action: #selector(doneTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.down"), style: .plain, target: self, action: #selector(saveTapped))

        if let sourceURL {
            let toolbar = UIToolbar()
            toolbar.translatesAutoresizingMaskIntoConstraints = false
            let openItem = UIBarButtonItem(title: "Open Source", image: UIImage(systemName: "safari"), primaryAction: UIAction { [weak self] _ in self?.openSource() })
            toolbar.items = [.flexibleSpace(), openItem, .flexibleSpace()]
            view.addSubview(toolbar)
            NSLayoutConstraint.activate([
                toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                toolbar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
            ])
            self.sourceURLToolbar = toolbar
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        view.addSubview(scrollView)

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        scrollView.addSubview(imageView)

        let aspectConstraint = imageView.heightAnchor.constraint(equalTo: scrollView.widthAnchor, multiplier: image.size.height / max(image.size.width, 1))
        imageAspectConstraint = aspectConstraint

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: sourceURLToolbar?.topAnchor ?? view.safeAreaLayoutGuide.bottomAnchor),

            imageView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
            aspectConstraint
        ])

        upgradeSpinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(upgradeSpinner)
        NSLayoutConstraint.activate([
            upgradeSpinner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            upgradeSpinner.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        ])

        fetchFullResolutionIfNeeded()
    }

    private var sourceURLToolbar: UIToolbar?

    /// The thumbnail shown at first is a provider-hosted proxy image; this quietly swaps in
    /// the real image from the source page once it's downloaded, so what the user ends up
    /// viewing (and saving, if they tap Save after this finishes) is full quality.
    private func fetchFullResolutionIfNeeded() {
        guard let match else { return }
        upgradeSpinner.startAnimating()
        Task { [weak self] in
            guard let self else { return }
            let best = await FullResolutionImageFetcher.fetch(for: match, fallback: self.image)
            await MainActor.run {
                self.upgradeSpinner.stopAnimating()
                guard best !== self.image else { return }
                self.image = best
                self.imageView.image = best
                self.imageAspectConstraint?.isActive = false
                let newAspect = self.imageView.heightAnchor.constraint(equalTo: self.scrollView.widthAnchor, multiplier: best.size.height / max(best.size.width, 1))
                newAspect.isActive = true
                self.imageAspectConstraint = newAspect
                UIView.animate(withDuration: 0.2) { self.view.layoutIfNeeded() }
            }
        }
    }

    @objc private func doneTapped() {
        dismiss(animated: true)
    }

    @objc private func saveTapped() {
        guard !didSave else { return }
        onSave(image)
        didSave = true
        navigationItem.rightBarButtonItem?.image = UIImage(systemName: "checkmark")
    }

    @objc private func openSource() {
        guard let sourceURL else { return }
        UIApplication.shared.open(sourceURL)
    }
}

extension FullImageViewController: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
}

// MARK: - Small reusable UI pieces

private final class TapBannerView: UIView {
    var onTap: (() -> Void)?

    init(icon: String, text: String) {
        super.init(frame: .zero)
        backgroundColor = UIColor.systemOrange.withAlphaComponent(0.12)

        let iconView = UIImageView(image: UIImage(systemName: icon))
        iconView.tintColor = .systemOrange
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .systemOrange
        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.tintColor = .systemOrange
        chevron.setContentHuggingPriority(.required, for: .horizontal)

        let stack = UIStackView(arrangedSubviews: [iconView, label, UIView(), chevron])
        stack.spacing = 8
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isUserInteractionEnabled = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tapped() { onTap?() }
}
