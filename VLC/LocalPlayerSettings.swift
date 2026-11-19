//
//  LocalPlayerSettings.swift
//  Grim
//
//  Created by rs on 19/11/2026.
//


//
//  BrowserLocalPlayer.swift
//  Grim
//
//  "Use Local Player": videos the person starts in a web page open in the app's own
//  player (VLCPlayerViewController) instead of WebKit's.
//
//   • Page videos: an injected script notices a <video> starting right after a tap,
//     pauses it and sends its URL here. Direct video links opened in a tab (.mp4,
//     .m3u8, ...) are caught in the navigation response.
//   • The player gets the page as Referer and the browser's User-Agent.
//   • Fallback: if the site refuses the player (VLC error, or nothing plays within
//     15 s), the player closes on its own, the video continues in the page's own
//     player, and that site is remembered so it always uses the page player.
//
//  Not handed off: blob:/MediaSource streams (YouTube, most big streaming sites build
//  the video in the page and have no file URL), muted / tiny / very short clips
//  (previews, backgrounds), and anything that starts without a tap.
//
//  Turned on in Browser Settings > Media Player (BrowserLocalPlayerSection).
//
//  Requires iOS 15+.
//

import SwiftUI
import WebKit

// MARK: - Settings

final class LocalPlayerSettings: ObservableObject {
    static let shared = LocalPlayerSettings()

    private static let enabledKey = "bs.localPlayer"
    private static let rejectedKey = "bs.localPlayerRejected"

