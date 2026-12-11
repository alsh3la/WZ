//
//  TrailerRail.swift
//  Grim
//
//  "Trailers" rail on the title page (TMDB videos, YouTube only). Sits above Episodes for series and above
//  More Like This for movies. A tap plays the trailer in a sheet (YouTube embed); long-press opens YouTube.
//  The title page loads the hits and only shows this rail when there are some.
//

import SwiftUI
import UIKit
import WebKit

struct TrailerRail: View {
    /// Loaded by the title page (MediaDetailView), which is always on screen. Never empty here.
    let hits: [TMDBStore.TrailerHit]
    let title: String

    @Environment(\.openURL) private var openURL
    @State private var playing: TMDBStore.TrailerHit?
    @State private var checking: String?   // trailer id being checked for embedding

    /// Many studios (Netflix, Disney…) switch embedding off, which gives YouTube's "Error 152 / 150" inside an
    /// app. Ask YouTube first: embeddable ones play in the sheet, the others open in the YouTube app / Safari.
    private func open(_ hit: TMDBStore.TrailerHit) {
        guard checking == nil else { return }
        checking = hit.id
        Task {
            let embeddable = await TrailerEmbedCheck.shared.canEmbed(hit.key)
            checking = nil
            if embeddable { playing = hit }
            else if let u = hit.watchURL { openURL(u) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(hits.count > 1 ? "Trailers" : "Trailer")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 4)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(hits) { hit in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            open(hit)
                        } label: { card(hit) }
                        .buttonStyle(CardPressStyle())
                        .contextMenu {
                            if let u = hit.watchURL {
                                Button { openURL(u) } label: { Label("Open in YouTube", systemImage: "arrow.up.right.square") }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.horizontal, -16)   // bleed to the screen edges; the page itself is inset by 16
        }
        .fullScreenCover(item: $playing) { hit in TrailerPlayerSheet(hit: hit, movieTitle: title) }
    }

    private func card(_ hit: TMDBStore.TrailerHit) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PosterImage(url: hit.thumbURL, title: hit.name)
                .frame(width: 220, height: 124)
                .overlay {
                    ZStack {
                        Color.black.opacity(0.25)
                        Group {
                            if checking == hit.id { ProgressView().tint(.white) }
                            else { Image(systemName: "play.fill").font(.system(size: 16, weight: .bold)) }
                        }
                            .foregroundColor(.white)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(.ultraThinMaterial))
                            .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
            Text(hit.name)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(hit.label)
                .font(.system(size: 11))
                .foregroundColor(BS.tertiary)
        }
        .frame(width: 220, alignment: .leading)
        .contentShape(Rectangle())
    }

}

// MARK: - Player

private struct TrailerPlayerSheet: View {
    let hit: TMDBStore.TrailerHit
    let movieTitle: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        AppHeaderTheme.eyebrowText(hit.label.uppercased())
                        Text(movieTitle)
                            .font(.system(size: 18, weight: .heavy, design: .rounded))
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }
                    Spacer()
                    if let u = hit.watchURL {
                        Button { openURL(u) } label: {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(BS.secondary)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(BS.cardFill))
                                .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open in YouTube")
                    }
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
                .padding(16)

                Spacer(minLength: 0)
                TrailerWebView(videoKey: hit.key) {
                    // YouTube won't play it here: hand it to the YouTube app / Safari instead of a dead screen.
                    if let u = hit.watchURL { openURL(u) }
                    dismiss()
                }
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                Spacer(minLength: 0)

                Text(hit.name)
                    .font(.system(size: 13))
                    .foregroundColor(BS.tertiary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct TrailerWebView: UIViewRepresentable {
    let videoKey: String
    /// YouTube refused to play it (embedding off, removed, player error).
    let onError: () -> Void

    /// YouTube wants embeds to identify the app through a real https origin. Pretending to be youtube.com
    /// itself (what the old code did) is what produced "Error 152".
    private static var origin: String {
        "https://" + (Bundle.main.bundleIdentifier ?? "app.grim").lowercased()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onError: onError) }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let onError: () -> Void
        init(onError: @escaping () -> Void) { self.onError = onError }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            DispatchQueue.main.async { self.onError() }
        }
    }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.userContentController.add(context.coordinator, name: "ytError")
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        web.scrollView.isScrollEnabled = false

        let origin = Self.origin
        let html = """
        <html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body{margin:0;height:100%;background:#000}
        #player{position:absolute;top:0;left:0;width:100%;height:100%;border:0}</style></head>
        <body><div id="player"></div>
        <script src="https://www.youtube.com/iframe_api"></script>
        <script>
        function onYouTubeIframeAPIReady() {
          new YT.Player('player', {
            videoId: '\(videoKey)',
            width: '100%', height: '100%',
            playerVars: { playsinline: 1, autoplay: 1, rel: 0, modestbranding: 1,
                          origin: '\(origin)', widget_referrer: '\(origin)' },
            events: {
              onReady: function(e) { e.target.playVideo(); },
              onError: function(e) { window.webkit.messageHandlers.ytError.postMessage(String(e.data)); }
            }
          });
        }
        </script></body></html>
        """
        web.loadHTMLString(html, baseURL: URL(string: origin))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "ytError")
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)   // stops the audio when the sheet closes
    }
}

// MARK: - Embed check

/// YouTube's oEmbed answers 200 for videos that may be embedded, 401 / 403 when the owner switched embedding
/// off, 404 when the video is gone. Any other answer (offline, rate limit) counts as "try the embed".
actor TrailerEmbedCheck {
    static let shared = TrailerEmbedCheck()
    private var cache: [String: Bool] = [:]

    func canEmbed(_ key: String) async -> Bool {
        if let hit = cache[key] { return hit }
        var comps = URLComponents(string: "https://www.youtube.com/oembed")!
        comps.queryItems = [.init(name: "url", value: "https://www.youtube.com/watch?v=\(key)"),
                            .init(name: "format", value: "json")]
        guard let url = comps.url else { return true }
        do {
            let (_, resp) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 6))
            guard let code = (resp as? HTTPURLResponse)?.statusCode else { return true }
            switch code {
            case 200: cache[key] = true; return true
            case 401, 403, 404: cache[key] = false; return false
            default: return true
            }
        } catch {
            return true
        }
    }
}
