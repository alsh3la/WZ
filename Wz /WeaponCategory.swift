//
//  WeaponCategory.swift
//  COREML
//
//  Created by rs on 24/07/2026.
//


//
//  WarzoneResurgenceMetaView.swift
//  WZStats
//
//  Created for iOS 17+
//  Replicates wzstats.gg/warzone/meta/resurgence
//

import SwiftUI
import UIKit

// MARK: - Models

struct WeaponCategory: Identifiable, Hashable {
    let id: String
    let name: String
    let icon: String
}

struct WeaponAttachment: Identifiable, Hashable {
    /// Stable across rescans (a loadout uses each slot once). A fresh UUID
    /// per instance made every refresh look like all-new rows and broke
    /// value equality between identical attachments.
    var id: String { slot }
    let slot: String
    let name: String
    /// Defaults to `.unknown` for weapons whose real per-attachment unlock data
    /// hasn't been pulled from wzstats yet — see the note on `metaWeapons` below.
    var unlock: UnlockRequirement = .unknown

    enum UnlockRequirement: Hashable {
        case level(Int)
        case armory
        case unknown
    }
}

struct WeaponMeta: Hashable, Identifiable {
    /// The slug is unique per weapon and survives refreshes, so cards keep
    /// their expanded state and SwiftUI doesn't rebuild every row when a
    /// scan rebuilds the WeaponMeta values.
    var id: String { imageUrl }
    let rank: Int
    let name: String
    let category: String
    let imageUrl: String
    let pickRate: Double
    let kd: Double
    let winRate: Double
    let gamesPlayed: Int
    let tier: Tier
    var attachments: [WeaponAttachment]
    let trend: Trend
    let isNew: Bool
}

enum Tier: String, Hashable {
    case s = "S"
    case a = "A"
    case b = "B"
    case c = "C"
    case d = "D"
    
    var color: Color {
        switch self {
        case .s: return .orange
        case .a: return .green
        case .b: return .blue
        case .c: return .gray
        case .d: return .red
        }
    }
    
    var glowColor: Color {
        switch self {
        case .s: return .orange.opacity(0.3)
        case .a: return .green.opacity(0.2)
        case .b: return .blue.opacity(0.2)
        case .c: return .gray.opacity(0.1)
        case .d: return .red.opacity(0.2)
        }
    }
}

enum Trend: Hashable {
    case up, down, stable
}

// MARK: - Mock Data

let weaponCategories: [WeaponCategory] = [
    WeaponCategory(id: "all", name: "All", icon: "square.grid.2x2"),
    WeaponCategory(id: "ar", name: "AR", icon: "rifle"),
    WeaponCategory(id: "smg", name: "SMG", icon: "bolt.fill"),
    WeaponCategory(id: "lmg", name: "LMG", icon: "shield.lefthalf.filled"),
    WeaponCategory(id: "shotgun", name: "Shotgun", icon: "burst.fill"),
    WeaponCategory(id: "sniper", name: "Sniper", icon: "crosshair"),
    WeaponCategory(id: "pistol", name: "Pistol", icon: "circle.circle"),
    WeaponCategory(id: "melee", name: "Melee", icon: "slash.circle"),
    WeaponCategory(id: "unknown", name: "Other", icon: "questionmark.circle")
]