    @Published var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.enabledKey) }
    }
    /// Sites that refused the local player (lowercase host, no "www.").
    @Published private(set) var rejectedHosts: [String] {
        didSet { UserDefaults.standard.set(rejectedHosts, forKey: Self.rejectedKey) }
    }

    private init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: Self.enabledKey) as? Bool ?? false
        rejectedHosts = d.stringArray(forKey: Self.rejectedKey) ?? []
    }

    static func normalize(_ host: String?) -> String {
        var h = (host ?? "").lowercased()
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    func isRejected(_ host: String?) -> Bool {
        let h = Self.normalize(host)
        return !h.isEmpty && rejectedHosts.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    func reject(_ host: String?) {
        let h = Self.normalize(host)
        guard !h.isEmpty, !rejectedHosts.contains(h) else { return }
        rejectedHosts.append(h)
        rejectedHosts.sort()
    }

    func allow(_ host: String) { rejectedHosts.removeAll { $0 == host } }
    func clearRejected() { rejectedHosts.removeAll() }
}

// MARK: - Settings UI

/// Drop into BrowserSettingsView's sections (after `browsingSection`).
struct BrowserLocalPlayerSection: View {
    @ObservedObject private var settings = LocalPlayerSettings.shared

    var body: some View {
        BSSection(
            title: "Media Player",
            footer: "Videos you start on a website open in the app's own player. Sites that refuse it fall back to the browser's player automatically and are listed here. Streams built inside the page (YouTube and most big streaming sites) always use the browser's player."
        ) {
            BSToggleRow(
                title: "Use Local Player",
                detail: "Play website videos in the app's player",
                isOn: $settings.enabled
            )
            if !settings.rejectedHosts.isEmpty {
                ForEach(settings.rejectedHosts, id: \.self) { host in
                    BSDivider()
                    HStack(spacing: 12) {
                        Image(systemName: "play.slash.fill")
                            .font(.system(size: 14))
                            .foregroundColor(BS.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(host)
                                .font(.system(size: 17))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Text("Uses the browser's player")
                                .font(.system(size: 12))
                                .foregroundColor(BS.tertiary)
                        }
                        Spacer(minLength: 8)
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            settings.allow(host)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.system(size: 20))
                                .foregroundColor(BS.red)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                BSDivider()
                BSActionRow(title: "Try All Sites Again", color: BS.link) {
                    settings.clearRejected()
                }
            }
        }
    }
}

// MARK: - Injected script

enum LocalPlayerBridge {
    static let handlerName = "grimLocalPlayer"

    /// Installed by `install(into:)` after AdBlocker.apply (which clears all user scripts).
    @MainActor
    static func install(into controller: WKUserContentController) {
        let s = LocalPlayerSettings.shared
        guard s.enabled else { return }
        let rejected = (try? JSONSerialization.data(withJSONObject: s.rejectedHosts))
            .map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        controller.addUserScript(WKUserScript(
            source: script.replacingOccurrences(of: "__REJECTED__", with: rejected),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false))
    }

    private static let script = #"""
    (function () {
      if (window.__grimLP) return;
      var REJECTED = __REJECTED__, seq = 0, pending = {}, lastTouch = 0;
      function norm(h) { h = (h || '').toLowerCase(); return h.indexOf('www.') === 0 ? h.slice(4) : h; }
      function rejected() {
        var hs = [location.hostname];
        try { hs.push(top.location.hostname); } catch (e) {}
        return hs.some(function (h) { h = norm(h); return REJECTED.some(function (r) { return h === r || h.endsWith('.' + r); }); });
      }
      ['touchend', 'click', 'keydown'].forEach(function (n) {
        document.addEventListener(n, function () { lastTouch = Date.now(); }, true);
      });
      function srcOf(v) {
        var s = v.currentSrc || v.src || '';
        if (!s) { var so = v.querySelector('source[src]'); if (so) s = so.src; }
        return s;
      }
      function handoff(v) {
        if (!v || v.tagName !== 'VIDEO' || v.__grimAllowed || v.__grimSent) return;
        if (Date.now() - lastTouch > 5000) return;                 // only videos the person started
        if (v.muted) return;                                        // previews / backgrounds
        if (isFinite(v.duration) && v.duration > 0 && v.duration < 10) return;
        var r = v.getBoundingClientRect();
        if (r.width < 120 || r.height < 70) return;
        var s = srcOf(v);
        if (!/^https?:/i.test(s)) return;                           // blob: / MediaSource stays in the page
        if (rejected()) return;
        v.__grimSent = true;
        setTimeout(function () { v.__grimSent = false; }, 2500);
        var id = ++seq; pending[id] = v;
        try { v.pause(); } catch (e) {}
        var title = '';
        try { title = top.document.title; } catch (e) { title = document.title; }
        window.webkit.messageHandlers.grimLocalPlayer.postMessage({
          id: id, url: s, title: title || document.title || '',
          time: v.currentTime || 0, page: location.href, ua: navigator.userAgent
        });
      }
      document.addEventListener('play', function (e) { handoff(e.target); }, true);
      window.__grimLP = {
        // The local player couldn't open it: let this video play here from now on.
        resume: function (id, t) {
          var v = pending[id]; delete pending[id];
          if (!v) return;
          v.__grimAllowed = true;
          try { if (t > 0) v.currentTime = t; } catch (e) {}
          try { var p = v.play(); if (p && p.catch) p.catch(function () {}); } catch (e) {}
        },
        release: function (id) { delete pending[id]; }
      };
    })();
    """#
}

// MARK: - Message handler + presentation

/// Owned by WebView.Coordinator. Registered through `WeakLocalPlayerHandler` so the
/// content controller doesn't keep it (and the coordinator) alive.
final class LocalPlayerController: NSObject, WKScriptMessageHandler {
    weak var viewModel: BrowserViewModel?
    weak var webView: WKWebView?

    init(viewModel: BrowserViewModel) {
        self.viewModel = viewModel
    }

    // Page video started after a tap.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == LocalPlayerBridge.handlerName,
              let body = message.body as? [String: Any],
              let id = body["id"] as? Int,
              let raw = body["url"] as? String, let url = URL(string: raw) else { return }
        let frame = message.frameInfo
        let time = (body["time"] as? Double) ?? 0
        let page = (body["page"] as? String).flatMap(URL.init(string:))
        let pageHost = webView?.url?.host ?? page?.host
        let settings = LocalPlayerSettings.shared

        // Turned off meanwhile, or the site was rejected after the page loaded: keep playing here.
        guard settings.enabled, !settings.isRejected(pageHost), !settings.isRejected(url.host) else {
            resumeInPage(id: id, time: time, frame: frame)
            return
        }

        Task { @MainActor in
            self.present(
                url: url,
                title: body["title"] as? String,
                referer: page,
                userAgent: body["ua"] as? String,
                onFail: { [weak self] in
                    settings.reject(pageHost)
                    self?.resumeInPage(id: id, time: time, frame: frame)
                    self?.viewModel?.toast = BrowserToast(text: "Site blocked the local player · playing here",
                                                          icon: "play.rectangle.fill", ok: false)
                },
                onClose: { [weak self] in self?.release(id: id, frame: frame) }
            )
        }
    }

    /// Direct video link opened in a tab (caught in decidePolicyFor navigationResponse).
    @MainActor
    func openDirect(_ url: URL, referer: URL?) {
        let pageHost = webView?.url?.host
        webView?.evaluateJavaScript("navigator.userAgent") { [weak self] ua, _ in
            Task { @MainActor in
                self?.present(
                    url: url,
                    title: url.deletingPathExtension().lastPathComponent,
                    referer: referer,
                    userAgent: ua as? String,
                    onFail: { [weak self] in
                        // Remember the site, then let WebKit open the link itself.
                        LocalPlayerSettings.shared.reject(url.host)
                        if let pageHost { LocalPlayerSettings.shared.reject(pageHost) }
                        self?.webView?.load(URLRequest(url: url))
                        self?.viewModel?.toast = BrowserToast(text: "Site blocked the local player · playing here",
                                                              icon: "play.rectangle.fill", ok: false)
                    },
                    onClose: {}
                )
            }
        }
    }

    @MainActor
    private func present(url: URL, title: String?, referer: URL?, userAgent: String?,
                         onFail: @escaping () -> Void, onClose: @escaping () -> Void) {
        guard let presenter = BrowserViewModel.topViewController(),
              !(presenter is VLCPlayerViewController) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        let player = VLCPlayerViewController(url: url)
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        player.titleOverride = cleanTitle.isEmpty ? nil : cleanTitle
        player.enablesPiP = false   // its muted AVPlayer would download the stream a second time
        var options: [String] = []
        if let referer { options.append(":http-referrer=\(referer.absoluteString)") }
        if let userAgent, !userAgent.isEmpty { options.append(":http-user-agent=\(userAgent)") }
        player.mediaOptions = options
        player.onPlaybackFailed = onFail
        player.onPlayerClosed = onClose
        presenter.present(player, animated: true)
    }

    private func resumeInPage(id: Int, time: Double, frame: WKFrameInfo) {
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript("window.__grimLP && window.__grimLP.resume(\(id), \(time))",
                                              in: frame, in: .page)
        }
    }

    private func release(id: Int, frame: WKFrameInfo) {
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript("window.__grimLP && window.__grimLP.release(\(id))",
                                              in: frame, in: .page)
        }
    }

    // MARK: Direct links

    private static let streamMIMEs: Set<String> = [
        "application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl", "audio/x-mpegurl",
        "application/dash+xml"
    ]

    /// A main-frame response that is a video file or stream playlist.
    static func isVideoResponse(_ response: URLResponse) -> Bool {
        let mime = (response.mimeType ?? "").lowercased()
        return mime.hasPrefix("video/") || streamMIMEs.contains(mime)
    }
}

/// Weak trampoline: WKUserContentController retains its handlers strongly.
final class WeakLocalPlayerHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}