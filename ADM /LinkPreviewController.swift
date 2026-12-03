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

final class LinkPreviewController: UIViewController, WKNavigationDelegate {
    let url: URL
    private let incognito: Bool
    private let dataStore: WKWebsiteDataStore?
    private(set) var webView: WKWebView!
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let progress = UIProgressView(progressViewStyle: .bar)
    private var progressObserver: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?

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
        wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        wv.allowsLinkPreview = false
        wv.scrollView.isScrollEnabled = false
        WebView.syncSystemTheme(wv)
        view.backgroundColor = wv.underPageBackgroundColor
        view.addSubview(wv)
        webView = wv

        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.trackTintColor = .clear
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        view.addSubview(progress)
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            progress.topAnchor.constraint(equalTo: view.topAnchor),
            progress.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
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
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { spinner.stopAnimating() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        spinner.stopAnimating()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        spinner.stopAnimating()
        if (error as NSError).code == NSURLErrorCancelled { return }
        showFilePlaceholder(name: nil, message: error.localizedDescription)
    }

    // MARK: Placeholder

    private func showFilePlaceholder(name: String?, message: String? = nil) {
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
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])
        webView.isHidden = true
        preferredContentSize = CGSize(width: preferredContentSize.width, height: 220)
    }
}
