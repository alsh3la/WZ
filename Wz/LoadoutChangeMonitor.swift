//
//  LoadoutChangeMonitor.swift
//  Grim
//
//  Watches the data WeaponLoadoutService produces for genuine meta
//  changes — a weapon's recommended build swapping an attachment, a
//  slot getting reassigned, or a weapon getting real loadout data for
//  the first time — and files one Inbox alert per weapon that actually
//  changed, so a meta shift caught by a background/foreground scan
//  doesn't just silently update the UI unnoticed.
//
//  This compares; it never scans. BackgroundRefreshScheduler calls it
//  after every successful scan, once for each mode the scan read. It's
//  cheap and safe to call repeatedly; a call where nothing changed since
//  last time is a no-op.
//
//  Design notes:
//    • `WeaponAttachment` isn't `Codable` (see WeaponLoadoutService's own
//      comment on that), so rather than persist attachments themselves,
//      this keeps a lightweight per-slug fingerprint ("slot: name" pairs,
//      sorted) — enough to detect a real change, Codable on its own.
//    • The very first time this runs (fresh install, or simply the first
//      launch after this feature shipped) there's no baseline to compare
//      against, and treating every weapon as "changed" at once would just
//      be inbox noise for "the app loaded data for the first time." That
//      first call silently establishes the baseline instead of alerting.
//    • Changes are also pushed as a local notification, not just filed in
//      the Inbox — the scans that matter most here are the opportunistic
//      background ones (BackgroundRefreshScheduler's BGAppRefreshTask),
//      which by definition happen while nobody's looking at the Inbox tab.
//      Call `requestNotificationPermissionIfNeeded()` once near app launch
//      so permission is already resolved by the time a background scan
//      might need it.
//

import Foundation
import UserNotifications

@MainActor
final class LoadoutChangeMonitor {
    static let shared = LoadoutChangeMonitor()

    private let defaults = UserDefaults.standard
    private func baselineKey(_ mode: MetaMode) -> String { Self.key("LoadoutChangeMonitor.baseline.v1", mode) }
    private func baselineEstablishedKey(_ mode: MetaMode) -> String { Self.key("LoadoutChangeMonitor.baselineEstablished.v1", mode) }
    private func rankBaselineKey(_ mode: MetaMode) -> String { Self.key("LoadoutChangeMonitor.rankBaseline.v1", mode) }
    private func rankBaselineEstablishedKey(_ mode: MetaMode) -> String { Self.key("LoadoutChangeMonitor.rankBaselineEstablished.v1", mode) }

    /// Resurgence keeps the keys it had before there was a second mode.
    private static func key(_ name: String, _ mode: MetaMode) -> String {
        mode == .resurgence ? name : "\(name).\(mode.rawValue)"
    }

    private var hasRequestedNotificationPermission = false

    private init() {}