// Source: wzstats.gg/warzone/meta/resurgence — Season 2, updated Jul 24, 2026.
// NOTE: wzstats no longer publishes numeric pick-rate/K-D/win-rate on this page,
// so those three fields below are estimated (scaled by rank) as placeholders —
// swap in real numbers if/when you wire up a stats API.
// Attachments: ranks 1-10 (FG42 through Voyak KT-3) carry their real Resurgence
// recommended-loadout attachments + unlock levels/Armory flags, pulled from each
// weapon's wzstats build page. A few (REV-46's optic/muzzle, Kar98k, VS Recon's
// underbarrel) use non-standard unlock gates (Battle Pass, Prestige, tied to
// another weapon) that don't map to level/Armory, so those show `.unknown` (no
// badge) rather than a guessed value. Every weapon past rank 10 still has generic
// placeholder attachment names with unknown unlock data — say the word and I'll
// pull the real loadout for any of them too.
let metaWeapons: [WeaponMeta] = [
    WeaponMeta(
        rank: 1, name: "FG42", category: "ar",
        imageUrl: "fg42",
        pickRate: 15.6, kd: 1.46, winRate: 6.1,
        gamesPlayed: 1_320_000, tier: .s,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "LTI Stentorian Brake", unlock: .armory),
            WeaponAttachment(slot: "Barrel", name: "14\" LTI Expedition Barrel", unlock: .level(38)),
            WeaponAttachment(slot: "Underbarrel", name: "VAS Convergence Foregrip", unlock: .armory),
            WeaponAttachment(slot: "Magazine", name: "Avarice Extended Mag II", unlock: .level(28)),
            WeaponAttachment(slot: "Rear Grip", name: "Quiver Control Grip", unlock: .level(37))
        ],
        trend: .up, isNew: true
    ),
    WeaponMeta(
        rank: 2, name: "VST", category: "smg",
        imageUrl: "vst",
        pickRate: 13.9, kd: 1.41, winRate: 5.8,
        gamesPlayed: 1_180_000, tier: .s,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "Hawker Hybrid .45", unlock: .level(21)),
            WeaponAttachment(slot: "Underbarrel", name: "VAS Convergence Foregrip", unlock: .armory),
            WeaponAttachment(slot: "Magazine", name: "Avarice Extended Mag II", unlock: .level(28)),
            WeaponAttachment(slot: "Rear Grip", name: "Quiver Control Grip", unlock: .level(37)),
            WeaponAttachment(slot: "Stock", name: "Clench-01 Grip", unlock: .level(35))
        ],
        trend: .up, isNew: false
    ),
    WeaponMeta(
        rank: 3, name: "DS20 Mirage", category: "ar",
        imageUrl: "ds20-mirage",
        pickRate: 11.2, kd: 1.35, winRate: 5.4,
        gamesPlayed: 995_000, tier: .s,
        attachments: [
            WeaponAttachment(slot: "Optic", name: "FANG Hoverpoint ELO", unlock: .armory),
            WeaponAttachment(slot: "Muzzle", name: "Monolithic Suppressor", unlock: .level(18)),
            WeaponAttachment(slot: "Barrel", name: "17.1\" Abdicator Barrel", unlock: .level(29)),
            WeaponAttachment(slot: "Magazine", name: "Griffon Reserve Extended II", unlock: .level(27)),
            WeaponAttachment(slot: "Stock", name: "Weighted Stock", unlock: .level(3))
        ],
        trend: .stable, isNew: false
    ),
    WeaponMeta(
        rank: 4, name: "REV-46", category: "smg",
        imageUrl: "rev-46",
        pickRate: 9.8, kd: 1.30, winRate: 5.1,
        gamesPlayed: 870_000, tier: .s,
        attachments: [
            WeaponAttachment(slot: "Optic", name: "Lethal Tools ELO", unlock: .unknown),
            WeaponAttachment(slot: "Muzzle", name: "LTI Stentorian Brake", unlock: .unknown),
            WeaponAttachment(slot: "Barrel", name: "Caudal Target Barrel", unlock: .level(12)),
            WeaponAttachment(slot: "Magazine", name: "Komodo Drum Mag", unlock: .level(34)),
            WeaponAttachment(slot: "Fire Mods", name: "Recoil Sync Unit", unlock: .level(27))
        ],
        trend: .up, isNew: false
    ),
    WeaponMeta(
        rank: 5, name: "MK35 ISR", category: "ar",
        imageUrl: "mk35-isr",
        pickRate: 8.4, kd: 1.27, winRate: 4.8,
        gamesPlayed: 760_000, tier: .s,
        attachments: [
            WeaponAttachment(slot: "Optic", name: "FANG Hoverpoint ELO", unlock: .armory),
            WeaponAttachment(slot: "Muzzle", name: "Monolithic Suppressor", unlock: .level(39)),
            WeaponAttachment(slot: "Barrel", name: "16.5\" Greaves Bellum Barrel", unlock: .level(14)),
            WeaponAttachment(slot: "Magazine", name: "Bowen Siren Drum", unlock: .level(29)),
            WeaponAttachment(slot: "Stock", name: "Greaves Cassin Stock", unlock: .level(8))
        ],
        trend: .stable, isNew: false
    ),
    WeaponMeta(
        rank: 6, name: "Ryden 45K", category: "smg",
        imageUrl: "ryden-45k",
        pickRate: 7.1, kd: 1.23, winRate: 4.5,
        gamesPlayed: 650_000, tier: .s,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "LTI Stentorian Brake", unlock: .armory),
            WeaponAttachment(slot: "Barrel", name: "12\" Vienna Barrel", unlock: .level(23)),
            WeaponAttachment(slot: "Underbarrel", name: "Flowguard Foregrip", unlock: .level(28)),
            WeaponAttachment(slot: "Magazine", name: "Forward Breach Mag", unlock: .level(27)),
            WeaponAttachment(slot: "Rear Grip", name: "Bounty Grip", unlock: .level(42))
        ],
        trend: .stable, isNew: false
    ),
    WeaponMeta(
        rank: 7, name: "Kar98k", category: "sniper",
        imageUrl: "kar98k",
        pickRate: 6.2, kd: 1.20, winRate: 4.3,
        gamesPlayed: 560_000, tier: .s,
        attachments: [
            WeaponAttachment(slot: "Optic", name: "XTEN Intlas AS-7", unlock: .unknown),
            WeaponAttachment(slot: "Muzzle", name: "VT-7 Spiritfire Suppressor", unlock: .unknown),
            WeaponAttachment(slot: "Barrel", name: "Präzisionsgewehr 762 Long Barrel", unlock: .unknown),
            WeaponAttachment(slot: "Underbarrel", name: "DR-6 Handstop", unlock: .unknown),
            WeaponAttachment(slot: "Ammo", name: "7.92 High Grain Rounds", unlock: .unknown)
        ],
        trend: .stable, isNew: false
    ),
    WeaponMeta(
        rank: 8, name: "VS Recon", category: "sniper",
        imageUrl: "vs-recon",
        pickRate: 5.5, kd: 1.17, winRate: 4.1,
        gamesPlayed: 480_000, tier: .s,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "Monolithic Suppressor", unlock: .level(28)),
            WeaponAttachment(slot: "Barrel", name: "23\" G-Force Barrel", unlock: .level(18)),
            WeaponAttachment(slot: "Underbarrel", name: "MFS R-Stop Handguard", unlock: .unknown),
            WeaponAttachment(slot: "Rear Grip", name: "R-1 Shelf Grip", unlock: .level(34)),
            WeaponAttachment(slot: "Fire Mods", name: "7.62 NATO Overpressured", unlock: .level(39))
        ],
        trend: .stable, isNew: false
    ),
    WeaponMeta(
        rank: 9, name: "Hawker HX", category: "sniper",
        imageUrl: "hawker-hx",
        pickRate: 4.9, kd: 1.14, winRate: 3.9,
        gamesPlayed: 410_000, tier: .s,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "Monolithic Suppressor", unlock: .level(35)),
            WeaponAttachment(slot: "Barrel", name: "23.7\" Composite-11 Barrel", unlock: .level(22)),
            WeaponAttachment(slot: "Rear Grip", name: "Auroral Light Grip", unlock: .level(30)),
            WeaponAttachment(slot: "Laser", name: "1MW Instinct Laser Array", unlock: .level(34)),
            WeaponAttachment(slot: "Fire Mods", name: ".338 LM Overpressured", unlock: .level(38))
        ],
        trend: .stable, isNew: false
    ),
    // A Tier
    WeaponMeta(
        rank: 10, name: "Voyak KT-3", category: "ar",
        imageUrl: "voyak-kt-3",
        pickRate: 4.3, kd: 1.11, winRate: 3.7,
        gamesPlayed: 360_000, tier: .a,
        attachments: [
            WeaponAttachment(slot: "Optic", name: "FANG Hoverpoint ELO", unlock: .armory),
            WeaponAttachment(slot: "Muzzle", name: "Monolithic Suppressor", unlock: .level(28)),
            WeaponAttachment(slot: "Barrel", name: "17.6\" LTI Grav-4 Barrel", unlock: .level(34)),
            WeaponAttachment(slot: "Magazine", name: "SK-Garrison Drum", unlock: .level(40)),
            WeaponAttachment(slot: "Stock", name: "V-Last Control Pad", unlock: .level(33))
        ],
        trend: .up, isNew: false
    ),
    WeaponMeta(
        rank: 11, name: "Sturmwolf 45", category: "smg",
        imageUrl: "sturmwolf-45",
        pickRate: 3.9, kd: 1.09, winRate: 3.6,
        gamesPlayed: 330_000, tier: .a,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "Suppressor"),
            WeaponAttachment(slot: "Barrel", name: "Short Barrel"),
            WeaponAttachment(slot: "Optic", name: "Glassless Optic"),
            WeaponAttachment(slot: "Magazine", name: "Extended Mag"),
            WeaponAttachment(slot: "Rear Grip", name: "Stippled Grip Tape")
        ],
        trend: .up, isNew: false
    ),
    WeaponMeta(
        rank: 12, name: "AN-94", category: "ar",
        imageUrl: "an-94",
        pickRate: 3.6, kd: 1.08, winRate: 3.5,
        gamesPlayed: 300_000, tier: .a,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "Suppressor"),
            WeaponAttachment(slot: "Barrel", name: "Long Barrel"),
            WeaponAttachment(slot: "Optic", name: "Precision Optic"),
            WeaponAttachment(slot: "Stock", name: "Factory Stock"),
            WeaponAttachment(slot: "Underbarrel", name: "Field Grip")
        ],
        trend: .up, isNew: false
    ),
    WeaponMeta(
        rank: 13, name: "AK-27", category: "ar",
        imageUrl: "ak-27",
        pickRate: 3.3, kd: 1.06, winRate: 3.4,
        gamesPlayed: 280_000, tier: .a,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "Suppressor"),
            WeaponAttachment(slot: "Barrel", name: "Long Barrel"),
            WeaponAttachment(slot: "Optic", name: "Precision Optic"),
            WeaponAttachment(slot: "Stock", name: "Factory Stock"),
            WeaponAttachment(slot: "Underbarrel", name: "Field Grip")
        ],
        trend: .down, isNew: false
    ),
    WeaponMeta(
        rank: 14, name: "CBRS-3", category: "smg",
        imageUrl: "cbrs-3",
        pickRate: 3.1, kd: 1.05, winRate: 3.3,
        gamesPlayed: 260_000, tier: .a,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "Suppressor"),
            WeaponAttachment(slot: "Barrel", name: "Short Barrel"),
            WeaponAttachment(slot: "Optic", name: "Glassless Optic"),
            WeaponAttachment(slot: "Magazine", name: "Extended Mag"),
            WeaponAttachment(slot: "Rear Grip", name: "Stippled Grip Tape")
        ],
        trend: .stable, isNew: false
    ),
    WeaponMeta(
        rank: 15, name: "MK.78", category: "lmg",
        imageUrl: "mk78",
        pickRate: 2.8, kd: 1.03, winRate: 3.2,
        gamesPlayed: 240_000, tier: .a,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "Muzzle Brake"),
            WeaponAttachment(slot: "Barrel", name: "Long Barrel"),
            WeaponAttachment(slot: "Optic", name: "Precision Optic"),
            WeaponAttachment(slot: "Stock", name: "Heavy Stock"),
            WeaponAttachment(slot: "Underbarrel", name: "Field Grip")
        ],
        trend: .stable, isNew: false
    ),
    WeaponMeta(
        rank: 16, name: "Akita", category: "shotgun",
        imageUrl: "akita",
        pickRate: 2.6, kd: 1.02, winRate: 3.1,
        gamesPlayed: 220_000, tier: .a,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "Muzzle Brake"),
            WeaponAttachment(slot: "Barrel", name: "Short Barrel"),
            WeaponAttachment(slot: "Optic", name: "Glassless Optic"),
            WeaponAttachment(slot: "Magazine", name: "Extended Mag"),
            WeaponAttachment(slot: "Bolt", name: "Light Bolt")
        ],
        trend: .stable, isNew: false
    ),
    WeaponMeta(
        rank: 17, name: "Sokol 545", category: "lmg",
        imageUrl: "sokol-545",
        pickRate: 2.4, kd: 1.00, winRate: 3.0,
        gamesPlayed: 205_000, tier: .a,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "Muzzle Brake"),
            WeaponAttachment(slot: "Barrel", name: "Long Barrel"),
            WeaponAttachment(slot: "Optic", name: "Precision Optic"),
            WeaponAttachment(slot: "Stock", name: "Heavy Stock"),
            WeaponAttachment(slot: "Underbarrel", name: "Field Grip")
        ],
        trend: .stable, isNew: false
    ),
    WeaponMeta(
        rank: 18, name: "HDR", category: "sniper",
        imageUrl: "hdr",
        pickRate: 2.2, kd: 0.99, winRate: 2.9,
        gamesPlayed: 190_000, tier: .a,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "Suppressor"),
            WeaponAttachment(slot: "Barrel", name: "Long Barrel"),
            WeaponAttachment(slot: "Optic", name: "Variable Scope"),
            WeaponAttachment(slot: "Stock", name: "Marksman Stock"),
            WeaponAttachment(slot: "Ammo", name: "Extended Mag")
        ],
        trend: .stable, isNew: false
    ),
    WeaponMeta(
        rank: 19, name: "XR-3 Ion", category: "sniper",
        imageUrl: "xr-3-ion",
        pickRate: 2.0, kd: 0.97, winRate: 2.8,
        gamesPlayed: 175_000, tier: .a,
        attachments: [
            WeaponAttachment(slot: "Muzzle", name: "Suppressor"),
            WeaponAttachment(slot: "Barrel", name: "Long Barrel"),
            WeaponAttachment(slot: "Optic", name: "Variable Scope"),
            WeaponAttachment(slot: "Stock", name: "Marksman Stock"),
            WeaponAttachment(slot: "Ammo", name: "Extended Mag")
        ],
        trend: .stable, isNew: false
    )
]

