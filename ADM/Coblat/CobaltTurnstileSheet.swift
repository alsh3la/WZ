//
//  CobaltTurnstileSheet.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  CobaltTurnstileSheet.swift
//  Solves a Cloudflare Turnstile challenge for a Cobalt instance inside a real
//  (visible) WKWebView, then exchanges the token for a Cobalt session JWT via
//  CobaltAPI.submitTurnstileToken. CobaltAPI caches the token, so once this
//  sheet calls onSolved() the caller's retry of `resolve` picks it up.
//
//  Presented when CobaltAPI.resolve throws CobaltTurnstileRequiredError.
//  Styled with the ADM `Design` system.
//

import SwiftUI
import WebKit

struct CobaltTurnstileSheet: View {
    let baseURL: String
    /// Domain the widget navigates to and is validated against — see
    /// CobaltTurnstileRequiredError.widgetOrigin. Distinct from `baseURL`.
    let widgetOrigin: String
    let sitekey: String
    var onSolved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var stage: Stage = .solving
    @State private var errorText: String?
    @State private var reloadToken = UUID()

    private enum Stage { case solving, verifying, failed }

    private var tint: Color { stage == .failed ? Design.danger : Design.cyan }

    var body: some View {
        NavigationStack {
            ZStack {
                CobaltBackdrop()

                VStack(spacing: 22) {
                    Spacer(minLength: 8)

                    VStack(spacing: 12) {
                        ZStack {
                            Circle().fill(Design.cardFill).frame(width: 64, height: 64)
                            Circle().stroke(Design.cardStroke, lineWidth: 1).frame(width: 64, height: 64)
                            Image(systemName: stage == .failed ? "exclamationmark.triangle.fill" : "shield.checkerboard")
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundStyle(stage == .failed ? AnyShapeStyle(Design.danger) : AnyShapeStyle(Design.signatureGradient))
                        }
                        Text(headline)
                            .font(Design.display(17, weight: .bold))
                            .foregroundColor(Design.textPrimary)
                        Text(subheadline)
                            .font(.system(size: 12))
                            .foregroundColor(Design.textTertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }

                    // Cloudflare requires the widget to render in a real,
                    // visible webview — headless solving isn't supported.
                    TurnstileWebView(widgetOrigin: widgetOrigin, sitekey: sitekey) { token in
                        stage = .verifying
                        errorText = nil
                        Task {
                            do {
                                try await CobaltAPI.submitTurnstileToken(token, baseURL: baseURL)
                                onSolved()
                                dismiss()
                            } catch {
                                stage = .failed
                                errorText = error.localizedDescription
                            }
                        }
                    } onError: { message in
                        stage = .failed
                        errorText = message
                    }
                    .id(reloadToken)
                    .frame(width: 300, height: 70)
                    .opacity(stage == .verifying ? 0.35 : 1)
                    .overlay {
                        if stage == .verifying {
                            ProgressView().tint(Design.cyan)
                        }
                    }
                    .background(Design.cardFill)
                    .clipShape(RoundedRectangle(cornerRadius: Design.radiusS, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Design.radiusS, style: .continuous)
                            .stroke(Design.cardStroke, lineWidth: 1)
                    )

                    if let errorText {
                        VStack(spacing: 12) {
                            Text(errorText)
                                .font(.system(size: 12))
                                .foregroundColor(Design.danger)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)

                            Button {
                                stage = .solving
                                self.errorText = nil
                                reloadToken = UUID() // forces the webview to reload the widget
                            } label: {
                                Text("Try again")
                                    .font(.system(.caption, design: .rounded).weight(.bold))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 9)
                                    .background(Design.signatureGradient)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Spacer()
                }
                .padding(.top, 12)
            }
            .navigationTitle("Verify")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(Design.textPrimary)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var headline: String {
        switch stage {
        case .solving:   return "Quick check"
        case .verifying: return "Verifying…"
        case .failed:    return "Couldn't verify"
        }
    }

    private var subheadline: String {
        switch stage {
        case .solving:   return "This Cobalt instance uses Turnstile to block bots. Complete the check below — it only takes a second."
        case .verifying: return "Exchanging the solved challenge for a session token."
        case .failed:    return "You can try again, or pick a different instance in Instance settings."
        }
    }
}

// MARK: - Turnstile WebView

/// Wraps a WKWebView that renders Cloudflare's Turnstile widget for
/// `sitekey`, given the security origin `widgetOrigin`. Turnstile sitekeys
/// are domain-locked, so the widget only issues a valid token when the
/// page's origin matches a domain the instance owner registered in their
/// Cloudflare dashboard — `widgetOrigin` is resolved by the caller
/// (CobaltAPI.resolveFrontendURL) to be that domain, which for official
/// cobalt.tools instances is the frontend host, not the API host
/// `fetchMedia` talks to. Uses `loadSimulatedRequest` rather than a real
/// navigation so the frame gets `widgetOrigin`'s security origin without
/// inheriting that domain's real response headers (in particular a
/// production frontend's own Content-Security-Policy, which would otherwise
/// block the injected widget script).
private struct TurnstileWebView: UIViewRepresentable {
    let widgetOrigin: String
    let sitekey: String
    let onToken: (String) -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onToken: onToken, onError: onError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "turnstile")
        let config = WKWebViewConfiguration()
        config.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false

        let html = """
        <!DOCTYPE html>
        <html>
        <head>
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <script src="https://challenges.cloudflare.com/turnstile/v0/api.js" async defer></script>
          <style>
            html, body {
              margin: 0; padding: 0; background: transparent;
              display: flex; align-items: center; justify-content: center;
              height: 100%; width: 100%;
            }
          </style>
        </head>
        <body>
          <div class="cf-turnstile"
               data-sitekey="\(sitekey)"
               data-callback="onTurnstileSolved"
               data-error-callback="onTurnstileError"
               data-theme="auto"></div>
          <script>
            function onTurnstileSolved(token) {
              window.webkit.messageHandlers.turnstile.postMessage({ type: "solved", token: token });
            }
            function onTurnstileError(code) {
              window.webkit.messageHandlers.turnstile.postMessage({ type: "error", code: String(code) });
            }
            // CSP violations (e.g. a policy inherited from widgetOrigin's
            // real response blocking challenges.cloudflare.com or inline
            // scripts) don't throw — they fail silently unless caught here.
            document.addEventListener('securitypolicyviolation', function(e) {
              window.webkit.messageHandlers.turnstile.postMessage({
                type: "csp", directive: e.violatedDirective, blockedURI: e.blockedURI
              });
            });
            window.addEventListener('error', function(e) {
              window.webkit.messageHandlers.turnstile.postMessage({
                type: "jserror", message: String(e.message || e)
              });
            });
          </script>
        </body>
        </html>
        """

        // Two separate problems, now both accounted for:
        //
        // 1. Wrong domain: official cobalt.tools instances run their API on
        //    a different host (e.g. kityune.imput.net) than the frontend the
        //    sitekey is registered to (cobalt.tools). `widgetOrigin` is that
        //    correct domain, resolved by the caller.
        // 2. A genuine navigation to widgetOrigin (tried previously) hits a
        //    second problem: cobalt.tools's real response carries its own
        //    Content-Security-Policy header, which is a property of that
        //    navigation and survives a document.write() rewrite — if it's a
        //    nonce-based policy, it silently blocks our injected <script>
        //    tags (including the very listener meant to report the CSP
        //    violation), so nothing renders and nothing gets reported.
        //    loadSimulatedRequest sidesteps this: it gives the frame
        //    widgetOrigin's real security origin (what Turnstile checks)
        //    without a real network fetch, so no CSP header ever attaches
        //    and our inline scripts run freely.
        if let url = URL(string: widgetOrigin) {
            print("[Turnstile] loading simulated request for widgetOrigin=\(url.absoluteString) sitekey=\(sitekey)")
            webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: html)
        } else {
            print("[Turnstile] widgetOrigin invalid (\(widgetOrigin)), falling back to loadHTMLString(baseURL: nil)")
            webView.loadHTMLString(html, baseURL: nil)
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let onToken: (String) -> Void
        let onError: (String) -> Void

        init(onToken: @escaping (String) -> Void, onError: @escaping (String) -> Void) {
            self.onToken = onToken
            self.onError = onError
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "solved":
                guard let token = body["token"] as? String else { return }
                onToken(token)
            case "error":
                let code = body["code"] as? String ?? "unknown"
                print("[Turnstile] widget error callback fired, code=\(code)")
                onError("Turnstile couldn't verify this device (error \(code)) — try again or pick a different instance.")
            case "csp":
                let directive = body["directive"] as? String ?? "unknown"
                let blocked = body["blockedURI"] as? String ?? "unknown"
                print("[Turnstile] CSP violation: directive=\(directive) blocked=\(blocked)")
                onError("Blocked by the site's security policy (\(directive), \(blocked)). This instance's frontend can't host the widget this way.")
            case "jserror":
                let msg = body["message"] as? String ?? "unknown"
                print("[Turnstile] JS error: \(msg)")
                onError("Script error while loading the check: \(msg)")
            default:
                print("[Turnstile] unhandled message type: \(type)")
            }
        }
    }
}