    /// Call once, early — e.g. from the app's root view's `.task` — so
    /// permission is already resolved before the first background scan
    /// might need it. Safe to call more than once; only the first call
    /// (and only when the user has never been asked before) actually
    /// prompts, so this never re-prompts someone who said no.
    func requestNotificationPermissionIfNeeded() async {
        guard !hasRequestedNotificationPermission else { return }
        hasRequestedNotificationPermission = true

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    /// Compares `current` against the last-seen snapshot and files one
    /// Inbox alert (via `InboxStore.shared.addMetaAlert`) per weapon whose
    /// recommended build actually changed.
    ///
    /// - Parameters:
    ///   - current: latest loadouts, keyed by weapon slug (matches
    ///     `WeaponMeta.imageUrl`), from `WeaponLoadoutService.currentLoadouts`.
    ///   - weapons: used only to resolve a slug back to a display name and
    ///     tier for the alert text. Pass whatever list the slugs came from
    ///     (e.g. `metaWeapons`); a slug with no match still alerts, just
    ///     with the raw slug as its name.
    func check(_ mode: MetaMode, current: [String: [WeaponAttachment]], weapons: [WeaponMeta]) {
        let currentFingerprint = Self.fingerprint(of: current)

        guard let baseline = loadBaseline(mode) else {
            saveBaseline(currentFingerprint, mode)
            return
        }

        guard currentFingerprint != baseline else {
            // Fast path: nothing changed anywhere, skip the per-slug walk.
            return
        }

        let nameLookup = Dictionary(uniqueKeysWithValues: weapons.map { ($0.imageUrl, $0) })
        var changes: [(title: String, message: String)] = []

        for (slug, attachmentSummary) in currentFingerprint where attachmentSummary != baseline[slug] {
            let weapon = nameLookup[slug]
            let displayName = weapon?.name ?? slug

            if baseline[slug] == nil {
                changes.append((
                    title: "New Loadout: \(displayName)",
                    message: "A recommended \(mode.title) build is now available for \(displayName)."
                ))
            } else {
                let tierNote = weapon.map { " · \($0.tier.rawValue)-Tier" } ?? ""
                changes.append((
                    title: "Meta Update: \(displayName)",
                    message: "The recommended \(mode.title) loadout for \(displayName) just changed\(tierNote)."
                ))
            }
        }

        for change in changes {
            InboxStore.shared.addMetaAlert(title: change.title, message: change.message)
        }

        notifyIfAuthorized(changes: changes)
        saveBaseline(currentFingerprint, mode)
    }

    // MARK: - Reset

    /// Forgets both baselines so the next `check` / `checkRankChanges`
    /// call silently re-establishes them instead of alerting. Call after
    /// clearing the loadout cache, otherwise the first rescan would diff
    /// against the old (possibly garbled) data and file a burst of
    /// "Meta Update" alerts.
    func resetBaselines() {
        for mode in MetaMode.allCases {
            for key in [baselineKey(mode), baselineEstablishedKey(mode), rankBaselineKey(mode), rankBaselineEstablishedKey(mode)] {
                defaults.removeObject(forKey: key)
            }
        }
    }

    // MARK: - Rank order changes

    /// Compares `current` (live top-10 slugs in rank order, from
    /// `WeaponLoadoutService.currentRankOrder()` / a scan's `order`) against
    /// the last-seen order and files one Inbox alert per weapon that entered
    /// the top 10, dropped out of it, or moved within it. Same first-call
    /// baseline-only behavior as `check(current:weapons:)` — no alerts on
    /// the very first run.
    ///
    /// - Parameters:
    ///   - current: live top-10 slugs, rank order. An empty array (a failed
    ///     scan) is treated as "no signal" and ignored rather than as
    ///     everything dropping out.
    ///   - weapons: used only to resolve a slug back to a display name.
    func checkRankChanges(_ mode: MetaMode, current: [String], weapons: [WeaponMeta]) {
        guard !current.isEmpty else { return }

        guard let baseline = loadRankBaseline(mode) else {
            saveRankBaseline(current, mode)
            return
        }

        guard current != baseline else {
            return
        }

        let nameLookup = Dictionary(uniqueKeysWithValues: weapons.map { ($0.imageUrl, $0) })
        let baselinePositions = Dictionary(uniqueKeysWithValues: baseline.enumerated().map { ($1, $0) })
        var changes: [(title: String, message: String)] = []

        for (index, slug) in current.enumerated() {
            let displayName = nameLookup[slug]?.name ?? slug

            guard let previousIndex = baselinePositions[slug] else {
                changes.append((
                    title: "New in Top 10: \(displayName)",
                    message: "\(displayName) just entered the \(mode.title) top 10 at #\(index + 1)."
                ))
                continue
            }

            if previousIndex != index {
                let direction = index < previousIndex ? "up" : "down"
                changes.append((
                    title: "Rank Change: \(displayName)",
                    message: "\(displayName) moved \(direction) to #\(index + 1) in \(mode.title) (was #\(previousIndex + 1))."
                ))
            }
        }

        let currentSlugs = Set(current)
        for slug in baseline where !currentSlugs.contains(slug) {
            let displayName = nameLookup[slug]?.name ?? slug
            changes.append((
                title: "Dropped From Top 10: \(displayName)",
                message: "\(displayName) fell out of the \(mode.title) top 10."
            ))
        }

        for change in changes {
            InboxStore.shared.addMetaAlert(title: change.title, message: change.message)
        }

        notifyIfAuthorized(changes: changes)
        saveRankBaseline(current, mode)
    }

    // MARK: - Local notification

    /// Pushes a local notification for whatever `check()` just found —
    /// the specific change if it was just one weapon, or a consolidated
    /// summary if several changed in the same scan (so a big scan result
    /// doesn't fire a burst of individual notifications). Silently does
    /// nothing if the user hasn't granted permission — the Inbox alert
    /// filed above is the reliable, always-happens record either way.
    private func notifyIfAuthorized(changes: [(title: String, message: String)]) {
        guard !changes.isEmpty else { return }

        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                return
            }

            let content = UNMutableNotificationContent()
            if let only = changes.first, changes.count == 1 {
                content.title = only.title
                content.body = only.message
            } else {
                content.title = "Meta Update"
                content.body = "\(changes.count) weapon changes — check the Inbox for details."
            }
            content.sound = .default

            // trigger: nil delivers as soon as possible, including from
            // within a BGAppRefreshTask's execution window.
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            try? await center.add(request)
        }
    }

    // MARK: - Fingerprinting

    /// Per-slug, order-independent summary of attachments — used purely for
    /// equality checks. `["Muzzle: Monolithic Suppressor", "Barrel: ..."]`,
    /// sorted so a scan that returns the same attachments in a different
    /// order doesn't register as a change.
    private static func fingerprint(of loadouts: [String: [WeaponAttachment]]) -> [String: [String]] {
        loadouts.mapValues { attachments in
            attachments.map { "\($0.slot): \($0.name)" }.sorted()
        }
    }

    // MARK: - Baseline persistence

    private func loadBaseline(_ mode: MetaMode) -> [String: [String]]? {
        guard
            defaults.bool(forKey: baselineEstablishedKey(mode)),
            let data = defaults.data(forKey: baselineKey(mode)),
            let decoded = try? JSONDecoder().decode([String: [String]].self, from: data)
        else {
            // Covers both "never run before" and "stored data is somehow
            // corrupt" — either way, re-establishing silently is safer
            // than risking a false alert storm off bad data.
            return nil
        }
        return decoded
    }

    private func saveBaseline(_ fingerprint: [String: [String]], _ mode: MetaMode) {
        guard let data = try? JSONEncoder().encode(fingerprint) else { return }
        defaults.set(data, forKey: baselineKey(mode))
        defaults.set(true, forKey: baselineEstablishedKey(mode))
    }

    private func loadRankBaseline(_ mode: MetaMode) -> [String]? {
        guard
            defaults.bool(forKey: rankBaselineEstablishedKey(mode)),
            let data = defaults.data(forKey: rankBaselineKey(mode)),
            let decoded = try? JSONDecoder().decode([String].self, from: data)
        else {
            return nil
        }
        return decoded
    }

    private func saveRankBaseline(_ order: [String], _ mode: MetaMode) {
        guard let data = try? JSONEncoder().encode(order) else { return }
        defaults.set(data, forKey: rankBaselineKey(mode))
        defaults.set(true, forKey: rankBaselineEstablishedKey(mode))
    }
}