// MARK: - Main View

struct WarzoneResurgenceMetaView: View {
    /// Extra space reserved at the bottom of the weapon list, in points.
    /// Pass in the height of any custom tab bar/overlay the caller places
    /// below this view — nested NavigationStacks don't reliably inherit an
    /// ancestor's `.safeAreaInset`, so this is applied directly to the
    /// ScrollView's own content instead of relying on that propagation.
    var bottomInset: CGFloat = 0

    /// Merged roster (static `metaWeapons` + any live-scanned weapon that
    /// isn't in that static snapshot, e.g. a newly-meta weapon like
    /// MPC-25) with fresh attachments overlaid. This view must read from
    /// here, not `metaWeapons` directly — see WeaponRosterStore.swift's
    /// header comment for why a plain `metaWeapons` read silently drops
    /// any weapon the static list doesn't know about.
    @ObservedObject private var rosterStore = WeaponRosterStore.shared

    @State private var selectedCategory: WeaponCategory = weaponCategories[0]
    @State private var searchText: String = ""
    @State private var selectedWeapon: WeaponMeta?
    @State private var showSortMenu: Bool = false
    @State private var sortBy: SortOption = .pickRate
    @State private var isLoading: Bool = true
    @State private var lastUpdated: Date = Date()
    /// Loadouts fetched from WeaponLoadoutService, keyed by the weapon's
    /// imageUrl/slug. Not used to build `filteredWeapons` anymore —
    /// `rosterStore.weapons` already carries these overlaid — this is kept
    /// only as the `current:` payload for LoadoutChangeMonitor, which wants
    /// a plain `[String: [WeaponAttachment]]`, not `[WeaponMeta]`.
    @State private var remoteAttachments: [String: [WeaponAttachment]] = [:]
    /// Live top-10 slugs in rank order (WebBrowserLoadoutScanner's DOM
    /// discovery order), as of the last successful scan. Empty until then
    /// — used as a sort-order override in `filteredWeapons` since
    /// `rosterStore.weapons` keeps each *static* weapon's original
    /// hardcoded rank, not its live position.
    @State private var remoteRankOrder: [String] = []
    @State private var isManuallyScanning: Bool = false
    @State private var showClearCacheConfirm: Bool = false

    enum SortOption: String, CaseIterable {
        case pickRate = "Pick Rate"
        case kd = "K/D Ratio"
        case winRate = "Win Rate"
        case gamesPlayed = "Games Played"
    }
    
