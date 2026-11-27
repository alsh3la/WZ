//
//  WebKitOnlyHosts.swift
//  Grim
//
//  Created by rs on 27/11/2026.
//


//
//  BrowserViewModel+Media.swift
//  Grim
//
//  Download routing, background playback, userscript install and the download hand-off
//  (cookies / UA / Referer) of the in-app browser.
//

import SwiftUI
import Combine
import WebKit
import AVFoundation

// MARK: - Hosts that must download through WebKit

/// Hosts that refused the engine's own re-fetch (403 / expired / HTML stub). For these the
/// browser keeps WebKit's original response (`.download`) so no second request is made.
/// Persisted; reset by the Cleaner's "Site Data" option.
enum WebKitOnlyHosts {
    private static let key = "bs.webkitHosts"
    private static let lock = NSLock()
    /// Sites known to sit behind bot protection / single-use links: always WebKit-first.
    /// Matches the host and its subdomains (e.g. "vidtube.one" also covers "down.vidtube.one").
    private static let builtIn: Set<String> = ["vidtube.one"]
    private static var hosts: Set<String> = builtIn.union(UserDefaults.standard.stringArray(forKey: key) ?? [])

    static func contains(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func insert(_ host: String) {
        lock.lock(); defer { lock.unlock() }
        hosts.insert(host.lowercased())
        UserDefaults.standard.set(Array(hosts), forKey: key)
    }

    static func clear() {
        lock.lock(); defer { lock.unlock() }
        hosts = builtIn
        UserDefaults.standard.removeObject(forKey: key)
    }
}

extension Notification.Name {
    /// Posted by the Current Downloads sheet ("Show in Folder"). MainAppView switches to the Library tab.
    static let showDownloadsFolder = Notification.Name("showDownloadsFolder")
}

// MARK: - Background media

enum BackgroundMedia {
    /// `.playback` lets audio continue with the screen locked or the app in the background.
    /// Needs Background Modes → "Audio, AirPlay, and Picture in Picture" on the target.
    ///
    /// Goes through the app's ONE session setup (AppAudioSession, EngineAudioSession.swift).
    /// This used to call setCategory + setActive(true) itself on every launch, unlock and lock:
    ///  • with the Music tab on a different mode, each call reconfigured the live session under
    ///    its AVPlayer → the song stopped and started again when the screen locked;
    ///  • while a Sources song plays, a fresh setActive(true) from the app makes iOS interrupt the
    ///    WebKit page that is producing the sound → it paused on lock.
    /// AppAudioSession only touches the session when something differs, and never while Sources plays.
    static func activateSession() {
        AppAudioSession.activate()
    }

    /// The Music tab or a Sources song owns the audio right now.
    @MainActor
    static var appPlayerIsPlaying: Bool {
        MusicPlayerEngine.shared.isPlaying || EnginePlayerState.shared.isPlaying || AppAudioSession.enginePlaying
    }
}

// MARK: - Download routing

enum DownloadRouting {
    /// Query parameters that usually mean "signed / one-time link".
    /// x-amz-* and x-goog-* are left out on purpose: S3/GCS presigned links are multi-use and benefit from 4 parts.
    private static let tokenParams: Set<String> = [
        "token", "dl_token", "download_token", "ticket", "sig", "signature",
        "hmac", "hash", "expires", "expire", "exp", "verify", "auth"
    ]

    static func looksSingleUse(_ url: URL) -> Bool {
        let names = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.map { $0.name.lowercased() } ?? []
        return names.contains { tokenParams.contains($0) }
    }
}

/// Short-lived pill message shown over the page.
struct BrowserToast: Equatable, Identifiable {
    let id = UUID()
    let text: String
    let icon: String
    let ok: Bool
}

// MARK: - Browser View Model: media, downloads, userscripts

extension BrowserViewModel {
    // MARK: Background playback

    /// Remembers which media elements are playing right before the app resigns active.
    @MainActor
    func markPlayingMedia() {
        guard BrowserSettingsStore.shared.backgroundPlayback, let webView else { return }
        webView.evaluateJavaScript("""
        (function(){window.__rsWasPlaying=[].slice.call(document.querySelectorAll('video,audio'))
        .filter(function(m){return !m.paused&&!m.ended;});})();
        """, completionHandler: nil)
    }

