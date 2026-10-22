//
//  PerkTierListService.swift
//  Grim
//
//  Created by rs on 25/07/2026.
//


//
//  PerkTierListService.swift
//  Grim
//
//  Cache/fallback wrapper around PerkTierListWebScanner, same shape as
//  WeaponLoadoutService. Deliberately NO bundled fallback data this time
//  — the fake "hand-verified" bundled snapshot in WeaponLoadoutService is
//  what caused the last bug (silently masking a dead scanner for who
//  knows how long). Empty until the first successful scan; the view
//  shows a real empty/retry state instead of fabricated numbers.
//

import Foundation

actor PerkTierListService {
    static let shared = PerkTierListService()

    private let diskCacheURL: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("perks_tier_list.json")
    }()

    /// Fast path — disk cache only, never touches the network.
    func currentEntries() -> [PerkTierEntry] {
        loadFromDisk() ?? []
    }

    @discardableResult
    func refreshInBackground() async -> [PerkTierEntry] {
        let scanner = await PerkTierListWebScanner()
        do {
            let entries = try await scanner.scan()
            guard !entries.isEmpty else { return loadFromDisk() ?? [] }
            saveToDisk(entries)
            return entries
        } catch {
            // Keep whatever's cached; don't wipe good data on a bad run.
            return loadFromDisk() ?? []
        }
    }

    private func loadFromDisk() -> [PerkTierEntry]? {
        guard let data = try? Data(contentsOf: diskCacheURL) else { return nil }
        return try? JSONDecoder().decode([PerkTierEntry].self, from: data)
    }

    private func saveToDisk(_ entries: [PerkTierEntry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: diskCacheURL, options: .atomic)
    }
}
