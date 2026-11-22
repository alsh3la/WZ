//
//  APIKeyBackupFilter.swift
//  Grim · API Keys
//
//  UserDefaults names that must never enter a Full App Backup, or be restored from an old one
//  (ROADMAP.md F3). Used by SettingsArchive.swift (PATCHES.md §3).
//

import Foundation

nonisolated enum APIKeyBackupFilter {
    static func isExcluded(_ defaultsKey: String) -> Bool {
        defaultsKey.hasPrefix("apikeys.") || LegacyKeyReader.allKeyNames.contains(defaultsKey)
    }
}