    var filteredWeapons: [WeaponMeta] {
        // Carry each weapon's index in rosterStore.weapons alongside it as
        // a sort tie-breaker. `sort(by:)` isn't guaranteed stable, and the
        // store rebuilds fresh WeaponMeta values on every refresh (same
        // stats, new attachments) — without a tie-breaker, weapons with
        // equal sort-key values could visibly swap places on screen from
        // an attachment-only refresh. rosterStore.weapons already has
        // fresh attachments overlaid (static + any live-only weapon like
        // MPC-25 that metaWeapons alone wouldn't know about), so no manual
        // remoteAttachments merge is needed here.
        var indexed = rosterStore.weapons.enumerated().map { index, weapon -> (index: Int, weapon: WeaponMeta) in
            (index, weapon)
        }

        if selectedCategory.id != "all" {
            indexed = indexed.filter { $0.weapon.category == selectedCategory.id }
        }

        if !searchText.isEmpty {
            indexed = indexed.filter { $0.weapon.name.localizedCaseInsensitiveContains(searchText) }
        }

        switch sortBy {
        case .pickRate:
            // "Pick Rate" doubles as the default/live-meta sort: prefer
            // the live scan's discovered rank order (matches wzstats'
            // current top 10) over the bundled pickRate numbers, which
            // are a frozen snapshot and go stale the moment the real meta
            // shifts. Weapons outside the live top 10 (or before any scan
            // has ever completed) fall back to metaWeapons' own order.
            indexed.sort { a, b in
                let aRank = remoteRankOrder.firstIndex(of: a.weapon.imageUrl)
                let bRank = remoteRankOrder.firstIndex(of: b.weapon.imageUrl)
                switch (aRank, bRank) {
                case let (ar?, br?): return ar < br
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return a.index < b.index
                }
            }
        case .kd:
            indexed.sort { $0.weapon.kd != $1.weapon.kd ? $0.weapon.kd > $1.weapon.kd : $0.index < $1.index }
        case .winRate:
            indexed.sort { $0.weapon.winRate != $1.weapon.winRate ? $0.weapon.winRate > $1.weapon.winRate : $0.index < $1.index }
        case .gamesPlayed:
            indexed.sort { $0.weapon.gamesPlayed != $1.weapon.gamesPlayed ? $0.weapon.gamesPlayed > $1.weapon.gamesPlayed : $0.index < $1.index }
        }

        return indexed.map { $0.weapon }
    }
    
