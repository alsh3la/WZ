//
//  BackgroundRefreshScheduler.swift
//  Grim
//
//  Created by rs on 25/07/2026.
//


//
//  BackgroundRefreshScheduler.swift
//  Grim
//
//  Wires WeaponLoadoutService.refreshInBackground() to iOS's background
//  task scheduler, plus a foreground top-up on every launch/foreground
//  since BGAppRefreshTask execution is opportunistic — iOS decides if and
//  when it actually runs, based on usage patterns, battery, etc. Don't
//  treat it as a guarantee; the foreground call is what keeps data fresh
//  in practice, the background task is a bonus when iOS grants it.
//

import Foundation
import BackgroundTasks

@MainActor
final class BackgroundRefreshScheduler {
    static let shared = BackgroundRefreshScheduler()

    /// Must exactly match the string in Info.plist's
    /// BGTaskSchedulerPermittedIdentifiers array.
    private let taskIdentifier = "com.RS.Grim.refreshLoadouts"

    /// Don't scan more often than this even if iOS is willing to grant
    /// the background task more frequently — wzstats.gg doesn't need
    /// every install hitting it multiple times an hour, and the data
    /// doesn't change that often either.
    private let minimumRefreshInterval: TimeInterval = 6 * 60 * 60 // 6 hours

    private let lastRefreshDefaultsKey = "WeaponLoadoutService.lastScanDate"

    /// Last time a scan was *attempted* (success or not), and how long to
    /// wait before the foreground top-up retries after a failed attempt.
    /// Keeps an offline / wzstats-down state from launching a scan on
    /// every single view appearance.
    private let lastAttemptDefaultsKey = "WeaponLoadoutService.lastScanAttemptDate"
    private let failureRetryInterval: TimeInterval = 15 * 60 // 15 minutes

    private init() {}

    // MARK: - Registration (call once, at app launch, before didFinishLaunching returns)

    func registerTask() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: taskIdentifier,
            using: nil
        ) { [weak self] task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            // The handler runs on a background queue; `handle` is main-actor isolated.
            Task { @MainActor in self?.handle(refreshTask) }
        }
    }

    // MARK: - Scheduling the next opportunistic run

    /// Call after registerTask(), and again each time a scan (background
    /// or foreground) completes, to queue up the next opportunistic slot.
    func scheduleNextRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        // Small random jitter so installs don't all request the same
        // instant — avoids a synchronized herd hitting wzstats together
        // if enough users happen to open the app around the same time.
        let jitter = Double.random(in: 0...900) // 0–15 min
        request.earliestBeginDate = Date(timeIntervalSinceNow: minimumRefreshInterval + jitter)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Common causes: not running on a real device with the
            // capability enabled, or called before registerTask(), or
            // (rare) too many pending requests already queued.
        }
    }

    // MARK: - Background task handler

    private func handle(_ task: BGAppRefreshTask) {
        // Always queue the next attempt before doing anything else, so a
        // crash or early termination this round doesn't strand us
        // without a next scheduled run.
        scheduleNextRefresh()

        let work = Task { @MainActor in
            markAttempted()
            let outcome = await WeaponLoadoutService.shared.scanNow()
            if outcome.succeeded {
                let order = await WeaponLoadoutService.shared.currentRankOrder() ?? []
                // This is the one path that runs while the app is genuinely
                // closed, not just backgrounded momentarily — the exact case
                // the local notification in LoadoutChangeMonitor exists for.
                LoadoutChangeMonitor.shared.check(current: outcome.loadouts, weapons: metaWeapons)
                LoadoutChangeMonitor.shared.checkRankChanges(current: order, weapons: metaWeapons)
            }
            await WeaponRosterStore.shared.refresh()
            // After expiry iOS has already been told we're done: don't stamp the
            // refresh as complete, start more work, or complete the task twice.
            guard !Task.isCancelled else { return }
            // A failed scan must not start the 6h throttle.
            if outcome.succeeded { markRefreshed() }
            // Google Drive auto sync (self-gated: toggle on, signed in, 24 h elapsed).
            await DriveSyncEngine.shared.autoSyncIfDue()
            if !Task.isCancelled { task.setTaskCompleted(success: outcome.succeeded) }
        }

        task.expirationHandler = {
            work.cancel()
            task.setTaskCompleted(success: false)
        }
    }

    // MARK: - Foreground top-up

    /// Call from your root view's `.task` (or scenePhase == .active).
    /// Skips the network entirely if a scan already ran recently — this
    /// is a top-up for when the background task hasn't fired yet (e.g.
    /// right after install), not a full refresh on every single open.
    func refreshOnForegroundIfNeeded() async {
        if let last = UserDefaults.standard.object(forKey: lastRefreshDefaultsKey) as? Date,
           Date().timeIntervalSince(last) < minimumRefreshInterval {
            return
        }
        // Last scan failed (or never succeeded): back off briefly instead of
        // rescanning on every foreground.
        if let attempt = UserDefaults.standard.object(forKey: lastAttemptDefaultsKey) as? Date,
           Date().timeIntervalSince(attempt) < failureRetryInterval {
            return
        }
        markAttempted()
        let outcome = await WeaponLoadoutService.shared.scanNow()
        if outcome.succeeded {
            let order = await WeaponLoadoutService.shared.currentRankOrder() ?? []
            LoadoutChangeMonitor.shared.check(current: outcome.loadouts, weapons: metaWeapons)
            LoadoutChangeMonitor.shared.checkRankChanges(current: order, weapons: metaWeapons)
        }
        await WeaponRosterStore.shared.refresh()
        // Only a successful scan starts the 6h throttle.
        if outcome.succeeded { markRefreshed() }
    }

    private func markRefreshed() {
        UserDefaults.standard.set(Date(), forKey: lastRefreshDefaultsKey)
    }

    private func markAttempted() {
        UserDefaults.standard.set(Date(), forKey: lastAttemptDefaultsKey)
    }

    // MARK: - Last-refresh timestamp (for UI display)

    /// When any scan — background task, foreground top-up, or a manual
    /// unthrottled scan via `markManualRefresh()` — last completed on this
    /// device. `nil` if that has never happened, which callers should show
    /// distinctly (e.g. "Never") rather than defaulting to "just now".
    var lastRefreshDate: Date? {
        UserDefaults.standard.object(forKey: lastRefreshDefaultsKey) as? Date
    }

    /// Call after a manual scan that bypassed `refreshOnForegroundIfNeeded()`
    /// (e.g. the UI's unthrottled "rescan now" button), so `lastRefreshDate`
    /// and the 6h throttle both reflect that a scan just happened — without
    /// this, the very next foreground open would immediately rescan again.
    func markManualRefresh() {
        Task { await WeaponRosterStore.shared.refresh() }
        markRefreshed()
    }
}
