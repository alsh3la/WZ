//
//  ReverseImageSearchYandex.swift
//  RS Infinity
//

import Foundation
import UIKit
import WebKit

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

        let b64 = jpeg.base64EncodedString()
        print("[YandexBrowserSearchDriver] uploading \(jpeg.count) bytes, image \(image.size)")
        if let resultURL = await directUpload(webView, base64: b64) {
            try await load(webView, url: resultURL)
            try checkUserCancelled()
        } else {
            // Fallback: drive the page's own upload UI.
            let dispatched = try await runUploadScript(webView, base64: b64)
            guard dispatched else { throw DriverError.noFileInput }
        }

        try await waitForResults(webView)
        await waitForResultImages(webView)
        let siteMatches = try await extractResults(webView)
        let upgradedSiteMatches = await upgradeResultsWithDetailView(webView, results: siteMatches)
        let similarMatches = await extractSimilarImages(webView)
        return upgradedSiteMatches + similarMatches
    }

    /// Uploads the JPEG from inside the page (same origin, same cookies), bypassing the Smart Camera UI.
    /// Tries Yandex's own image-download endpoint first (raw bytes), then the older multipart one.
    /// Returns the results-page URL, or nil if neither response is understood.
    private func directUpload(_ webView: WKWebView, base64: String) async -> URL? {
        let prelude = """
        const bin = atob(b64);
        const bytes = new Uint8Array(bin.length);
        for (let i = 0; i < bin.length; i++) { bytes[i] = bin.charCodeAt(i); }
        """
        let raw = prelude + """
        const r = await fetch('/images-apphost/image-download?cbird=111&images_avatars_size=preview&images_avatars_namespace=images-cbir',
                              { method: 'POST', body: bytes, headers: { 'Content-Type': 'image/jpeg' }, credentials: 'include' });
        return r.status + ' ' + await r.text();
        """
        let multipart = prelude + """
        const fd = new FormData();
        fd.append('upfile', new Blob([bytes], { type: 'image/jpeg' }), 'blob');
        const req = encodeURIComponent(JSON.stringify({ blocks: [{ block: 'cbir-uploader__get-cbir-id', params: {}, version: 2 }] }));
        const r = await fetch('/images/search?rpt=imageview&format=json&request=' + req,
                              { method: 'POST', body: fd, credentials: 'include' });
        return r.status + ' ' + await r.text();
        """

        for (name, script) in [("image-download", raw), ("multipart", multipart)] {
            guard let text = try? await webView.callAsyncJavaScript(
                script, arguments: ["b64": base64], in: nil, contentWorld: .page
            ) as? String else {
                print("[YandexBrowserSearchDriver] \(name): fetch failed")
                continue
            }
            print("[YandexBrowserSearchDriver] \(name) response: \(text.prefix(600))")
            if let url = resultsURL(fromUploadResponse: text) {
                print("[YandexBrowserSearchDriver] \(name) -> \(url.absoluteString)")
                return url
            }
        }
        return nil
    }

    private func resultsURL(fromUploadResponse text: String) -> URL? {
        func match(_ pattern: String) -> String? {
            guard let r = text.range(of: pattern, options: .regularExpression) else { return nil }
            let hit = String(text[r])
            guard let colon = hit.firstIndex(of: ":") else { return nil }
            return hit[hit.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
        }
        var imageURL: String?
        var cbirID: String?

        if let shard = match(#""image_shard"\s*:\s*"?\d+"?"#), let id = match(#""image_id"\s*:\s*"[^"]+""#) {
            cbirID = "\(shard)/\(id)"
            imageURL = "https://avatars.mds.yandex.net/get-images-cbir/\(shard)/\(id)/orig"
        } else if let data = text.drop(while: { $0 != "{" }).data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let params = (obj["blocks"] as? [[String: Any]])?.first?["params"] as? [String: Any] {
            imageURL = params["url"] as? String
            cbirID = (params["cbirId"] ?? params["cbir_id"]) as? String
        }
        guard var u = imageURL, !u.isEmpty else { return nil }
        if u.hasPrefix("//") { u = "https:" + u }

        var comps = URLComponents(string: "https://yandex.com/images/touch/search")!
        var items = [URLQueryItem(name: "rpt", value: "imageview"),
                     URLQueryItem(name: "url", value: u),
                     URLQueryItem(name: "cbir_page", value: "sites")]
        if let cbirID { items.append(URLQueryItem(name: "cbir_id", value: cbirID)) }
        comps.queryItems = items
        return comps.url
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
        // Yandex's "cbir" button opens Smart Camera (live camera) when getUserMedia works, and
        // the upload then analyses the camera feed instead of our file. Rejecting camera access
        // makes the page fall back to its plain file-upload path.
        let blockCamera = WKUserScript(source: """
        (function() {
            var deny = function() {
                return Promise.reject(new DOMException('Permission denied', 'NotAllowedError'));
            };
            try {
                if (navigator.mediaDevices) { navigator.mediaDevices.getUserMedia = deny; }
                navigator.getUserMedia = function(c, ok, fail) { if (fail) { fail(new Error('denied')); } };
                navigator.webkitGetUserMedia = navigator.getUserMedia;
            } catch (e) {}
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(blockCamera)
        let newWebView = WKWebView(frame: .zero, configuration: config)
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
        let hasInput = (try? await webView.evaluateJavaScript(
            "document.querySelectorAll('\(Selectors.fileInput)').length > 0;")) as? Bool ?? false
        if !hasInput { _ = try? await webView.evaluateJavaScript(Self.triggerUploadUIScript) }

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
            const inputs = Array.from(document.querySelectorAll('\(Selectors.fileInput)'));
            const input = inputs.reverse().find(function(i) { return /image/i.test(i.accept || ''); }) || inputs[0];
            if (!input) { return false; }
            const blob = b64toBlob("\(base64)", "image/jpeg");
            const file = new File([blob], "search.jpg", { type: "image/jpeg" });
            const dt = new DataTransfer();
            dt.items.add(file);
            input.files = dt.files;
            input.dispatchEvent(new Event('input', { bubbles: true }));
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


    /// Result anchors appear in the DOM before their lazy-loaded thumbnails do. On the first
    /// search of a session nothing is cached, so extracting right when anchors appear read
    /// placeholder/empty `src`s and returned tiles with no image. This scrolls the tiles into
    /// view (triggering lazy loading) and polls until a few have really decoded. Best-effort:
    /// never throws, just stops waiting after `timeout`.
    private func waitForResultImages(_ webView: WKWebView, timeout: TimeInterval = 10) async {
        let script = Self.resultAnchorsHelper + """
        (function() {
            var anchors = __findResultAnchors();
            anchors.forEach(function(a) { try { a.scrollIntoView({ block: 'center' }); } catch (e) {} });
            var loaded = anchors.filter(function(a) {
                var img = a.querySelector('img');
                if (!img) { return false; }
                var src = img.currentSrc || img.getAttribute('src') || '';
                return img.complete && img.naturalWidth > 1 && src.indexOf('data:') !== 0;
            }).length;
            return loaded >= Math.min(3, anchors.length);
        })();
        """
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if userCancelled { return }
            let ready = (try? await webView.evaluateJavaScript(script)) as? Bool ?? false
            if ready { break }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        _ = try? await webView.evaluateJavaScript("window.scrollTo(0, 0);")
        try? await Task.sleep(nanoseconds: 300_000_000)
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

                candidates.push(img.currentSrc);
                candidates.push(img.getAttribute('src'));
                return candidates.find(function(c) { return c && c.indexOf('data:') !== 0; }) || null;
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
                image: (site.image?.hasPrefix("data:") == true) ? nil : site.image,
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

        candidates.push(img.currentSrc);
                candidates.push(img.getAttribute('src'));
        return candidates.find(function(c) { return c && c.indexOf('data:') !== 0; }) || null;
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