    var body: some View {
        ZStack {
            // Background
            Color(red: 0.06, green: 0.06, blue: 0.08)
                .ignoresSafeArea()
            
            VStack(spacing: 0) {
                if isLoading {
                    LoadingView()
                        .onAppear {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                withAnimation(.easeInOut(duration: 0.5)) {
                                    isLoading = false
                                }
                            }
                        }
                } else {
                    weaponListView
                }
            }
        }
        .navigationDestination(item: $selectedWeapon) { weapon in
            WeaponDetailView(weapon: weapon, bottomInset: bottomInset)
        }
        .searchable(text: $searchText, prompt: "Search weapons...")
        .tint(.orange)
        .confirmationDialog(
            "Clear cached loadouts?",
            isPresented: $showClearCacheConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear Cache & Rescan", role: .destructive) { clearCacheAndRescan() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes saved loadout data and runs a fresh scan.")
        }
        .task {
            // Fast, cache-only — never blocks on network.
            remoteAttachments = await WeaponLoadoutService.shared.currentLoadouts()
            remoteRankOrder = await WeaponLoadoutService.shared.currentRankOrder() ?? []
            // Opportunistic top-up: no-ops if a scan already ran within
            // the last 6h (see BackgroundRefreshScheduler). Re-reads the
            // cache afterward so a fresh scan reflects on screen this
            // session instead of waiting for the next launch. If that
            // top-up actually ran, refreshOnForegroundIfNeeded() itself
            // already routed the result through LoadoutChangeMonitor —
            // no need to duplicate that here.
            await BackgroundRefreshScheduler.shared.refreshOnForegroundIfNeeded()
            remoteAttachments = await WeaponLoadoutService.shared.currentLoadouts()
            remoteRankOrder = await WeaponLoadoutService.shared.currentRankOrder() ?? []
        }
    }

    // MARK: - Header
    
    /// Wipes the on-disk loadout/rank caches and the change-monitor
    /// baselines, then runs a full unthrottled scan. Reachable via
    /// long-press on the rescan button.
    private func clearCacheAndRescan() {
        guard !isManuallyScanning else { return }
        isManuallyScanning = true
        Task {
            await WeaponLoadoutService.shared.clearCache()
            LoadoutChangeMonitor.shared.resetBaselines()
            remoteAttachments = [:]
            remoteRankOrder = []
            await rosterStore.refresh()   // drops stale synthesized entries immediately

            let outcome = await WeaponLoadoutService.shared.scanNow()
            remoteAttachments = outcome.loadouts
            remoteRankOrder = await WeaponLoadoutService.shared.currentRankOrder() ?? []
            await rosterStore.refresh()
            isManuallyScanning = false
            // A failed scan must not stamp the throttle or the "updated" time.
            guard outcome.succeeded else { return }
            BackgroundRefreshScheduler.shared.markManualRefresh()
            lastUpdated = Date()
            // Baselines were reset, so these just re-establish them silently.
            LoadoutChangeMonitor.shared.check(current: remoteAttachments, weapons: rosterStore.weapons)
            LoadoutChangeMonitor.shared.checkRankChanges(current: remoteRankOrder, weapons: rosterStore.weapons)
        }
    }

    private func triggerManualScan() {
        guard !isManuallyScanning else { return }
        isManuallyScanning = true
        Task {
            // Unthrottled — bypasses the 6h floor in
            // refreshOnForegroundIfNeeded(), so this always hits the
            // network and runs the full WKWebView scan immediately. This
            // bypasses the scheduler entirely, so it's still on us to
            // route the result through the monitor.
            remoteAttachments = await WeaponLoadoutService.shared.refreshInBackground()
            remoteRankOrder = await WeaponLoadoutService.shared.currentRankOrder() ?? []
            await rosterStore.refresh()
            lastUpdated = Date()
            isManuallyScanning = false
            await LoadoutChangeMonitor.shared.check(current: remoteAttachments, weapons: rosterStore.weapons)
        }
    }

    var headerView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "flame.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                        Text("RESURGENCE META")
                            .font(.system(size: 12, weight: .black, design: .rounded))
                            .tracking(2)
                            .foregroundColor(.orange)
                    }
                    Text("Weapon Tier List & Loadouts")
                        .font(.title2.bold())
                        .foregroundColor(.white)
                }

                Spacer()

                actionsMenu
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    infoChip(icon: "clock", text: "Updated \(timeAgo(from: lastUpdated))")
                    if let season = rosterStore.season {
                        infoChip(icon: "calendar", text: season)
                    }
                    infoChip(icon: "scope", text: "\(rosterStore.weapons.count) weapons")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private var actionsMenu: some View {
        Menu {
            Button {
                triggerManualScan()
            } label: {
                Label("Rescan Now", systemImage: "arrow.triangle.2.circlepath")
            }
            Button(role: .destructive) {
                showClearCacheConfirm = true
            } label: {
                Label("Clear Cache & Rescan", systemImage: "trash")
            }
        } label: {
            ZStack {
                if isManuallyScanning {
                    ProgressView().tint(.orange)
                } else {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.orange)
                }
            }
            .frame(width: 36, height: 36)
            .background(Circle().fill(Color.orange.opacity(0.12)))
        }
        .disabled(isManuallyScanning)
    }

    private func infoChip(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundColor(.gray)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.white.opacity(0.05)))
    }

    // MARK: - Category Scroll

    /// "Other" (uncategorised, live-scan-only weapons) only appears when
    /// at least one such weapon exists.
    private var visibleCategories: [WeaponCategory] {
        let hasOther = rosterStore.weapons.contains { $0.category == "unknown" }
        return weaponCategories.filter { $0.id != "unknown" || hasOther }
    }
    
    var categoryScrollView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(visibleCategories) { category in
                    CategoryPill(
                        category: category,
                        isSelected: selectedCategory.id == category.id
                    ) {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                            selectedCategory = category
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }
    
    // MARK: - Sort Bar
    
    var sortBar: some View {
        HStack {
            Text("\(filteredWeapons.count) weapons")
                .font(.subheadline.bold())
                .foregroundColor(.white)
            
            Spacer()
            
            Menu {
                ForEach(SortOption.allCases, id: \.self) { option in
                    Button {
                        sortBy = option
                    } label: {
                        HStack {
                            Text(option.rawValue)
                            if sortBy == option {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.caption)
                    Text(sortBy.rawValue)
                        .font(.caption.bold())
                }
                .foregroundColor(.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(.orange.opacity(0.12))
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
    
    // MARK: - Weapon List
    
    var weaponListView: some View {
        ScrollView {
            LazyVStack(spacing: 10, pinnedViews: [.sectionHeaders]) {
                headerView

                Section {
                    ForEach(Array(filteredWeapons.enumerated()), id: \.element.id) { index, weapon in
                        WeaponMetaCard(weapon: weapon, displayRank: index + 1)
                            .padding(.horizontal, 16)
                            .onTapGesture {
                                selectedWeapon = weapon
                            }
                            .transition(.opacity.combined(with: .move(edge: .trailing)))
                    }

                    if filteredWeapons.isEmpty {
                        EmptyStateView(searchText: searchText)
                    }
                } header: {
                    VStack(spacing: 0) {
                        categoryScrollView
                        sortBar
                        Divider().background(Color.white.opacity(0.08))
                    }
                    .background(Color(red: 0.06, green: 0.06, blue: 0.08))
                }
            }
            .padding(.bottom, 24 + bottomInset)
        }
    }

    // MARK: - Helpers
    
    func timeAgo(from date: Date) -> String {
        let hours = Int(Date().timeIntervalSince(date) / 3600)
        if hours < 1 { return "just now" }
        if hours < 24 { return "\(hours)h ago" }
        let days = hours / 24
        return "\(days)d ago"
    }
}

// MARK: - Subviews

struct StatPill: View {
    let value: String
    let label: String
    let color: Color
    
    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .black, design: .rounded))
                .foregroundColor(color)
            Text(label)
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(.gray)
                .textCase(.uppercase)
                .tracking(0.5)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(color.opacity(0.1))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(color.opacity(0.2), lineWidth: 1)
                )
        )
    }
}

struct CategoryPill: View {
    let category: WeaponCategory
    let isSelected: Bool
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: category.icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(category.name)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundColor(isSelected ? .black : .white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                Capsule()
                    .fill(isSelected ? .orange : Color.white.opacity(0.06))
            )
            .overlay(
                Capsule()
                    .stroke(isSelected ? .clear : Color.white.opacity(0.1), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Weapon Meta Card

struct WeaponMetaCard: View {
    let weapon: WeaponMeta
    /// Position in the currently displayed (filtered/sorted) list, 1-based.
    /// Deliberately separate from `weapon.rank`, which is a static field
    /// from the bundled mock data and doesn't track live scan results or
    /// the current sort/filter — using it directly here would show a
    /// badge number that doesn't match the weapon's actual on-screen spot.
    let displayRank: Int
    @State private var isExpanded: Bool = false
    @State private var didCopyLoadout: Bool = false
    @State private var isCapturingSnapshot: Bool = false

    /// Live-scan-only weapons have no pick rate / K/D / win rate yet
    /// (all zero) — hide those rows instead of showing 0.0% / 0.00 / 0.
    private var hasStats: Bool { weapon.gamesPlayed > 0 }
    
    var body: some View {
        VStack(spacing: 0) {
            // Main Card
            HStack(spacing: 14) {
                // Rank Badge
                ZStack {
                    Circle()
                        .fill(weapon.tier.glowColor)
                        .frame(width: 52, height: 52)
                    
                    Circle()
                        .fill(weapon.tier.color.opacity(0.15))
                        .frame(width: 44, height: 44)
                        .overlay(
                            Circle()
                                .stroke(weapon.tier.color.opacity(0.4), lineWidth: 1.5)
                        )
                    
                    Text("\(displayRank)")
                        .font(.system(size: 18, weight: .black, design: .rounded))
                        .foregroundColor(weapon.tier.color)
                }
                
                // Weapon Thumbnail
                WeaponImageView(slug: weapon.imageUrl, tint: weapon.tier.color, cornerRadius: 8)
                    .frame(width: 44, height: 44)
                
                // Weapon Info
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(weapon.name)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)
                        
                        if weapon.isNew {
                            Text("NEW")
                                .font(.system(size: 8, weight: .black))
                                .foregroundColor(.black)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(.green))
                        }
                        
                        // Trend indicator
                        trendIcon(weapon.trend)
                    }
                    
                    Text(weapon.category == "unknown" ? "NO STATS YET" : weapon.category.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                        .tracking(1)
                }
                
                Spacer()
                
                // Tier Badge
                Text(weapon.tier.rawValue)
                    .font(.system(size: 20, weight: .black, design: .rounded))
                    .foregroundColor(weapon.tier.color)
                    .frame(width: 40, height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(weapon.tier.color.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(weapon.tier.color.opacity(0.3), lineWidth: 1)
                    )
            }
            .padding(14)
            
            if hasStats {
                // Stats Row
                HStack(spacing: 0) {
                    statItem(title: "Pick Rate", value: String(format: "%.1f%%", weapon.pickRate), color: .orange)
                    dividerView
                    statItem(title: "K/D", value: String(format: "%.2f", weapon.kd), color: weapon.kd >= 1.3 ? .green : weapon.kd >= 1.15 ? .yellow : .red)
                    dividerView
                    statItem(title: "Win %", value: String(format: "%.1f%%", weapon.winRate), color: .blue)
                    dividerView
                    statItem(title: "Games", value: formatNumber(weapon.gamesPlayed), color: .gray)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            
                // Pick Rate Bar
                VStack(spacing: 0) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.white.opacity(0.04))
                        
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [weapon.tier.color.opacity(0.6), weapon.tier.color.opacity(0.2)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: geo.size.width * min(weapon.pickRate / 15.0, 1.0))
                        }
                    }
                    .frame(height: 3)
                    .clipShape(Capsule())
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            
            }

            // Expand Button
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Text("VIEW LOADOUT")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(1)
                    
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .foregroundColor(.orange.opacity(0.8))
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(Color.orange.opacity(0.05))
            }
            .buttonStyle(.plain)
            
            // Expanded Loadout
            if isExpanded {
                loadoutSection
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(red: 0.10, green: 0.10, blue: 0.13))
                .shadow(color: Color.black.opacity(0.3), radius: 8, x: 0, y: 4)
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(weapon.tier.color.opacity(0.15), lineWidth: 1)
                )
        )
    }
    
    var loadoutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
                .background(Color.white.opacity(0.06))
                .padding(.horizontal, 14)
            
            Text("RECOMMENDED LOADOUT")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.gray)
                .tracking(1.5)
                .padding(.horizontal, 16)
                .padding(.top, 4)
            
            if weapon.attachments.isEmpty {
                Text("No loadout data yet. Try rescanning.")
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
            }

            ForEach(weapon.attachments) { attachment in
                HStack {
                    Text(attachment.slot)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.gray)
                        .frame(width: 90, alignment: .leading)
                    
                    Rectangle()
                        .fill(Color.white.opacity(0.1))
                        .frame(width: 1, height: 12)
                    
                    Text(attachment.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white)
                    
                    Spacer()
                    
                    Image(systemName: "arrow.right.arrow.left")
                        .font(.system(size: 10))
                        .foregroundColor(.gray.opacity(0.5))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.white.opacity(0.03))
                )
                .padding(.horizontal, 10)
            }
            
            Button {
                Task { await copyLoadoutSnapshot() }
            } label: {
                HStack(spacing: 6) {
                    if isCapturingSnapshot {
                        ProgressView()
                            .scaleEffect(0.65)
                            .tint(.orange)
                            .frame(width: 12, height: 12)
                    } else {
                        Image(systemName: didCopyLoadout ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text(didCopyLoadout ? "SAVED TO INBOX" : "COPY LOADOUT")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(0.5)
                }
                .foregroundColor(.orange)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.orange.opacity(0.3), lineWidth: 1)
                        .background(Color.orange.opacity(0.08))
                )
            }
            .buttonStyle(.plain)
            .disabled(didCopyLoadout || isCapturingSnapshot || weapon.attachments.isEmpty)
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
    }

    /// Renders *just* this weapon's loadout — not a full-screen device
    /// screenshot — into a standalone image via `ImageRenderer`, then saves
    /// it to the Inbox. Scoped to the chosen loadout on purpose: capturing
    /// the whole card/screen would pull in unrelated pick-rate stats and
    /// whatever else happens to be on screen at the time.
    ///
    /// The weapon art itself is fetched *before* constructing the
    /// snapshot view, not inside it: `WeaponImageView` loads asynchronously
    /// via `.task`, but `ImageRenderer` reads its content synchronously the
    /// instant it's created, so a live async loader inside the snapshot
    /// would almost always get captured mid-load as a blank space. Going
    /// through `WeaponImageCache` directly here — same cache the live card
    /// already populated — gives us a resolved `UIImage` up front instead.
    @MainActor
    private func copyLoadoutSnapshot() async {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        isCapturingSnapshot = true
        let weaponImage = await WeaponImageCache.shared.image(forSlug: weapon.imageUrl)
        isCapturingSnapshot = false

        let snapshot = LoadoutSnapshotCard(weapon: weapon, weaponImage: weaponImage)
            .frame(width: 380)

        let renderer = ImageRenderer(content: snapshot)
        renderer.scale = UIScreen.main.scale
        renderer.isOpaque = true

        guard let image = renderer.uiImage else {
            InboxStore.shared.addNotification(
                title: "Snapshot Failed",
                message: "Couldn't capture \(weapon.name)'s loadout."
            )
            return
        }

        InboxStore.shared.addLoadoutSnapshot(
            image,
            weaponName: weapon.name,
            subtitle: "\(weapon.attachments.count) attachments · \(weapon.tier.rawValue)-Tier"
        )

        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            didCopyLoadout = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            withAnimation(.easeInOut) { didCopyLoadout = false }
        }
    }
    
    func statItem(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundColor(color)
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(.gray)
                .tracking(0.3)
        }
        .frame(maxWidth: .infinity)
    }
    
    var dividerView: some View {
        Rectangle()
            .fill(Color.white.opacity(0.06))
            .frame(width: 1, height: 28)
    }
    
    func trendIcon(_ trend: Trend) -> some View {
        Group {
            switch trend {
            case .up:
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.green)
            case .down:
                Image(systemName: "arrow.down.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.red)
            case .stable:
                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.gray)
            }
        }
    }
    
    func formatNumber(_ num: Int) -> String {
        if num >= 1_000_000 {
            return String(format: "%.1fM", Double(num) / 1_000_000)
        } else if num >= 1_000 {
            return String(format: "%.0fK", Double(num) / 1_000)
        }
        return "\(num)"
    }
}

