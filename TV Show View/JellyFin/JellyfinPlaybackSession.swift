//
//  JellyfinPlaybackSession.swift
//  RS Infinity
//
//  One Jellyfin playback, from open to close. Every Jellyfin player goes through this,
//  so resume and reporting live in one place instead of in each presenter.
//
//  • Starts at the server's resume point, fetched fresh so progress made on another
//    device counts. The player also keeps a local one under "jf_<itemId>", which no
//    longer changes when the login token (part of the stream URL) does.
//  • Reports Playing → Progress (every 10 s, on pause and after a seek) → Stopped,
//    all under one PlaySessionId, with the player's real position in ticks.
//  • A dropped connection is not "finished": the player reconnects, and the final
//    Stopped report carries the true position, so Jellyfin keeps the resume point.
//  • A failed progress report is simply retried on the next tick. The final Stopped
//    report retries with backoff and, if the server is still unreachable, is queued
//    and delivered the next time a Jellyfin playback starts.
//

import UIKit

final class JellyfinPlaybackSession {

    let item: JellyfinItem
    let playSessionId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()

    /// Main thread, after the Stopped report was delivered (or queued for later).
    var onEnded: (() -> Void)?

    private var startReported = false
    private var positionTicks: Int64 = 0
    private var ended = false
    private var progressInFlight = false

    init(item: JellyfinItem) {
        self.item = item
    }

    // MARK: Before the player opens

    private struct Prepared { let resumeTicks: Int64?; let bitrate: Int? }
    private static var prepared: [String: Prepared] = [:]      // main thread only

    /// Fetches the resume point and the file's bitrate before the player opens (gives up
    /// after 3 s), so playback starts at the right place with a read-ahead buffer sized
    /// for this file. Call it, then create the player and `attach`.
    static func prepare(_ item: JellyfinItem) async {
        let fetch   = Task { await JellyfinClient.shared.playbackInfo(itemId: item.id) }
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            fetch.cancel()
        }
        let info = await fetch.value
        timeout.cancel()
        await MainActor.run {
            prepared[item.id] = Prepared(resumeTicks: info?.resumeTicks, bitrate: info?.bitrate)
        }
    }

    /// Wires the player. The player keeps this session alive until it closes.
    func attach(to player: VLCPlayerViewController) {
        let info = Self.prepared.removeValue(forKey: item.id)
        player.configureForJellyfinStream(bitrate: info?.bitrate)
        player.resumeIdentifier = "jf_\(item.id)"
        if let t = info?.resumeTicks ?? item.playbackPositionTicks, t > 0 {
            player.startAtMs = t / 10_000
            positionTicks = t
        }
        player.playbackOwner = self

        player.onPlaybackTime = { [weak self] ms, _, paused in
            self?.progress(ms: ms, paused: paused)
        }
        player.onPlaybackSessionEnded = { [weak self] ms, _, finished in
            self?.stop(ms: ms, finished: finished)
        }

        let needsResume = info == nil        // not prepared: fetch the resume point now
        Task { @MainActor [weak self, weak player] in
            await JellyfinClient.shared.flushPendingReports()
            guard let self else { return }
            if needsResume, let ticks = await JellyfinClient.shared.playbackInfo(itemId: self.item.id)?.resumeTicks {
                player?.startAtMs = ticks / 10_000
                if self.positionTicks == 0 { self.positionTicks = ticks }
            }
            await self.sendStart()
        }
    }

    // MARK: Reports

    private func progress(ms: Int64, paused: Bool) {
        guard !ended else { return }
        positionTicks = max(0, ms) * 10_000
        let ticks = positionTicks
        Task { @MainActor [weak self] in
            guard let self, !self.ended, !self.progressInFlight else { return }
            self.progressInFlight = true
            if !self.startReported { await self.sendStart() }
            _ = await JellyfinClient.shared.sendPlaybackReport(
                path: "Progress",
                body: self.body(ticks: ticks, extra: [
                    "IsPaused": paused,
                    "EventName": paused ? "Pause" : "TimeUpdate",
                    "CanSeek": true,
                    "PlayMethod": "DirectPlay",
                ]))
            self.progressInFlight = false
        }
    }

    @MainActor
    private func sendStart() async {
        guard !startReported else { return }
        startReported = await JellyfinClient.shared.sendPlaybackReport(
            path: "Playing",
            body: body(ticks: positionTicks, extra: [
                "CanSeek": true,
                "IsPaused": false,
                "PlayMethod": "DirectPlay",
            ]))
    }

    private func stop(ms: Int64, finished: Bool) {
        guard !ended else { return }
        ended = true
        var ticks = max(0, ms) * 10_000
        if finished, let runtime = item.runtimeTicks { ticks = max(ticks, runtime) }
        let stopBody = body(ticks: ticks, extra: [:])

        // Holds `self` on purpose: the player (our owner) is closing, finish the report first.
        Task { @MainActor in
            var delivered = false
            for delay in [0, 2, 5, 10] as [UInt64] {
                if delay > 0 { try? await Task.sleep(nanoseconds: delay * 1_000_000_000) }
                if await JellyfinClient.shared.sendPlaybackReport(path: "Stopped", body: stopBody) {
                    delivered = true
                    break
                }
            }
            if !delivered { JellyfinClient.shared.queuePendingReport(path: "Stopped", body: stopBody) }
            self.onEnded?()
        }
    }

    private func body(ticks: Int64, extra: [String: Any]) -> [String: Any] {
        var b: [String: Any] = [
            "ItemId": item.id,
            "PlaySessionId": playSessionId,
            "PositionTicks": ticks,
        ]
        for (k, v) in extra { b[k] = v }
        return b
    }
}
