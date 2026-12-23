//
//  AddonMove.swift
//  Grim
//
//  Re-configuring an add-on gives it a new manifest link, and that link is part of every key the app stores
//  ("<manifest link>|<type>|<item>", "<manifest link>|<episode>"). Without this, watch progress, favorites,
//  posters, layouts, links and downloads would stay under the old link and look lost.
//

import Foundation

enum AddonMove {
    private static let defaultsKey = "grim.addons.moved"

    /// Old link -> current link. Kept so data another device still has under the old link lands in the right place.
    static var known: [String: String] {
        get { (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    static func remember(from old: String, to new: String) {
        var all = known
        all[new] = nil                                              // moved back to a link it once had
        for (k, v) in all where v == old { all[k] = new }           // A -> B, then B -> C: A -> C
        all[old] = new
        known = all
    }

    /// The same key under the new link; nil when it doesn't belong to the old one.
    static func key(_ key: String, from old: String, to new: String) -> String? {
        guard key.hasPrefix(old + "|") else { return nil }
        return new + key.dropFirst(old.count)
    }

    /// Records with their ids moved. When both links have a record of a title, the newer one is kept.
    /// nil when nothing belonged to the old link.
    static func records<T>(_ records: [String: T], from old: String, to new: String,
                           id: WritableKeyPath<T, String>, updated: KeyPath<T, Date>) -> [String: T]? {
        var out = records
        var changed = false
        for (k, value) in records {
            guard let moved = key(k, from: old, to: new) else { continue }
            changed = true
            out[k] = nil
            if let there = out[moved], there[keyPath: updated] >= value[keyPath: updated] { continue }
            var v = value
            v[keyPath: id] = moved
            out[moved] = v
        }
        return changed ? out : nil
    }
}

extension StreamingHub {
    /// Call after an add-on's link was replaced: everything stored under `old` moves to `new`.
    func moveAddon(from old: String, to new: String) {
        guard old != new else { return }
        AddonMove.remember(from: old, to: new)
        moveStoredData(from: old, to: new)
        progressVersionChanged()
    }

    /// After a sync brought in data from a device that still uses an old link.
    /// A link that is installed again is left alone: its data belongs to it.
    func reapplyAddonMoves() async {
        for (old, new) in AddonMove.known {
            guard await !client.isInstalled(old) else { continue }
            moveStoredData(from: old, to: new)
        }
        progressVersionChanged()
    }

    private func moveStoredData(from old: String, to new: String) {
        engine.progress.moveAddon(from: old, to: new)
        engine.moveAddon(from: old, to: new)
        history.moveAddon(from: old, to: new)
        favorites.moveAddon(from: old, to: new)
        collections.moveAddon(from: old, to: new)
        posters.moveAddon(from: old, to: new)
        backdrops.moveAddon(from: old, to: new)
        links.moveAddon(from: old, to: new)
        SeasonLayoutStore.shared.moveAddon(from: old, to: new)
        UpcomingStore.shared.moveAddon(from: old, to: new)
        DownloadManager.shared.moveAddon(from: old, to: new)
    }
}
