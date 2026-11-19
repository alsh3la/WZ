//
//  WeaponRosterStore.swift
//  Grim
//
//  Created by rs on 25/08/2026.
//


//
//  WeaponRosterStore.swift
//  Grim
//
//  `metaWeapons` (WeaponCategory.swift) is a hand-authored snapshot from
//  Jul 24, 2026 — it only knows about the 19 weapons that existed in the
//  meta that day. WeaponLoadoutService/WebBrowserLoadoutScanner scrape
//  live loadout data for whatever's actually in the current top 10, which
//  drifts over time (MPC-25 entering, others falling out) — but every
//  view that lists weapons or renders "View Loadout" reads `metaWeapons`
//  directly, so a scanned weapon with no static entry has nowhere to
//  attach and silently never appears. That's this bug.
//
//  This store is the fix: it publishes the static roster merged with a
//  synthesized `WeaponMeta` for any live-scanned slug that isn't already
//  covered, and overlays fresh attachments onto existing entries. Views
//  should read `WeaponRosterStore.shared.weapons` instead of the
//  `metaWeapons` constant.
//

import Foundation

@MainActor
final class WeaponRosterStore: ObservableObject {
    static let shared = WeaponRosterStore()

    @Published private(set) var weapons: [WeaponMeta] = metaWeapons

    /// "Season N" as read from wzstats by the last scan; nil until a scan
    /// has found one (or right after the cache is cleared).
    @Published private(set) var season: String?

    /// Kicks off immediately on first access to `.shared` — reads whatever's
    /// already on disk (cache or bundled fallback, via
    /// `WeaponLoadoutService.currentLoadouts()`, no network) so the merged
    /// roster is correct before any view appears, with no separate launch
    /// wiring required.
    private init() {
        Task { await refresh() }
    }

    /// Call after any scan completes (BackgroundRefreshScheduler's
    /// background handler, its foreground top-up, and the UI's manual
    /// "rescan now") so the roster reflects the latest cache immediately.
    func refresh() async {
        let loadouts = await WeaponLoadoutService.shared.currentLoadouts()
        let order = await WeaponLoadoutService.shared.currentRankOrder()
        season = await WeaponLoadoutService.shared.currentSeason()
        rebuild(loadouts: loadouts, order: order)
    }

    // MARK: - Merge

    private func rebuild(loadouts: [String: [WeaponAttachment]], order: [String]?) {
        var bySlug = Dictionary(uniqueKeysWithValues: metaWeapons.map { ($0.imageUrl, $0) })

        // Slugs the live scan knows about that the static snapshot never
        // heard of (new to the meta, e.g. MPC-25) — give them a real entry.
        // Only the current top 10 (`order`) counts as "live". The loadout
        // cache is merged across scans and keeps every slug that was ever
        // in a top 10, so using its keys here made the list grow forever
        // (33 weapons). Without any scan order yet, fall back to the cache keys.
        let liveSlugs = order.map(Set.init) ?? Set(loadouts.keys)
        for slug in liveSlugs where bySlug[slug] == nil {
            let rank = (order?.firstIndex(of: slug)).map { $0 + 1 } ?? (bySlug.count + 1)
            bySlug[slug] = Self.synthesize(slug: slug, attachments: loadouts[slug] ?? [], rank: rank)
        }

        // Overlay freshest scraped attachments onto every entry that has
        // them (static or synthesized) — the scan is always the newer data.
        for (slug, attachments) in loadouts where !attachments.isEmpty {
            bySlug[slug]?.attachments = attachments
        }

        weapons = bySlug.values.sorted { $0.rank < $1.rank }
    }

    /// Turns a scraped slug into a display name matching the convention
    /// already used by metaWeapons' hand-authored names — e.g. "mpc-25" ->
    /// "MPC-25" (not "Mpc 25"), "rev-46" -> "REV-46", "ds20-mirage" ->
    /// "DS20 Mirage", "ryden-45k" -> "Ryden 45K". A short (<=4 char)
    /// all-letter segment or any segment containing a digit is treated as
    /// a model code and fully uppercased; other segments are title-cased.
    /// Segments are rejoined with "-" when either side of the join is a
    /// bare number (mirrors "REV-46"/"MPC-25"), space otherwise.
    private static func displayName(forSlug slug: String) -> String {
        let rawSegments = slug.split(separator: "-").map(String.init)
        guard !rawSegments.isEmpty else { return slug }

        let cased = rawSegments.map { segment -> String in
            let looksLikeModelCode = segment.contains(where: { $0.isNumber })
                || (segment.count <= 4 && segment.allSatisfy { $0.isLetter })
            return looksLikeModelCode
                ? segment.uppercased()
                : segment.prefix(1).uppercased() + segment.dropFirst()
        }

        var name = cased[0]
        for index in 1..<cased.count {
            let prevIsNumeric = rawSegments[index - 1].allSatisfy { $0.isNumber }
            let currIsNumeric = rawSegments[index].allSatisfy { $0.isNumber }
            let separator = (prevIsNumeric || currIsNumeric) ? "-" : " "
            name += separator + cased[index]
        }
        return name
    }

    /// Best-effort WeaponMeta for a slug we only know from the live scan —
    /// no pick rate/K-D/win rate/category exist for it yet, so those are
    /// left at 0/"unknown" rather than guessed. `isNew` is forced true so
    /// UI that badges new entries picks it up without extra plumbing.
    private static func synthesize(slug: String, attachments: [WeaponAttachment], rank: Int) -> WeaponMeta {
        let name = Self.displayName(forSlug: slug)

        return WeaponMeta(
            rank: rank,
            name: name,
            category: "unknown",
            imageUrl: slug,
            pickRate: 0,
            kd: 0,
            winRate: 0,
            gamesPlayed: 0,
            tier: rank <= 10 ? .s : .a,
            attachments: attachments,
            trend: .stable,
            isNew: true
        )
    }
}
