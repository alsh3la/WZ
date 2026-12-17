//
//  PlayerItem.swift
//  RS Infinity
//
//  Created by rs on 16/06/2026.
//

//
//  JellyfinPlayerLauncher.swift
//  RS Infinity
//
//  Bridges JellyfinClient → VLCPlayerViewController.
//
//  ── What it handles ──────────────────────────────────────────────────────────
//  • Resolves the stream URL via JellyfinClient / JellyfinItem.streamURL
//  • Shows an alert if the client is not connected or the URL can't be built
//  • For Series items, fetches the first episode instead of trying to stream
//    the series root (which has no playable stream)
//  • Wires onPlaybackProgress  → JellyfinClient.reportPlaybackProgress
//  • Wires onPlaybackFinished  → JellyfinClient.reportPlaybackStopped
//  • Reports playback start to the Jellyfin server
//  • Presents VLCPlayerViewController full-screen
// ─────────────────────────────────────────────────────────────────────────────

import UIKit
import SwiftUI

// MARK: - UIViewController extension

extension UIViewController {

    /// Resolve a `JellyfinDisplayItem` to a playable URL and present
    /// `VLCPlayerViewController` modally (full-screen).
    ///
    /// - Parameter displayItem: Item tapped in `JellyfinStripView`.
    func launchJellyfinPlayer(for displayItem: JellyfinDisplayItem) {
        let client = JellyfinClient.shared

        guard client.isConnected, let creds = client.credentials else {
            showJellyfinAlert(title: "Not Connected",
                              message: "Connect to your Jellyfin server first.")
            return
        }

        let item = displayItem.jellyfinItem

        // Series have no direct stream — resolve the first episode instead.
        if item.type == "Series" {
            resolveSeriesAndPlay(seriesItem: item, creds: creds)
            return
        }

        // Movie / Episode — stream directly.
        guard let streamURL = item.streamURL(credentials: creds) else {
            showJellyfinAlert(title: "Playback Error",
                              message: "Could not build a stream URL for \(item.name).")
            return
        }

        presentVLCPlayer(url: streamURL, item: item, creds: creds)
    }

    // MARK: - Series resolution

    /// Fetches the first episode of a series and plays it.
    private func resolveSeriesAndPlay(seriesItem: JellyfinItem,
                                      creds: JellyfinCredentials) {
        Task { @MainActor in
            do {
                let episodes = try await JellyfinClient.shared.episodes(seriesId: seriesItem.id)
                guard let first = episodes.first else {
                    showJellyfinAlert(title: "No Episodes Found",
                                      message: "\(seriesItem.name) has no playable episodes.")
                    return
                }
                guard let url = first.streamURL(credentials: creds) else {
                    showJellyfinAlert(title: "Playback Error",
                                      message: "Could not build a stream URL for the first episode.")
                    return
                }
                presentVLCPlayer(url: url, item: first, creds: creds)
            } catch {
                showJellyfinAlert(title: "Playback Error",
                                  message: error.localizedDescription)
            }
        }
    }

    // MARK: - Present player

    /// Instantiates and presents `VLCPlayerViewController`, wiring all
    /// Jellyfin playback-reporting callbacks.
    private func presentVLCPlayer(url: URL,
                                  item: JellyfinItem,
                                  creds: JellyfinCredentials) {
        let player = VLCPlayerViewController(url: url)
        player.configureForJellyfinStream()

        // ── Playback reporting ────────────────────────────────────────────────

        // Report "Playing" to Jellyfin when the player is presented.
        // VLCPlayerViewController calls viewDidAppear before VLC fires .playing,
        // so we fire this on presentation rather than inside a delegate callback.
        player.onPlaybackProgress = { [weak player] mediaURL, position in
            // Convert VLC 0…1 position to Jellyfin ticks (position × runtimeTicks).
            guard let runtimeTicks = item.runtimeTicks, runtimeTicks > 0 else { return }
            let positionTicks = Int64(position * Float(runtimeTicks))
            Task {
                await JellyfinClient.shared.reportPlaybackProgress(
                    itemId: item.id,
                    positionTicks: positionTicks)
            }
        }

        player.onPlaybackFinished = { mediaURL in
            let finalTicks = item.runtimeTicks ?? 0
            Task {
                await JellyfinClient.shared.reportPlaybackStopped(
                    itemId: item.id,
                    positionTicks: finalTicks)
            }
        }

        // ── Present ───────────────────────────────────────────────────────────
        present(player, animated: true) {
            // Report start *after* the modal is fully on screen.
            Task {
                await JellyfinClient.shared.reportPlaybackStart(itemId: item.id)
            }
        }
    }

    // MARK: - Helpers

