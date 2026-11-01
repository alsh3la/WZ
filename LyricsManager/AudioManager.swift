//
//  AudioManager.swift
//  Grim
//
//  Created by rs on 25/07/2026.
//


//
//  AudioManager.swift
//  LyricsCorrector
//

import AVFoundation
import SwiftUI
import Combine

enum AudioStatusKey {
    case idle, ready, failed, paused, playing
}

@MainActor
final class AudioManager: ObservableObject {
    @Published var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var statusKey: AudioStatusKey = .idle

    /// Localized status text for the currently selected app language.
    func statusText(_ language: AppLanguage) -> String {
        switch statusKey {
        case .idle: return L.t("status_idle", language)
        case .ready: return L.t("status_ready", language)
        case .failed: return L.t("status_failed", language)
        case .paused: return L.t("status_paused", language)
        case .playing: return L.t("status_playing", language)
        }
    }

    /// File currently loaded into the player (used by the lyrics embedder).
    private(set) var loadedURL: URL?

    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var displayLink: CADisplayLink?

    func loadAudio(from url: URL) {
        stop()
        loadedURL = url
        do {
            try configureAudioSession()
            player = try AVAudioPlayer(contentsOf: url)
            player?.prepareToPlay()
            duration = player?.duration ?? 0
            statusKey = .ready
        } catch {
            statusKey = .failed
        }
    }

    /// Sets the session to `.playback` so audio plays even if the
    /// hardware mute switch is on or the phone is in silent mode,
    /// and activates it so playback actually routes to the speaker.
    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [])
        try session.setActive(true, options: [])
    }

    func togglePlayPause() {
        guard let player = player else { return }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            statusKey = .paused
        } else {
            player.play()
            isPlaying = true
            statusKey = .playing
            startDisplayLink()
        }
    }

    func seek(to time: TimeInterval) {
        player?.currentTime = max(0, min(time, duration))
        currentTime = player?.currentTime ?? 0
    }

    func skip(seconds: Double) {
        seek(to: currentTime + seconds)
    }

    func stop() {
        loadedURL = nil
        player?.stop()
        player = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        statusKey = .idle
        stopDisplayLink()
    }

    func seekToProgress(_ progress: Double) {
        seek(to: progress * duration)
    }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return currentTime / duration
    }

    // High-frequency update using CADisplayLink
    private func startDisplayLink() {
        stopDisplayLink()
        displayLink = CADisplayLink(target: DisplayLinkTarget { [weak self] in
            guard let self = self else { return }
            let newTime = self.player?.currentTime ?? 0
            if newTime != self.currentTime {
                self.currentTime = newTime
            }
            if let p = self.player, !p.isPlaying {
                self.isPlaying = false
                self.statusKey = .paused
                self.stopDisplayLink()
            }
        }, selector: #selector(DisplayLinkTarget.step))
        displayLink?.add(to: .main, forMode: .common)
        displayLink?.preferredFramesPerSecond = 30
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }
}

// CADisplayLink helper target
private class DisplayLinkTarget: NSObject {
    let callback: () -> Void
    init(callback: @escaping () -> Void) { self.callback = callback }
    @objc func step() { callback() }
}