// MARK: - Loadout Snapshot (render-only, not shown live in the UI)

/// The image `copyLoadoutSnapshot()` actually renders. Deliberately separate
/// from `WeaponMetaCard.loadoutSection` rather than reusing it directly:
/// `ImageRenderer` needs a fixed-width, opaque, self-contained view (its own
/// background, no dependence on a parent card's clipping/shadow), and this
/// keeps the *live* loadout section free to stay lightweight/transparent
/// while this one is styled purely for what looks good as a saved image.
private struct LoadoutSnapshotCard: View {
    let weapon: WeaponMeta
    let weaponImage: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heroArt

            HStack(spacing: 12) {
                Text(weapon.tier.rawValue)
                    .font(.system(size: 20, weight: .black, design: .rounded))
                    .foregroundColor(weapon.tier.color)
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(weapon.tier.color.opacity(0.15))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(weapon.tier.color.opacity(0.35), lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(weapon.name)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white)
                    Text(weapon.category.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                        .tracking(1)
                }

                Spacer()
            }
            .padding(18)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)

            VStack(alignment: .leading, spacing: 8) {
                Text("RECOMMENDED LOADOUT")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.gray)
                    .tracking(1.5)
                    .padding(.top, 16)

                ForEach(weapon.attachments) { attachment in
                    HStack {
                        Text(attachment.slot)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.gray)
                            .frame(width: 90, alignment: .leading)

                        Rectangle()
                            .fill(Color.white.opacity(0.1))
                            .frame(width: 1, height: 14)

                        Text(attachment.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white)

                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.white.opacity(0.04))
                    )
                }

                HStack {
                    Spacer()
                    Text("Saved from Warzone Meta")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(.gray.opacity(0.5))
                    Spacer()
                }
                .padding(.top, 12)
                .padding(.bottom, 18)
            }
            .padding(.horizontal, 18)
        }
        .background(Color(red: 0.07, green: 0.07, blue: 0.09))
    }

    private var heroArt: some View {
        ZStack {
            Color(red: 0.05, green: 0.05, blue: 0.065)

            Circle()
                .fill(weapon.tier.color.opacity(0.22))
                .frame(width: 200, height: 200)
                .blur(radius: 36)

            if let weaponImage {
                Image(uiImage: weaponImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(height: 130)
                    .padding(.horizontal, 30)
            } else {
                // Fetch failed or the slug has no CDN art — fall back to a
                // plain glyph rather than leaving a blank hero region.
                Image(systemName: "crosshairs")
                    .font(.system(size: 44, weight: .light))
                    .foregroundColor(weapon.tier.color.opacity(0.5))
            }
        }
        .frame(height: 172)
        .clipped()
    }
}

