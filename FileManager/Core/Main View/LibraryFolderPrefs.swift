//
//  LibraryFolderPrefs.swift
//  Optional per-folder view mode / sort order. A folder without an override follows the
//  global defaults (the same @AppStorage values as before).
//

import Foundation

struct LibraryFolderPref: Codable, Equatable {
    var mode: LibraryViewMode
    var sort: LibrarySort
    var reversed: Bool
}

enum LibraryFolderPrefs {
    private static let storeKey = "library.folderPrefs"

    /// Path relative to Documents ("" = the root), so it survives container path changes.
    private static func relative(_ url: URL) -> String {
        let base = LibraryStore.documents.resolvingSymlinksInPath().path
        let full = url.resolvingSymlinksInPath().path
        return full.hasPrefix(base) ? String(full.dropFirst(base.count)) : full
    }

    private static func all() -> [String: LibraryFolderPref] {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let map = try? JSONDecoder().decode([String: LibraryFolderPref].self, from: data) else { return [:] }
        return map
    }

    private static func write(_ map: [String: LibraryFolderPref]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(map), forKey: storeKey)
    }

    static func load(_ url: URL) -> LibraryFolderPref? { all()[relative(url)] }

    /// Pass nil to remove the override (the folder goes back to the defaults).
    static func save(_ pref: LibraryFolderPref?, for url: URL) {
        var map = all()
        map[relative(url)] = pref
        write(map)
    }

    /// Drops overrides for folders that no longer exist.
    static func prune() {
        let map = all()
        let docs = LibraryStore.documents
        let kept = map.filter { key, _ in
            key.isEmpty || FileManager.default.fileExists(atPath: docs.path + key)
                || LibraryMounts.shared.contains(URL(fileURLWithPath: key))   // keep prefs of mounted folders
        }
        if kept.count != map.count { write(kept) }
    }
}
