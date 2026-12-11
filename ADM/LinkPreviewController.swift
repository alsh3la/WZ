//
//  LinkPreviewController.swift
//  Grim
//
//  Safari-style page preview shown when you touch and hold a link.
//  A small, throwaway WKWebView loads the link inside the context-menu
//  preview. It uses the same cookies as the tab it came from (the
//  private-tab store when the tab is private), the same ad blocker and
//  desktop/JavaScript settings, but never plays media, opens pop-ups or
//  starts downloads. Tapping the preview opens the link in the current tab.
//

import UIKit
import WebKit

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let d = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: d, size: pointSize)
    }
}

final class LinkPreviewController: UIViewController, WKNavigationDelegate {
    let url: URL
    private let incognito: Bool
    private let dataStore: WKWebsiteDataStore?
    private(set) var webView: WKWebView!
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let progress = UIProgressView(progressViewStyle: .bar)
    private var progressObserver: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?
    /// Header above the page: lock + host, then the page title once it loads.
    private let header = UIView()
    private let hostLabel = UILabel()
    private let titleLabel = UILabel()
    private static let headerHeight: CGFloat = 44

    /// - Parameter dataStore: the private-tab store when previewing from a private tab, else nil (default store).
    init(url: URL, incognito: Bool, dataStore: WKWebsiteDataStore?) {
        self.url = url
        self.incognito = incognito
        self.dataStore = dataStore
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all   // a preview must stay silent
        if incognito, let dataStore { config.websiteDataStore = dataStore }

        let wv = WKWebView(frame: view.bounds, configuration: config)
        wv.navigationDelegate = self
        wv.translatesAutoresizingMaskIntoConstraints = false
        wv.allowsLinkPreview = false
        wv.scrollView.isScrollEnabled = false
        WebView.syncSystemTheme(wv)
        view.backgroundColor = wv.underPageBackgroundColor
        view.addSubview(wv)
        webView = wv
        buildHeader()
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: header.bottomAnchor),
            wv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            wv.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.trackTintColor = .clear
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        view.addSubview(progress)
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            progress.topAnchor.constraint(equalTo: header.bottomAnchor),
            progress.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: wv.centerYAnchor),
        ])
        spinner.startAnimating()
        progressObserver = wv.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            let p = Float(wv.estimatedProgress)
            DispatchQueue.main.async {
                guard let self else { return }
                self.progress.setProgress(p, animated: true)
                self.progress.isHidden = p >= 1
            }
        }

        // Same size as the screen's width, roughly Safari's preview proportions.
        let screen = view.window?.windowScene?.screen.bounds.size
            ?? UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.size }.first
            ?? CGSize(width: 390, height: 844)
        preferredContentSize = CGSize(width: screen.width, height: (screen.height * 0.62).rounded())

        let target = url
        loadTask = Task { @MainActor [weak self] in
            await AdBlocker.apply(to: config.userContentController,
                                  enabled: BrowserSettingsStore.shared.adBlockEnabled)
            guard let self, !Task.isCancelled else { return }
            self.webView.load(URLRequest(url: target))
        }
    }

    private func buildHeader() {
        header.translatesAutoresizingMaskIntoConstraints = false
        header.backgroundColor = UIColor(white: 0.08, alpha: 1)
        let secure = url.scheme?.lowercased() == "https"
        let icon = UIImageView(image: UIImage(systemName: secure ? "lock.fill" : "exclamationmark.triangle.fill"))
        icon.tintColor = secure ? .secondaryLabel : .systemOrange
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        icon.setContentHuggingPriority(.required, for: .horizontal)

        var host = url.host ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        hostLabel.text = host
        hostLabel.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        hostLabel.textColor = .white
        hostLabel.adjustsFontForContentSizeCategory = true
        hostLabel.setContentHuggingPriority(.required, for: .horizontal)
        hostLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.font = .preferredFont(forTextStyle: .footnote)
        titleLabel.textColor = .secondaryLabel
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail

        let row = UIStackView(arrangedSubviews: [icon, hostLabel, titleLabel])
        row.axis = .horizontal
        row.spacing = 7
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(row)
        let line = UIView()
        line.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        line.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(line)
        view.addSubview(header)
        header.isAccessibilityElement = true
        header.accessibilityLabel = "Preview of \(host)"
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            row.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 0.5),
        ])
    }

    /// Called when the menu closes without opening the page: stop network and media at once.
    func tearDown() {
        loadTask?.cancel()
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        progressObserver?.invalidate()
    }

    // MARK: WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        let s = BrowserSettingsStore.shared
        preferences.preferredContentMode = s.desktopMode ? .desktop : .mobile
        preferences.allowsContentJavaScript = s.javaScriptEnabled
        if navigationAction.shouldPerformDownload {
            decisionHandler(.cancel, preferences)
            return
        }
        if s.adBlockEnabled, navigationAction.targetFrame?.isMainFrame ?? false,
           AdBlocker.isAdHost(navigationAction.request.url?.host) {
            decisionHandler(.cancel, preferences)
            return
        }
        decisionHandler(.allow, preferences)
    }

    /// A file (zip, video, ...) is never fetched by a preview; the real tab handles it if opened.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        let disposition = ((navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased()
        if !navigationResponse.canShowMIMEType || disposition.contains("attachment") {
            decisionHandler(.cancel)
            showFilePlaceholder(name: navigationResponse.response.suggestedFilename)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { spinner.stopAnimating() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        spinner.stopAnimating()
        if let title = webView.title, !title.isEmpty { titleLabel.text = "· " + title }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        spinner.stopAnimating()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        spinner.stopAnimating()
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        // 102 "Frame load interrupted" follows our own .cancel of a file response:
        // the file placeholder is already showing, don't stack an error card on top.
        if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
        showFilePlaceholder(name: nil, message: error.localizedDescription)
    }

    // MARK: Placeholder

    private var placeholderShown = false

    private func showFilePlaceholder(name: String?, message: String? = nil) {
        guard !placeholderShown else { return }
        placeholderShown = true
        spinner.stopAnimating()
        progress.isHidden = true
        let icon = UIImageView(image: UIImage(systemName: message == nil ? "doc" : "exclamationmark.triangle"))
        icon.tintColor = .secondaryLabel
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 44, weight: .regular)
        let title = UILabel()
        title.text = message == nil ? (name ?? url.lastPathComponent) : "Can't Preview Page"
        title.font = .preferredFont(forTextStyle: .headline)
        title.textAlignment = .center
        title.numberOfLines = 2
        let detail = UILabel()
        detail.text = message ?? (url.host ?? url.absoluteString)
        detail.font = .preferredFont(forTextStyle: .subheadline)
        detail.textColor = .secondaryLabel
        detail.textAlignment = .center
        detail.numberOfLines = 3
        let stack = UIStackView(arrangedSubviews: [icon, title, detail])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: Self.headerHeight / 2),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])
        webView.isHidden = true
        preferredContentSize = CGSize(width: preferredContentSize.width, height: 220 + Self.headerHeight)
    }
}