// MARK: - Weapon Detail View

struct WeaponDetailView: View {
    let weapon: WeaponMeta
    var bottomInset: CGFloat = 0
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: DetailTab = .overview
    
    enum DetailTab: String, CaseIterable {
        case overview = "Overview"
        case loadout = "Loadout"
        case stats = "Stats"
    }
    
    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.08)
                .ignoresSafeArea()
            
            ScrollView {
                VStack(spacing: 0) {
                    // Hero Section
                    heroSection
                    
                    // Tab Bar
                    DetailTabBar(selectedTab: $selectedTab)
                    
                    // Tab Content
                    switch selectedTab {
                    case .overview:
                        overviewContent
                    case .loadout:
                        loadoutContent
                    case .stats:
                        statsContent
                    }
                }
                .padding(.bottom, bottomInset)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(weapon.name)
                    .font(.headline.bold())
                    .foregroundColor(.white)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    // Share action
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundColor(.orange)
                }
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
    }
    
    var heroSection: some View {
        VStack(spacing: 16) {
            // Weapon Image Placeholder
            ZStack {
                RoundedRectangle(cornerRadius: 20)
                    .fill(
                        LinearGradient(
                            colors: [
                                weapon.tier.color.opacity(0.15),
                                Color(red: 0.10, green: 0.10, blue: 0.13)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(height: 200)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20)
                            .stroke(weapon.tier.color.opacity(0.2), lineWidth: 1)
                    )
                
                VStack(spacing: 12) {
                    WeaponImageView(slug: weapon.imageUrl, tint: weapon.tier.color)
                        .frame(width: 140, height: 90)
                    
                    Text(weapon.category.uppercased())
                        .font(.system(size: 11, weight: .bold))
                        .tracking(2)
                        .foregroundColor(.gray)
                }
            }
            .padding(.horizontal, 16)
            
            // Rank + Tier
            HStack(spacing: 16) {
                HStack(spacing: 8) {
                    Text("#\(weapon.rank)")
                        .font(.system(size: 28, weight: .black, design: .rounded))
                        .foregroundColor(weapon.tier.color)
                    Text("in Meta")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.gray)
                }
                
                Spacer()
                
                // Tier Badge Large
                Text(weapon.tier.rawValue)
                    .font(.system(size: 36, weight: .black, design: .rounded))
                    .foregroundColor(weapon.tier.color)
                    .frame(width: 60, height: 60)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .fill(weapon.tier.color.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(weapon.tier.color.opacity(0.3), lineWidth: 1.5)
                    )
            }
            .padding(.horizontal, 16)
            
            // Quick Stats Grid
            HStack(spacing: 10) {
                QuickStatCard(title: "Pick Rate", value: String(format: "%.1f%%", weapon.pickRate), icon: "chart.pie.fill", color: .orange)
                QuickStatCard(title: "K/D Ratio", value: String(format: "%.2f", weapon.kd), icon: "target", color: .green)
                QuickStatCard(title: "Win Rate", value: String(format: "%.1f%%", weapon.winRate), icon: "trophy.fill", color: .blue)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }
    
    var overviewContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Pick Rate Chart Placeholder
            VStack(alignment: .leading, spacing: 10) {
                Text("PICK RATE TREND")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.5)
                    .foregroundColor(.gray)
                    .padding(.horizontal, 16)
                
                PickRateChart(pickRate: weapon.pickRate, tierColor: weapon.tier.color)
                    .padding(.horizontal, 16)
            }
            .padding(.top, 16)
            
            // Why This Weapon
            VStack(alignment: .leading, spacing: 8) {
                Text("WHY THIS WEAPON")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.5)
                    .foregroundColor(.gray)
                
                Text("The \(weapon.name) stands out in Resurgence due to its excellent TTK at medium range, manageable recoil, and strong attachment options. Its high pick rate reflects its dominance in the current meta.")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(.white.opacity(0.8))
                    .lineSpacing(4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            
            // Pros & Cons
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("PROS")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundColor(.green)
                    
                    proConItem("Fast TTK", isPro: true)
                    proConItem("Low Recoil", isPro: true)
                    proConItem("Great Range", isPro: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                
                VStack(alignment: .leading, spacing: 6) {
                    Text("CONS")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(1)
                        .foregroundColor(.red)
                    
                    proConItem("Slow ADS", isPro: false)
                    proConItem("Heavy", isPro: false)
                    proConItem("Nerf Risk", isPro: false)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 40)
        }
    }
    
    var loadoutContent: some View {
        VStack(spacing: 0) {
            ForEach(Array(weapon.attachments.enumerated()), id: \.element.id) { index, attachment in
                HStack(spacing: 12) {
                    // Slot Number
                    Text("\(index + 1)")
                        .font(.system(size: 14, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                        .frame(width: 30, height: 30)
                        .background(
                            Circle()
                                .fill(weapon.tier.color.opacity(0.2))
                        )
                        .overlay(
                            Circle()
                                .stroke(weapon.tier.color.opacity(0.4), lineWidth: 1)
                        )
                    
                    VStack(alignment: .leading, spacing: 3) {
                        Text(attachment.slot.uppercased())
                            .font(.system(size: 9, weight: .bold))
                            .tracking(1)
                            .foregroundColor(.gray)
                        
                        Text(attachment.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                        
                        unlockBadge(for: attachment)
                    }
                    
                    Spacer()
                    
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.gray.opacity(0.5))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.white.opacity(0.03))
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
            
            // Copy Button
            Button {
                // Copy
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.on.doc.fill")
                    Text("COPY FULL LOADOUT")
                        .tracking(0.5)
                }
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.orange)
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 40)
        }
        .padding(.top, 16)
    }
    
    /// Renders the real unlock requirement carried on the attachment itself.
    /// Weapons without confirmed data (`.unknown`) show no badge rather than a
    /// fabricated level — see the note on `metaWeapons`.
    func unlockBadge(for attachment: WeaponAttachment) -> some View {
        Group {
            switch attachment.unlock {
            case .level(let level):
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 10))
                    Text("LEVEL \(level)")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.5)
                }
                .foregroundColor(.blue)
            case .armory:
                HStack(spacing: 4) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 10))
                    Text("ARMORY UNLOCK")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.5)
                }
                .foregroundColor(.purple)
            case .unknown:
                EmptyView()
            }
        }
        .padding(.top, 2)
    }
    
    var statsContent: some View {
        VStack(spacing: 12) {
            StatRow(label: "Total Games Played", value: formatNumber(weapon.gamesPlayed), color: .white)
            StatRow(label: "Average Kills", value: "6.8", color: .orange)
            StatRow(label: "Average Deaths", value: "4.9", color: .red)
            StatRow(label: "K/D Ratio", value: String(format: "%.2f", weapon.kd), color: .green)
            StatRow(label: "Win Rate", value: String(format: "%.1f%%", weapon.winRate), color: .blue)
            StatRow(label: "Pick Rate", value: String(format: "%.1f%%", weapon.pickRate), color: .orange)
            StatRow(label: "Top 5 Rate", value: "32.4%", color: .purple)
            StatRow(label: "Avg Damage", value: "1,247", color: .yellow)
        }
        .padding(.top, 16)
        .padding(.bottom, 40)
    }
    
    func proConItem(_ text: String, isPro: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isPro ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(isPro ? .green : .red)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.7))
        }
    }
    
    func formatNumber(_ num: Int) -> String {
        if num >= 1_000_000 {
            return String(format: "%.1fM", Double(num) / 1_000_000)
        } else if num >= 1_000 {
            return String(format: "%.0fK", Double(num) / 1_000)
        }
        return "\(num)"
    }
}