    /// WebKit pauses video when backgrounded; resume what was playing a few times
    /// over the first seconds (the pause can land after the notification).
    /// Only when this page really was playing something: on every screen lock this used to
    /// re-activate the audio session even with nothing to resume, cutting into the Music tab /
    /// Sources playback. If the Music tab or a Sources song is playing, the page is left alone.
    @MainActor
    func resumeMediaInBackground() {
        guard BrowserSettingsStore.shared.backgroundPlayback, let webView,
              !BackgroundMedia.appPlayerIsPlaying else { return }
        webView.evaluateJavaScript("(window.__rsWasPlaying||[]).length") { [weak self] result, _ in
            guard let count = (result as? NSNumber)?.intValue, count > 0 else { return }
            MainActor.assumeIsolated { self?.replayPageMedia() }
        }
    }

    @MainActor
    func replayPageMedia() {
        BackgroundMedia.activateSession()
        for delay in [0.25, 1.0, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard UIApplication.shared.applicationState == .background else { return }
                self?.webView?.evaluateJavaScript("""
                (function(){(window.__rsWasPlaying||[]).forEach(function(m){
                if(m.paused){var p=m.play();if(p&&p.catch)p.catch(function(){});}});})();
                """, completionHandler: nil)
            }
        }
    }

    // MARK: Userscript install

    /// A raw `.user.js` link was opened: fetch, validate, then show the install sheet.
    @MainActor
    func offerUserScriptInstall(from url: URL) {
        let referer = webView?.url?.absoluteString
        let incognito = activeTabIsIncognito
        Task { [weak self] in
            do {
                let pending = try await UserScriptFetcher.fetch(url, referer: referer, ephemeral: incognito)
                self?.pendingScriptInstall = pending
            } catch {
                self?.toast = BrowserToast(text: error.localizedDescription,
                                           icon: "exclamationmark.triangle.fill", ok: false)
            }
        }
    }

    @MainActor
    func confirmScriptInstall(_ pending: PendingUserScript) {
        let updating = UserScriptManager.shared.existing(for: pending.metadata) != nil
        UserScriptManager.shared.install(pending)   // same @name + @namespace = update in place
        toast = BrowserToast(text: "\(updating ? "Updated" : "Installed") “\(pending.metadata.name)”",
                             icon: "checkmark.circle.fill", ok: true)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: Extension

    func openFromExtension(_ link: ExtensionLink) {
        ExtensionBridge.shared.consume(link.id)
        newTab(startURL: link.url.absoluteString)
    }

    /// Called by the navigation delegate when a response looks like a
    /// downloadable file rather than a page to render.
    func interceptDownload(url: URL, suggestedFilename: String?) {
        guard webView != nil else {
            engine.enqueue(url: url, suggestedFilename: suggestedFilename)
            return
        }
        downloadHeaders(for: url, referer: webView?.url?.absoluteString) { [weak self] headers in
            self?.engine.enqueue(url: url, suggestedFilename: suggestedFilename, headers: headers)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    /// The engine re-requests the file with URLSession, so give it what the page's
    /// own request had: User-Agent, Referer and the matching cookies. Many hosts
    /// answer 403 / an HTML page without them. Sent as headers (not copied into the
    /// app-wide jar), so private tabs stay private. `extra` (e.g. GM_download headers) wins.
    /// Calls back on the main thread.
    func downloadHeaders(for url: URL, referer: String?, extra: [String: String] = [:],
                         completion: @escaping @MainActor ([String: String]) -> Void) {
        guard let webView = webView else { Task { @MainActor in completion(extra) }; return }
        webView.evaluateJavaScript("navigator.userAgent") { ua, _ in
            var headers: [String: String] = [:]
            if let ua = ua as? String { headers["User-Agent"] = ua }
            if let referer { headers["Referer"] = referer }
            // Hotlink / bot filters often look at these too.
            headers["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
            headers["Accept-Language"] = Locale.preferredLanguages.prefix(3).joined(separator: ",")

            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                let host = url.host?.lowercased() ?? ""
                let matching = cookies.filter { c in
                    let d = c.domain.lowercased().drop(while: { $0 == "." })
                    guard host == d || host.hasSuffix("." + d) else { return false }
                    if c.isSecure && url.scheme != "https" { return false }
                    return c.path == "/" || url.path.hasPrefix(c.path)
                }
                if let cookie = HTTPCookie.requestHeaderFields(with: matching)["Cookie"] {
                    headers["Cookie"] = cookie
                }
                headers.merge(extra) { _, new in new }
                let final = headers
                Task { @MainActor in completion(final) }
            }
        }
    }
}