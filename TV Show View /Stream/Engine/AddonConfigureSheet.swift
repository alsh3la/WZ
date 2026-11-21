//
//  ConfiguredManifest.swift
//  Grim
//
//  Created by rs on 21/11/2026.
//


//
//  AddonConfigureSheet.swift
//  Grim
//
//  In-app configuration page for Stremio add-ons (their /configure page). The configured manifest link is
//  caught automatically, however the page hands it out:
//    • an Install button that opens `stremio://…/manifest.json`
//    • a link / redirect to `https://…/manifest.json`
//    • a web.stremio.com / app.strem.io link with `?addon=<encoded manifest>`
//    • a "Copy link" button (navigator.clipboard / copy events are watched)
//  Nothing is installed without a tap: the caught link is shown first.
//

import SwiftUI
import UIKit
import WebKit

// MARK: - Link extraction

enum ConfiguredManifest {
    private static let pattern = try? NSRegularExpression(
        pattern: #"(?i)\b(?:stremio|https?)://[^\s"'<>]+?/manifest\.json\b"#)

    /// The configured manifest link inside `text` (a URL, an Install link, or copied text), normalized to https.
    static func extract(_ text: String) -> URL? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        // web.stremio.com/#/addons?addon=<encoded>  /  app.strem.io/...?addon=<encoded>
        if let comps = URLComponents(string: s),
           let host = comps.host?.lowercased(), host.contains("stremio") || host.contains("strem.io") {
            let fragmentQuery = comps.fragment.flatMap { f in f.firstIndex(of: "?").map { String(f[f.index(after: $0)...]) } }
            let items = (comps.queryItems ?? []) + (fragmentQuery.flatMap { URLComponents(string: "x://x?" + $0)?.queryItems } ?? [])
            if let addon = items.first(where: { $0.name == "addon" })?.value, let u = extract(addon) { return u }
        }

        if let re = pattern {
            let range = NSRange(s.startIndex..., in: s)
            if let m = re.firstMatch(in: s, range: range), let r = Range(m.range, in: s) {
                return try? QrmziClient.normalize(String(s[r]))
            }
        }
        return nil
    }
}

// MARK: - Sheet

struct AddonConfigureSheet: View {
    let pageURL: URL
    let title: String
    /// Called with the configured manifest link when the user taps Install.
    let onInstall: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var caught: URL?
    @State private var loading = true
    @State private var loadError: String?
    @State private var reloadToken = 0

    var body: some View {
        ZStack {
            AppHeaderTheme.backgroundView()
            VStack(spacing: 12) {
                header
                if let caught { caughtBar(caught) }
                ZStack {
                    ConfigureWebView(url: pageURL, reloadToken: reloadToken,
                                     onManifest: { url in withAnimation(.easeOut(duration: 0.2)) { caught = url } },
                                     onLoading: { loading = $0 },
                                     onError: { loadError = $0 })
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
                    if loading { ProgressView().tint(.white) }
                    if let loadError, !loading { errorCard(loadError) }
                }
                footer
            }
            .padding(16)
        }
        .preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            checkClipboard()   // the link may have been copied to the clipboard
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                AppHeaderTheme.eyebrowText("ADD-ON · CONFIGURE")
                Text(title)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(BS.secondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(BS.cardFill))
                    .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    private func caughtBar(_ url: URL) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 18))
                .foregroundColor(BS.link)
            VStack(alignment: .leading, spacing: 2) {
                Text("Configured link found")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                Text(url.host ?? url.absoluteString)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(BS.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onInstall(url)
                dismiss()
            } label: {
                Text("Install")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(BS.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.link.opacity(0.6), lineWidth: 1))
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("Set it up, then tap the page's Install or Copy button. Grim picks up the link.")
                .font(.system(size: 12))
                .foregroundColor(BS.tertiary)
            Spacer(minLength: 8)
            Button { checkClipboard(force: true) } label: {
                Label("Paste", systemImage: "doc.on.clipboard")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(BS.link)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
    }

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 24)).foregroundColor(.orange)
            Text(message).font(.system(size: 13)).foregroundColor(.white).multilineTextAlignment(.center)
            Button("Retry") { loadError = nil; reloadToken += 1 }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(BS.link)
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(BS.cardFill))
    }

    private func checkClipboard(force: Bool = false) {
        guard force || caught == nil, UIPasteboard.general.hasStrings,
              let text = UIPasteboard.general.string, let url = ConfiguredManifest.extract(text) else { return }
        withAnimation(.easeOut(duration: 0.2)) { caught = url }
    }
}

// MARK: - Web view

private struct ConfigureWebView: UIViewRepresentable {
    let url: URL
    let reloadToken: Int
    let onManifest: (URL) -> Void
    let onLoading: (Bool) -> Void
    let onError: (String?) -> Void

    /// Reports copied text and clicked links to the app (only manifest links are acted on).
    private static let watcher = """
    (function(){
      function post(v){ try { window.webkit.messageHandlers.grimManifest.postMessage(String(v)); } catch(e){} }
      try {
        if (navigator.clipboard && navigator.clipboard.writeText) {
          var orig = navigator.clipboard.writeText.bind(navigator.clipboard);
          navigator.clipboard.writeText = function(t){ post(t); return orig(t).catch(function(){}); };
        }
      } catch(e) {}
      document.addEventListener('copy', function(){
        try { var s = String(window.getSelection ? window.getSelection() : ''); if (s) post(s); } catch(e) {}
      }, true);
      document.addEventListener('click', function(e){
        var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
        if (a) post(a.href);
      }, true);
    })();
    """

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let content = WKUserContentController()
        content.addUserScript(WKUserScript(source: Self.watcher, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        content.add(context.coordinator, name: "grimManifest")
        config.userContentController = content

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.allowsBackForwardNavigationGestures = true
        context.coordinator.lastToken = reloadToken
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastToken != reloadToken {
            context.coordinator.lastToken = reloadToken
            web.load(URLRequest(url: url))
        }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.stopLoading()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "grimManifest")
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var parent: ConfigureWebView
        var lastToken = 0

        init(_ parent: ConfigureWebView) { self.parent = parent }

        private func found(_ text: String) -> Bool {
            guard let url = ConfiguredManifest.extract(text) else { return false }
            DispatchQueue.main.async { self.parent.onManifest(url) }
            return true
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let text = message.body as? String { _ = found(text) }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .allow }
            let scheme = url.scheme?.lowercased() ?? ""
            // stremio:// Install buttons, and direct manifest links (would otherwise just show JSON).
            if scheme == "stremio" || url.path.lowercased().hasSuffix("/manifest.json")
                || (url.host?.lowercased().contains("stremio") == true && url.absoluteString.contains("addon=")) {
                if found(url.absoluteString) { return .cancel }
            }
            return ["http", "https", "about", "data", "blob"].contains(scheme) ? .allow : .cancel
        }

        /// target=_blank / window.open: check it, else open it in this same view.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, !found(url.absoluteString) { webView.load(action.request) }
            return nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.onLoading(true)
            parent.onError(nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.onLoading(false)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        private func report(_ error: Error) {
            parent.onLoading(false)
            let e = error as NSError
            // A navigation we cancelled ourselves (caught link) is not an error.
            guard !(e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled),
                  !(e.domain == "WebKitErrorDomain" && e.code == 102) else { return }
            parent.onError(e.localizedDescription)
        }
    }
}