// MARK: - Detail Tab Bar

struct DetailTabBar: View {
    @Binding var selectedTab: WeaponDetailView.DetailTab
    
    var body: some View {
        HStack(spacing: 0) {
            ForEach(WeaponDetailView.DetailTab.allCases, id: \.self) { tab in
                Button {
                    withAnimation(.spring(response: 0.3)) {
                        selectedTab = tab
                    }
                } label: {
                    VStack(spacing: 6) {
                        Text(tab.rawValue)
                            .font(.system(size: 13, weight: selectedTab == tab ? .bold : .medium))
                            .foregroundColor(selectedTab == tab ? .orange : .gray)
                        
                        Rectangle()
                            .fill(selectedTab == tab ? .orange : .clear)
                            .frame(height: 2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.plain)
            }
        }
        .background(Color(red: 0.10, green: 0.10, blue: 0.13))
        .overlay(
            Divider()
                .background(Color.white.opacity(0.06)),
            alignment: .bottom
        )
    }
}

// MARK: - Quick Stat Card

struct QuickStatCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color
    
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundColor(color.opacity(0.7))
            
            Text(value)
                .font(.system(size: 18, weight: .black, design: .rounded))
                .foregroundColor(color)
            
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.gray)
                .tracking(0.5)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(color.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(color.opacity(0.15), lineWidth: 1)
                )
        )
    }
}

// MARK: - Pick Rate Chart

struct PickRateChart: View {
    let pickRate: Double
    let tierColor: Color
    
    // Simulated 7-day data
    var chartData: [Double] {
        let base = pickRate
        return [
            base * 0.85,
            base * 0.90,
            base * 0.88,
            base * 0.95,
            base * 0.92,
            base * 0.97,
            base
        ]
    }
    
    var body: some View {
        GeometryReader { geo in
            let maxVal = chartData.max() ?? 1
            let minVal = (chartData.min() ?? 0) * 0.9
            
            ZStack(alignment: .bottom) {
                // Grid lines
                ForEach(0..<4) { i in
                    let y = CGFloat(i) / 3
                    Rectangle()
                        .fill(Color.white.opacity(0.04))
                        .frame(height: 1)
                        .offset(y: -geo.size.height * y)
                }
                
                // Chart line
                Path { path in
                    let stepX = geo.size.width / CGFloat(chartData.count - 1)
                    
                    for (index, value) in chartData.enumerated() {
                        let x = CGFloat(index) * stepX
                        let normalized = (value - minVal) / (maxVal - minVal)
                        let y = geo.size.height * (1 - normalized)
                        
                        if index == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                }
                .stroke(
                    LinearGradient(
                        colors: [tierColor.opacity(0.8), tierColor],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                )
                
                // Gradient fill
                Path { path in
                    let stepX = geo.size.width / CGFloat(chartData.count - 1)
                    
                    path.move(to: CGPoint(x: 0, y: geo.size.height))
                    
                    for (index, value) in chartData.enumerated() {
                        let x = CGFloat(index) * stepX
                        let normalized = (value - minVal) / (maxVal - minVal)
                        let y = geo.size.height * (1 - normalized)
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    
                    path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                    path.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [tierColor.opacity(0.15), tierColor.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                
                // End dot
                let lastNormalized = (chartData.last! - minVal) / (maxVal - minVal)
                let lastY = geo.size.height * (1 - lastNormalized)
                
                Circle()
                    .fill(tierColor)
                    .frame(width: 8, height: 8)
                    .position(x: geo.size.width, y: lastY)
                    .shadow(color: tierColor.opacity(0.5), radius: 6)
            }
        }
        .frame(height: 120)
        .padding(.vertical, 8)
    }
}

// MARK: - Stat Row

struct StatRow: View {
    let label: String
    let value: String
    let color: Color
    
    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white.opacity(0.7))
            
            Spacer()
            
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundColor(color)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(0.03))
        )
        .padding(.horizontal, 16)
    }
}

// MARK: - Empty State

struct EmptyStateView: View {
    let searchText: String
    
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 32))
                .foregroundColor(.gray.opacity(0.5))
            
            Text("No weapons found")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white.opacity(0.6))
            
            Text("Try searching for \"\(searchText)\"")
                .font(.system(size: 13))
                .foregroundColor(.gray)
        }
        .padding(.top, 60)
    }
}

// MARK: - Loading View

struct LoadingView: View {
    @State private var isAnimating: Bool = false
    
    var body: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .stroke(Color.orange.opacity(0.1), lineWidth: 3)
                    .frame(width: 60, height: 60)
                
                Circle()
                    .trim(from: 0, to: 0.7)
                    .stroke(
                        AngularGradient(
                            colors: [.orange, .orange.opacity(0.3)],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round)
                    )
                    .frame(width: 60, height: 60)
                    .rotationEffect(.degrees(isAnimating ? 360 : 0))
            }
            
            Text("Loading Meta Data...")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.gray)
            
            Text("Fetching latest Resurgence stats")
                .font(.system(size: 12))
                .foregroundColor(.gray.opacity(0.6))
        }
        .onAppear {
            withAnimation(.linear(duration: 1.0).repeatForever(autoreverses: false)) {
                isAnimating = true
            }
        }
    }
}