    private func showJellyfinAlert(title: String, message: String) {
        let alert = UIAlertController(title: title,
                                      message: message,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}


// MARK: - JellyfinStripView convenience wiring

extension JellyfinStripView {

    /// One-liner: wire the strip's tap handler to open VLC on the tapped item.
    ///
    ///     stripView.bindToVLCPlayer(presenter: self)
    ///
    /// - Parameter presenter: The `UIViewController` that will present the player.
    func bindToVLCPlayer(presenter: UIViewController) {
        onItemTapped = { [weak presenter] displayItem in
            presenter?.launchJellyfinPlayer(for: displayItem)
        }
    }
}


// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: SwiftUI Bridge  (for JellyfinMainView / JellyfinMainViewModel)
// MARK: - ═════════════════════════════════════════════════════════════════════

// MARK: PlayerItem — Identifiable wrapper drives .sheet(item:)

/// Carries everything needed to present VLCPlayerViewController from SwiftUI.
///
/// `item` is `nil` for local-only playback (e.g. a finished download played
/// offline) where there's no Jellyfin metadata to report progress against.
struct PlayerItem: Identifiable {
    let id    = UUID()
    let url:  URL
    let item: JellyfinItem?
}

// MARK: JellyfinPlayerRepresentable

/// Wraps `VLCPlayerViewController` for use inside a SwiftUI `.sheet` or
/// `.fullScreenCover`.
///
/// Usage inside JellyfinMainView.body:
///
///     .fullScreenCover(item: $viewModel.playerItem) { playerItem in
///         JellyfinPlayerRepresentable(playerItem: playerItem)
///             .ignoresSafeArea()
///     }
struct JellyfinPlayerRepresentable: UIViewControllerRepresentable {
    let playerItem: PlayerItem
    /// Fired after playback stops and the "Stopped" report has been sent to
    /// Jellyfin — lets the caller refresh Continue Watching / Watch History
    /// so progress bars and lists reflect the just-finished session.
    var onFinished: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> VLCPlayerViewController {
        let vc = VLCPlayerViewController(url: playerItem.url)
        let item = playerItem.item

        // Local files (item == nil) skip all Jellyfin progress reporting —
        // there's no remote item to report against.
        guard let item else { return vc }
        vc.configureForJellyfinStream()

        vc.onPlaybackProgress = { _, position in
            guard let ticks = item.runtimeTicks, ticks > 0 else { return }
            let positionTicks = Int64(position * Float(ticks))
            Task {
                await JellyfinClient.shared.reportPlaybackProgress(
                    itemId: item.id,
                    positionTicks: positionTicks)
            }
        }

        vc.onPlaybackFinished = { [onFinished] _ in
            Task {
                await JellyfinClient.shared.reportPlaybackStopped(
                    itemId: item.id,
                    positionTicks: item.runtimeTicks ?? 0)
                await MainActor.run { onFinished?() }
            }
        }

        Task {
            await JellyfinClient.shared.reportPlaybackStart(itemId: item.id)
        }

        return vc
    }

    func updateUIViewController(_ uiViewController: VLCPlayerViewController,
                                context: Context) {}
}

// MARK: JellyfinMainViewModel — playback extension

extension JellyfinMainViewModel {

    /// Resolves a `JellyfinDisplayItem` to a `PlayerItem` and assigns it to
    /// `playerItem`, which triggers the `.fullScreenCover` in the view.
    ///
    /// Call from the poster tap gesture:
    ///
    ///     JellyfinPosterCard(item: item)
    ///         .onTapGesture { viewModel.play(item) }
    func play(_ displayItem: JellyfinDisplayItem) {
        guard let creds = credentials else {
            errorMessage = "Not connected to Jellyfin."
            showError    = true
            return
        }

        let jellyItem = displayItem.jellyfinItem

        if jellyItem.type == "Series" {
            // Fetch first episode then play
            Task { @MainActor in
                do {
                    let episodes = try await JellyfinClient.shared.episodes(seriesId: jellyItem.id)
                    guard let first = episodes.first else {
                        self.errorMessage = "\(jellyItem.name) has no playable episodes."
                        self.showError    = true
                        return
                    }
                    guard let url = first.streamURL(credentials: creds) else {
                        self.errorMessage = "Could not build a stream URL."
                        self.showError    = true
                        return
                    }
                    self.playerItem = PlayerItem(url: url, item: first)
                } catch {
                    self.errorMessage = error.localizedDescription
                    self.showError    = true
                }
            }
        } else {
            guard let url = jellyItem.streamURL(credentials: creds) else {
                errorMessage = "Could not build a stream URL for \(jellyItem.name)."
                showError    = true
                return
            }
            playerItem = PlayerItem(url: url, item: jellyItem)
        }
    }

    /// Plays a local file directly through VLC — no Jellyfin lookup, no
    /// stream URL resolution, no progress reporting. Use for finished
    /// downloads played offline.
    ///
    /// Wire from the downloads sheet:
    ///
    ///     JellyfinDownloadsView(onPlay: { url in viewModel.playLocalFile(url) })
    func playLocalFile(_ url: URL) {
        playerItem = PlayerItem(url: url, item: nil)
    }
}

// MARK: - Jellyfin stream tuning

extension VLCPlayerViewController {
    /// Jellyfin direct-plays the original file over HTTP (`static=true`), often at
    /// full remux bitrate. VLC's default 1 s network cache stutters on that, and the
    /// PiP shadow AVPlayer opens a second connection to the same stream.
    /// Call before the player is presented (PiP is set up in viewDidLoad).
    func configureForJellyfinStream() {
        enablesPiP   = false
        mediaOptions = [":network-caching=3000", ":http-reconnect"]
    }
}
