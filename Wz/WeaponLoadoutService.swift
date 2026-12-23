//
//  WeaponLoadoutService.swift
//  Grim
//
//  Created by rs on 25/07/2026.
//


//
//  WeaponLoadoutService.swift
//  Grim
//
//  Data flow, in order of preference:
//    1. currentLoadouts() — called from the view's `.task`. Reads the
//       on-disk cache if present, else the bundled snapshot. NEVER hits
//       the network itself, so opening the app is instant regardless of
//       connectivity.
//    2. scanNow() — does the actual work: drives WebBrowserLoadoutScanner
//       to rescan both modes' live top 10 from wzstats.gg, saving each
//       weapon as it's read. Called from three places, all through
//       BackgroundRefreshScheduler.swift:
//         a. the BGAppRefreshTask handler, opportunistically, iOS-scheduled
//         b. whenever Grim opens or comes back to the front (6h apart),
//            since (a) alone isn't reliable enough to depend on
//         c. "Rescan Now" on the weapons page
//

import Foundation

actor WeaponLoadoutService {
    static let shared = WeaponLoadoutService()

    private static func cacheFile(_ name: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
    }

    /// Resurgence keeps the names it had before there was a second mode.
    private func loadoutsURL(_ mode: MetaMode) -> URL {
        Self.cacheFile(mode == .resurgence ? "loadouts_scanned.json" : "loadouts_scanned_\(mode.rawValue).json")
    }

    /// Live top-10 slugs in rank order, as last discovered by a scan.
    /// Kept separate from the loadouts since it's replaced wholesale on
    /// every successful scan (unlike attachments, which merge), and has
    /// nothing to do with weapons outside the current top 10.
    private func orderURL(_ mode: MetaMode) -> URL {
        Self.cacheFile(mode == .resurgence ? "loadouts_rank_order.json" : "loadouts_rank_order_\(mode.rawValue).json")
    }

    /// slug -> weapon class, and slug -> when its page was last read.
    private let classesURL = WeaponLoadoutService.cacheFile("loadouts_classes.json")
    private let scanDatesURL = WeaponLoadoutService.cacheFile("loadouts_scan_dates.json")

    /// The scan that's running, so a second request joins it.
    private var running: Task<ScanOutcome, Never>?

    /// Current season label ("Season 1") as last read by a scan.
    private let seasonCacheURL: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("loadouts_season.txt")
    }()

    /// Season label from the last scan that found one; nil before that.
    func currentSeason() -> String? {
        try? String(contentsOf: seasonCacheURL, encoding: .utf8)
    }

    // MARK: - Cache reset

    /// Deletes the scanned-loadout cache and the rank-order cache. After
    /// this, `currentLoadouts()` falls back to the bundled snapshot and
    /// `currentRankOrder()` returns nil until the next successful scan.
    /// Use to recover from bad data persisted by an earlier parser bug.
    func clearCache() {
        let files = MetaMode.allCases.flatMap { [loadoutsURL($0), orderURL($0)] } + [seasonCacheURL, classesURL, scanDatesURL]
        for file in files { try? FileManager.default.removeItem(at: file) }
    }

    // MARK: - Fast path (no network)

    /// Best available attachment data, keyed by weapon slug (matches
    /// `WeaponMeta.imageUrl`). Disk cache if a scan has ever succeeded,
    /// otherwise the bundled fallback (Resurgence only). Safe to call on
    /// every launch.
    func currentLoadouts(_ mode: MetaMode) -> [String: [WeaponAttachment]] {
        loadFromDisk(mode) ?? Self.fallback(mode)
    }

    /// Live top-10 slugs in rank order, as of the last successful scan.
    /// `nil` if no scan has ever completed on-device — callers should
    /// fall back to whatever static ordering they already have (e.g. the
    /// bundled `metaWeapons` order) rather than treating `nil` as "empty".
    func currentRankOrder(_ mode: MetaMode) -> [String]? {
        readJSON([String].self, from: orderURL(mode))
    }

    /// slug -> "ar", "smg"... for weapons whose meta page said it.
    func currentClasses() -> [String: String] {
        readJSON([String: String].self, from: classesURL) ?? [:]
    }

    // MARK: - Slow path (does the actual scanning)

    /// What a scan produced: the modes whose list and at least one loadout
    /// were read. Empty when the scan found nothing at all (offline, wzstats
    /// down, markup broke discovery) — callers should NOT stamp the 6h
    /// throttle in that case, or a failed scan would block retries for hours.
    struct ScanOutcome: Sendable {
        let modes: Set<MetaMode>
        var succeeded: Bool { !modes.isEmpty }
    }

    /// Runs a full scan, or joins the one already running. Each weapon is
    /// saved as soon as it's read, merged into the existing cache rather than
    /// replacing it, so a partial scan doesn't lose anything.
    func scanNow() async -> ScanOutcome {
        if let running { return await running.value }
        let task = Task { await self.runScan() }
        running = task
        let outcome = await task.value
        running = nil
        return outcome
    }

    private func runScan() async -> ScanOutcome {
        let scanner = await WebBrowserLoadoutScanner()
        let dates = readJSON([String: Date].self, from: scanDatesURL) ?? [:]
        let result = await scanner.scan(lastScanned: dates) { slug, loadouts in
            await self.store(loadouts, for: slug)
        }

        if let season = result.season {
            try? season.write(to: seasonCacheURL, atomically: true, encoding: .utf8)
        }
        if !result.classes.isEmpty {
            writeJSON(currentClasses().merging(result.classes) { $1 }, to: classesURL)
        }
        // A mode counts only if its loadouts parsed too. Order is replaced
        // wholesale, not merged — it's a full rediscovery of "what's in the
        // top 10 right now", not a per-slug update.
        let modes = Set(result.order.keys.filter { (result.parsed[$0] ?? 0) > 0 })
        for mode in modes { writeJSON(result.order[mode] ?? [], to: orderURL(mode)) }
        return ScanOutcome(modes: modes)
    }

    private func store(_ loadouts: [MetaMode: [WeaponAttachment]], for slug: String) {
        for (mode, attachments) in loadouts {
            var merged = loadFromDisk(mode) ?? [:]
            // Sanity check: a parse with fewer attachments than what we
            // already have (cached, or bundled if never scanned) is almost
            // certainly a partial/garbled parse — don't let it overwrite
            // good data. Clear Cache resets this if a loadout really did
            // shrink.
            if let known = merged[slug] ?? Self.fallback(mode)[slug], attachments.count < known.count { continue }
            merged[slug] = attachments
            saveToDisk(merged, mode)
        }
        var dates = readJSON([String: Date].self, from: scanDatesURL) ?? [:]
        dates[slug] = Date()
        writeJSON(dates, to: scanDatesURL)
    }

    // MARK: - Disk cache (Codable DTO, since WeaponAttachment itself isn't)

    private struct CachedAttachment: Codable {
        let slot: String
        let name: String
        let unlockType: String   // "level" | "armory" | "unknown"
        let unlockValue: Int?

        init(_ attachment: WeaponAttachment) {
            slot = attachment.slot
            name = attachment.name
            switch attachment.unlock {
            case .level(let n): unlockType = "level"; unlockValue = n
            case .armory: unlockType = "armory"; unlockValue = nil
            case .unknown: unlockType = "unknown"; unlockValue = nil
            }
        }

        var resolved: WeaponAttachment {
            let unlock: WeaponAttachment.UnlockRequirement
            switch unlockType {
            case "level": unlock = unlockValue.map { .level($0) } ?? .unknown
            case "armory": unlock = .armory
            default: unlock = .unknown
            }
            return WeaponAttachment(slot: slot, name: name, unlock: unlock)
        }
    }

    private func readJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func loadFromDisk(_ mode: MetaMode) -> [String: [WeaponAttachment]]? {
        readJSON([String: [CachedAttachment]].self, from: loadoutsURL(mode))?.mapValues { $0.map(\.resolved) }
    }

    private func saveToDisk(_ loadouts: [String: [WeaponAttachment]], _ mode: MetaMode) {
        writeJSON(loadouts.mapValues { $0.map(CachedAttachment.init) }, to: loadoutsURL(mode))
    }

    // MARK: - Bundled fallback

    private static func fallback(_ mode: MetaMode) -> [String: [WeaponAttachment]] {
        mode == .resurgence ? bundledFallback : [:]
    }

    /// Snapshot of the real Resurgence recommended loadouts as of Jul 25,
    /// 2026 (hand-verified against wzstats.gg). Shown only until the
    /// first successful scan ever completes on-device — after that the
    /// disk cache always wins for weapons it has data for.
    private static let bundledFallback: [String: [WeaponAttachment]] = [
        "fg42": [
            WeaponAttachment(slot: "Muzzle", name: "LTI Stentorian Brake", unlock: .armory),
            WeaponAttachment(slot: "Barrel", name: "14\" LTI Expedition Barrel", unlock: .level(38)),
            WeaponAttachment(slot: "Underbarrel", name: "VAS Convergence Foregrip", unlock: .armory),
            WeaponAttachment(slot: "Magazine", name: "Avarice Extended Mag II", unlock: .level(28)),
            WeaponAttachment(slot: "Rear Grip", name: "Quiver Control Grip", unlock: .level(37))
        ],
        "vst": [
            WeaponAttachment(slot: "Muzzle", name: "Hawker Hybrid .45", unlock: .level(21)),
            WeaponAttachment(slot: "Underbarrel", name: "VAS Convergence Foregrip", unlock: .armory),
            WeaponAttachment(slot: "Magazine", name: "Avarice Extended Mag II", unlock: .level(28)),
            WeaponAttachment(slot: "Rear Grip", name: "Quiver Control Grip", unlock: .level(37)),
            WeaponAttachment(slot: "Stock", name: "Clench-01 Grip", unlock: .level(35))
        ],
        "ds20-mirage": [
            WeaponAttachment(slot: "Optic", name: "FANG Hoverpoint ELO", unlock: .armory),
            WeaponAttachment(slot: "Muzzle", name: "Monolithic Suppressor", unlock: .level(18)),
            WeaponAttachment(slot: "Barrel", name: "17.1\" Abdicator Barrel", unlock: .level(29)),
            WeaponAttachment(slot: "Magazine", name: "Griffon Reserve Extended II", unlock: .level(27)),
            WeaponAttachment(slot: "Stock", name: "Weighted Stock", unlock: .level(3))
        ],
        "rev-46": [
            WeaponAttachment(slot: "Optic", name: "Lethal Tools ELO", unlock: .unknown),
            WeaponAttachment(slot: "Muzzle", name: "LTI Stentorian Brake", unlock: .unknown),
            WeaponAttachment(slot: "Barrel", name: "Caudal Target Barrel", unlock: .level(12)),
            WeaponAttachment(slot: "Magazine", name: "Komodo Drum Mag", unlock: .level(34)),
            WeaponAttachment(slot: "Fire Mods", name: "Recoil Sync Unit", unlock: .level(27))
        ],
        "mk35-isr": [
            WeaponAttachment(slot: "Optic", name: "FANG Hoverpoint ELO", unlock: .armory),
            WeaponAttachment(slot: "Muzzle", name: "Monolithic Suppressor", unlock: .level(39)),
            WeaponAttachment(slot: "Barrel", name: "16.5\" Greaves Bellum Barrel", unlock: .level(14)),
            WeaponAttachment(slot: "Magazine", name: "Bowen Siren Drum", unlock: .level(29)),
            WeaponAttachment(slot: "Stock", name: "Greaves Cassin Stock", unlock: .level(8))
        ],
        "ryden-45k": [
            WeaponAttachment(slot: "Muzzle", name: "LTI Stentorian Brake", unlock: .armory),
            WeaponAttachment(slot: "Barrel", name: "12\" Vienna Barrel", unlock: .level(23)),
            WeaponAttachment(slot: "Underbarrel", name: "Flowguard Foregrip", unlock: .level(28)),
            WeaponAttachment(slot: "Magazine", name: "Forward Breach Mag", unlock: .level(27)),
            WeaponAttachment(slot: "Rear Grip", name: "Bounty Grip", unlock: .level(42))
        ],
        "kar98k": [
            WeaponAttachment(slot: "Optic", name: "XTEN Intlas AS-7", unlock: .unknown),
            WeaponAttachment(slot: "Muzzle", name: "VT-7 Spiritfire Suppressor", unlock: .unknown),
            WeaponAttachment(slot: "Barrel", name: "Präzisionsgewehr 762 Long Barrel", unlock: .unknown),
            WeaponAttachment(slot: "Underbarrel", name: "DR-6 Handstop", unlock: .unknown),
            WeaponAttachment(slot: "Ammo", name: "7.92 High Grain Rounds", unlock: .unknown)
        ],
        "vs-recon": [
            WeaponAttachment(slot: "Muzzle", name: "Monolithic Suppressor", unlock: .level(28)),
            WeaponAttachment(slot: "Barrel", name: "23\" G-Force Barrel", unlock: .level(18)),
            WeaponAttachment(slot: "Underbarrel", name: "MFS R-Stop Handguard", unlock: .unknown),
            WeaponAttachment(slot: "Rear Grip", name: "R-1 Shelf Grip", unlock: .level(34)),
            WeaponAttachment(slot: "Fire Mods", name: "7.62 NATO Overpressured", unlock: .level(39))
        ],
        "hawker-hx": [
            WeaponAttachment(slot: "Muzzle", name: "Monolithic Suppressor", unlock: .level(35)),
            WeaponAttachment(slot: "Barrel", name: "23.7\" Composite-11 Barrel", unlock: .level(22)),
            WeaponAttachment(slot: "Rear Grip", name: "Auroral Light Grip", unlock: .level(30)),
            WeaponAttachment(slot: "Laser", name: "1MW Instinct Laser Array", unlock: .level(34)),
            WeaponAttachment(slot: "Fire Mods", name: ".338 LM Overpressured", unlock: .level(38))
        ],
        "voyak-kt-3": [
            WeaponAttachment(slot: "Optic", name: "FANG Hoverpoint ELO", unlock: .armory),
            WeaponAttachment(slot: "Muzzle", name: "Monolithic Suppressor", unlock: .level(28)),
            WeaponAttachment(slot: "Barrel", name: "17.6\" LTI Grav-4 Barrel", unlock: .level(34)),
            WeaponAttachment(slot: "Magazine", name: "SK-Garrison Drum", unlock: .level(40)),
            WeaponAttachment(slot: "Stock", name: "V-Last Control Pad", unlock: .level(33))
        ]
    ]
}
