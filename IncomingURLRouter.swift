//
//  IncomingURLRouter.swift
//  Main app target.
//
//  Turns grim://open?url=<link> (sent by the Share extension) into a plain
//  web URL the browser UI can open. Other grim:// links are ignored here
//  (handle() returns false) so existing handlers keep working.
//

import SwiftUI

struct ScreenMeterRequest: Identifiable {
    let id = UUID()
    let url: URL
}

final class IncomingURLRouter: ObservableObject {
    static let shared = IncomingURLRouter()

    /// Set when a shared link arrives; clear it after the browser has opened it.
    @Published var pendingURL: URL?

    /// Set for TikTok / X / Instagram / ... links; the UI asks Browser or Downloader.
    @Published var pendingChoice: SharedLink?

    /// Set for an ordinary link; the UI asks Open in Browser or Save to Bookmarks (LinkChoiceSheet).
    @Published var pendingLinkChoice: PendingLink?

    /// Set when files were shared into the app; the UI imports them, then clears it.
    @Published var importRequested = false

    /// Text shared to the mini terminal. Put it in the terminal's input (don't auto-run), then clear it.
    @Published var pendingTerminalText: String?

    /// Set by grim://screen-meter?url=… (the page Grim PC Health's code opens); MainTab shows the meter.
    @Published var screenMeter: ScreenMeterRequest?

    /// Set by grim://remote and the shortcut "Control my PC"; MainTab shows Remote Control and opens the last PC.
    @Published var pcRemote = false

    /// Must match the scheme in the app's Info.plist URL Types and in ShareViewController.
    static let scheme = "grim"

    private init() {}

    /// Returns true if `url` was a share-extension link and has been queued.
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == Self.scheme else { return false }

        // grim://import — the share extension left files in the App Group inbox.
        if url.host?.lowercased() == "import" {
            importRequested = true
            return true
        }

        // grim://bookmarks — the share extension queued links to save as bookmarks.
        if url.host?.lowercased() == "bookmarks" {
            Task { @MainActor in BookmarkStore.shared.importPending() }
            return true
        }

        // grim://terminal — the share extension staged text for the mini terminal.
        if url.host?.lowercased() == "terminal" {
            pendingTerminalText = SharedInbox.takeTerminalText()
            return true
        }

        // grim://remote — opens the PC that was used last.
        if url.host?.lowercased() == "remote" {
            pcRemote = true
            return true
        }

        // grim://screen-meter — from the calibration page on the PC.
        if url.host?.lowercased() == "screen-meter" {
            guard let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "url" })?.value, let target = URL(string: raw) else { return false }
            screenMeter = ScreenMeterRequest(url: target)
            return true
        }

        guard url.host?.lowercased() == "open",
              let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "url" })?.value,
              let target = URL(string: raw),
              ["http", "https"].contains(target.scheme?.lowercased() ?? "")
        else { return false }

        if let platform = SocialLinkDetector.platform(for: target) {
            // Social / video link: let the person choose Browser or Downloader.
            pendingChoice = SharedLink(url: target, platform: platform)
        } else {
            // Ordinary link: ask whether to open it or stash it in Bookmarks.
            pendingLinkChoice = PendingLink(url: target)
        }
        return true
    }

    /// "Open in Browser" from the chooser sheet.
    func openInBrowser(_ url: URL) {
        pendingChoice = nil
        pendingLinkChoice = nil
        pendingURL = url
    }

    /// "Save to Bookmarks" from the link chooser.
    func saveBookmark(_ url: URL) {
        pendingLinkChoice = nil
        Task { @MainActor in BookmarkStore.shared.add(url) }
    }

    /// Returns the queued URL (if any) and clears it.
    func consume() -> URL? {
        defer { pendingURL = nil }
        return pendingURL
    }
}
