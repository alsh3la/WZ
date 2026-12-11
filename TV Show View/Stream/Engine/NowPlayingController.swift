//
//  NowPlayingController.swift
//  Grim
//
//  Created by rs on 21/11/2026.
//


//
//  NowPlayingController.swift
//  Grim
//
//  Lock screen / Control Center / headphone controls for the stream player.
//  Play, pause, ±10 s, scrub and Next episode work while the app is in the background,
//  so a stream can be resumed without reopening Grim. Driven by PlaybackEngine (attach + update).
//

import MediaPlayer
import UIKit

@MainActor
final class NowPlayingController {
    static let shared = NowPlayingController()

    private weak var engine: PlaybackEngine?
    private var registered = false

    // What was last published (iOS extrapolates the clock itself from the rate, so only changes are pushed).
    private var lastID: String?
    private var lastPlaying = false
    private var lastDuration: TimeInterval = -1
    private var lastPosition: TimeInterval = 0
    private var lastRate: Float = 1
    private var lastStamp = Date.distantPast

    private static let skipInterval: Double = 10

    private init() {}

    /// Call once (PlaybackEngine.init does it).
    func attach(_ engine: PlaybackEngine) {
        self.engine = engine
        guard !registered else { return }
        registered = true

        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.perform { $0.resume() } ?? .commandFailed }
        }
        c.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.perform { $0.pause() } ?? .commandFailed }
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.perform { $0.togglePlayPause() } ?? .commandFailed }
        }
        c.skipForwardCommand.preferredIntervals = [NSNumber(value: Self.skipInterval)]
        c.skipForwardCommand.addTarget { [weak self] event in
            let step = (event as? MPSkipIntervalCommandEvent)?.interval ?? Self.skipInterval
            return MainActor.assumeIsolated { self?.perform { $0.skip(by: step) } ?? .commandFailed }
        }
        c.skipBackwardCommand.preferredIntervals = [NSNumber(value: Self.skipInterval)]
        c.skipBackwardCommand.addTarget { [weak self] event in
            let step = (event as? MPSkipIntervalCommandEvent)?.interval ?? Self.skipInterval
            return MainActor.assumeIsolated { self?.perform { $0.skip(by: -step) } ?? .commandFailed }
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let time = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            return MainActor.assumeIsolated { self?.perform { $0.seek(to: time) } ?? .commandFailed }
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                self?.perform { e in
                    guard e.nextEpisode != nil else { return }
                    e.playNext()
                } ?? .commandFailed
            }
        }
        c.previousTrackCommand.isEnabled = false
        c.nextTrackCommand.isEnabled = false
    }

    private func perform(_ action: (PlaybackEngine) -> Void) -> MPRemoteCommandHandlerStatus {
        guard let e = engine, e.episode != nil else { return .noActionableNowPlayingItem }
        action(e)
        update(e, force: true)
        return .success
    }

    /// Cheap to call every tick: publishes only when something a viewer would notice changed.
    func update(_ e: PlaybackEngine, force: Bool = false) {
        guard let ep = e.episode else { clear(); return }
        let playing = e.player.isPlaying
        let pos = e.position
        let expected = lastPosition + (lastPlaying ? Date().timeIntervalSince(lastStamp) * Double(lastRate) : 0)
        let changed = force || ep.id != lastID || playing != lastPlaying || e.rate != lastRate
            || abs(e.duration - lastDuration) > 1 || abs(pos - expected) > 2
        guard changed else { return }

        var info: [String: Any] = [:]
        let show = e.titleHint.isEmpty ? nil : e.titleHint
        if ep.id != ep.mediaID {
            info[MPMediaItemPropertyTitle] = ep.title
            if let show { info[MPMediaItemPropertyArtist] = show }
            info[MPMediaItemPropertyAlbumTitle] = "S\(ep.season) · E\(ep.number)"
        } else {
            info[MPMediaItemPropertyTitle] = show ?? ep.title
        }
        if e.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = e.duration }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = pos
        info[MPNowPlayingInfoPropertyPlaybackRate] = playing ? Double(e.rate) : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.video.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = e.nextEpisode != nil

        lastID = ep.id
        lastPlaying = playing
        lastDuration = e.duration
        lastPosition = pos
        lastRate = e.rate
        lastStamp = Date()
    }

    /// Player closed: remove the lock screen card.
    func clear() {
        guard lastID != nil else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = false
        lastID = nil
        lastPlaying = false
        lastDuration = -1
    }
}