//
//  TitleBarSettings.swift
//  Observable, persisted store for the Title Bar customiser.
//

import SwiftUI

@MainActor @Observable
final class TitleBarSettings {
    static let shared = TitleBarSettings()
    private static let storageKey = "titlebar.config.v2"

    private(set) var config: TitleBarConfig

    private init() {
        config = Self.load()
    }

    /// The app's display name, used as the centred / brand title.
    static var appName: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleDisplayName"] as? String)
            ?? (info?["CFBundleName"] as? String)
            ?? "Home"
    }

    func update(_ change: (inout TitleBarConfig) -> Void) {
        var next = config
        change(&next)
        guard next != config else { return }
        config = next
        Self.save(next)
    }

    /// Switching style also applies that style's default for tab labels.
    func select(_ style: TitleBarStyle) {
        update {
            $0.style = style
            $0.showsTabLabels = style.defaultShowsLabels
        }
    }

    /// Set (or clear with nil) one tab's custom icon.
    func setTabIcon(_ base: String?, for tab: MainTab) {
        update {
            if let base { $0.tabIconOverrides[tab.storageKey] = base }
            else { $0.tabIconOverrides.removeValue(forKey: tab.storageKey) }
        }
    }

    func clearAllTabIcons() {
        update { $0.tabIconOverrides = [:] }
    }

    func reset() {
        config = TitleBarConfig()
        Self.save(config)
    }

    func binding<T: Sendable>(_ keyPath: WritableKeyPath<TitleBarConfig, T> & Sendable) -> Binding<T> {
        Binding(
            get: { self.config[keyPath: keyPath] },
            set: { value in self.update { $0[keyPath: keyPath] = value } }
        )
    }

    private static func load() -> TitleBarConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(TitleBarConfig.self, from: data)
        else { return TitleBarConfig() }
        return decoded
    }

    private static func save(_ config: TitleBarConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}
