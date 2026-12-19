//
//  GrimLiveActivityCenter.swift
//  Grim (app target only)
//
//  Shows Drop transfers and downloads (browser + Jellyfin) as Live Activities:
//  Lock Screen + Dynamic Island. One activity per source, started only when something runs
//  for more than a second (tiny files don't flash), updated at most once a second, and ended
//  a few seconds after the last item finishes. The UI is GrimWidget/GrimTransferLiveActivity.swift.
//
//  iOS only lets an app start a Live Activity while it's in front; if that fails the transfer
//  just carries on without one. The person can turn them off in Settings › Grim › Live Activities.
// RS

import Foundation
import ActivityKit
import Combine

@MainActor
final class GrimLiveActivityCenter {
    static let shared = GrimLiveActivityCenter()

    private typealias Source = GrimTransferAttributes.Source
    private typealias State = GrimTransferAttributes.ContentState

    private struct Item {
        let id: String
        let name: String
        let fraction: Double
        let sending: Bool
        let peer: String?
    }

    private struct Track {
        var activity: Activity<GrimTransferAttributes>?
        var firstActiveAt: Date?
        var lastPushed: State?
        var lastPushAt: Date = .distantPast
        /// Ids seen active since the activity began, to count done / failed at the end.
        var seen: Set<String> = []
    }

    private var tracks: [Source: Track] = [:]
    private var cancellables = Set<AnyCancellable>()
    private weak var browserEngine: MultipartDownloadEngine?
    private var downloadTimer: Timer?
    private var started = false

    private init() {}

    /// Call once the main view is up. `browserEngine` is the Browser tab's download engine.
    func start(browserEngine: MultipartDownloadEngine) {
        self.browserEngine = browserEngine
        guard !started else { return }
        started = true

        // Activities left over from a previous run (app was closed mid-transfer).
        for activity in Activity<GrimTransferAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }

        DropSession.shared.$transfers
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshDrop() }
            .store(in: &cancellables)
        JellyfinDownloadManager.shared.$downloads
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshDownloads() }
            .store(in: &cancellables)
        browserEngine.$downloads
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshDownloads() }
            .store(in: &cancellables)
    }

    // MARK: Drop

    private func refreshDrop() {
        let transfers = DropSession.shared.transfers
        let active = transfers.filter { $0.state == .active }.map {
            Item(id: $0.id.uuidString, name: $0.name, fraction: $0.fraction,
                 sending: $0.direction == .sending, peer: $0.peer)
        }
        var failed: Set<String> = []
        var completed: Set<String> = []
        for t in transfers {
            switch t.state {
            case .done: completed.insert(t.id.uuidString)
            case .failed: failed.insert(t.id.uuidString)
            case .active: break
            }
        }
        apply(.drop, active: active, completedIDs: completed, failedIDs: failed)
    }

    // MARK: Downloads (browser engine + Jellyfin)

    private func refreshDownloads() {
        var active: [Item] = []
        var failed: Set<String> = []
        var completed: Set<String> = []

        for d in browserEngine?.downloads ?? [] {
            let id = d.id.uuidString
            switch d.state {
            case .probing, .downloading, .unsupportedFallback:
                active.append(Item(id: id, name: d.suggestedFilename, fraction: d.progress, sending: false, peer: nil))
            case .failed:
                failed.insert(id)
            case .completed:
                completed.insert(id)
            case .paused:
                break
            }
        }
        for d in JellyfinDownloadManager.shared.downloads.values {
            let id = "jf-" + d.id
            switch d.state {
            case .queued:
                active.append(Item(id: id, name: d.name, fraction: 0, sending: false, peer: nil))
            case .downloading(let progress):
                active.append(Item(id: id, name: d.name, fraction: progress, sending: false, peer: nil))
            case .failed:
                failed.insert(id)
            case .done:
                completed.insert(id)
            }
        }

        apply(.download, active: active, completedIDs: completed, failedIDs: failed)

        // Byte progress isn't published by the engine, so poll once a second while something runs.
        if active.isEmpty {
            downloadTimer?.invalidate()
            downloadTimer = nil
        } else if downloadTimer == nil {
            downloadTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshDownloads() }
            }
        }
    }

    // MARK: Shared

    private func apply(_ source: Source, active: [Item], completedIDs: Set<String>, failedIDs: Set<String>) {
        var track = tracks[source] ?? Track()
        let now = Date()

        guard let first = active.first else {
            // Nothing running: finish the activity (if one was shown).
            if let activity = track.activity {
                let failedCount = track.seen.intersection(failedIDs).count
                let doneCount = track.seen.intersection(completedIDs).count
                if failedCount == 0 && doneCount == 0 {
                    // Paused or cancelled: nothing to report.
                    Task { await activity.end(nil, dismissalPolicy: .immediate) }
                } else {
                    let final = finalState(source, done: doneCount, failed: failedCount, last: track.lastPushed)
                    Task {
                        await activity.end(ActivityContent(state: final, staleDate: nil),
                                           dismissalPolicy: .after(Date().addingTimeInterval(6)))
                    }
                }
            }
            tracks[source] = nil
            return
        }

        track.seen.formUnion(active.map(\.id))
        if track.firstActiveAt == nil { track.firstActiveAt = now }

        let fraction = active.map { $0.fraction.isFinite ? min(max($0.fraction, 0), 1) : 0 }
            .reduce(0, +) / Double(active.count)
        let state = State(title: first.name,
                          detail: detail(source, first: first, count: active.count),
                          fraction: fraction,
                          activeCount: active.count,
                          phase: .active,
                          sending: first.sending)

        if let activity = track.activity {
            let changed = track.lastPushed.map {
                $0.title != state.title || $0.activeCount != state.activeCount
                    || abs($0.fraction - state.fraction) >= 0.01
            } ?? true
            if changed, now.timeIntervalSince(track.lastPushAt) >= 1 {
                track.lastPushed = state
                track.lastPushAt = now
                Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
            }
        } else if let since = track.firstActiveAt, now.timeIntervalSince(since) >= 1,
                  ActivityAuthorizationInfo().areActivitiesEnabled {
            do {
                track.activity = try Activity.request(attributes: GrimTransferAttributes(source: source),
                                                      content: ActivityContent(state: state, staleDate: nil),
                                                      pushType: nil)
                track.lastPushed = state
                track.lastPushAt = now
            } catch {
                // Not in front, or the person turned Live Activities off: carry on without one.
            }
        }
        tracks[source] = track
    }

    private func detail(_ source: Source, first: Item, count: Int) -> String {
        let more = count > 1 ? " · \(count - 1) more" : ""
        switch source {
        case .drop:
            let peer = first.peer ?? "device"
            return (first.sending ? "to \(peer)" : "from \(peer)") + more
        case .download:
            return count > 1 ? "\(count) downloads" : "Downloading"
        }
    }

    private func finalState(_ source: Source, done: Int, failed: Int, last: State?) -> State {
        let noun = source == .drop ? "file" : "download"
        let title: String
        let detail: String
        if failed > 0 {
            title = failed == 1 && done == 0 ? (last?.title ?? "1 \(noun)") : "\(failed) \(noun)\(failed == 1 ? "" : "s") failed"
            detail = done > 0 ? "\(done) finished" : "Didn't finish"
        } else {
            title = done == 1 ? (last?.title ?? "1 \(noun)") : "\(done) \(noun)s"
            detail = source == .drop ? (last?.sending == true ? "Sent" : "Received") : "Downloaded"
        }
        return State(title: title, detail: detail, fraction: 1, activeCount: 0,
                     phase: failed > 0 ? .failed : .done, sending: last?.sending ?? false)
    }
}
