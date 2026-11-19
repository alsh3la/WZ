//
//  TitleBarConfig.swift
//  Everything the Title Bar customiser can change, stored as one Codable value.
//

import Foundation

struct TitleBarConfig: Codable, Equatable, Sendable {
    static let defaultPrimaryName = "Home"
    static let defaultSecondaryName = "Explore"

    var style: TitleBarStyle = .classic
    var showsTitleBar = false
    var showsAvatar = true
    var showsSearch = true
    /// Beta: bottom tab bar lifts into a floating pill while the content is scrolled.
    var floatingTabBar = false
    var showsTabLabels = false
    var haptics = true
    var iconPack: TabIconPack = .classic
    var iconColoring: TabIconColoring = .mono
    var swapIcon: SwapIcon = .arrows
    var primaryPageName = defaultPrimaryName
    var secondaryPageName = defaultSecondaryName
    /// Per-tab icon picks: MainTab.storageKey -> base SF Symbol name. Missing = use the icon pack.
    var tabIconOverrides: [String: String] = [:]

    init() {}

    /// Missing keys (older saved configs) fall back to defaults instead of resetting everything.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TitleBarConfig()
        style = try c.decodeIfPresent(TitleBarStyle.self, forKey: .style) ?? d.style
        showsTitleBar = try c.decodeIfPresent(Bool.self, forKey: .showsTitleBar) ?? d.showsTitleBar
        showsAvatar = try c.decodeIfPresent(Bool.self, forKey: .showsAvatar) ?? d.showsAvatar
        showsSearch = try c.decodeIfPresent(Bool.self, forKey: .showsSearch) ?? d.showsSearch
        floatingTabBar = try c.decodeIfPresent(Bool.self, forKey: .floatingTabBar) ?? d.floatingTabBar
        showsTabLabels = try c.decodeIfPresent(Bool.self, forKey: .showsTabLabels) ?? d.showsTabLabels
        haptics = try c.decodeIfPresent(Bool.self, forKey: .haptics) ?? d.haptics
        iconPack = try c.decodeIfPresent(TabIconPack.self, forKey: .iconPack) ?? d.iconPack
        iconColoring = try c.decodeIfPresent(TabIconColoring.self, forKey: .iconColoring) ?? d.iconColoring
        swapIcon = try c.decodeIfPresent(SwapIcon.self, forKey: .swapIcon) ?? d.swapIcon
        primaryPageName = try c.decodeIfPresent(String.self, forKey: .primaryPageName) ?? d.primaryPageName
        secondaryPageName = try c.decodeIfPresent(String.self, forKey: .secondaryPageName) ?? d.secondaryPageName
        tabIconOverrides = try c.decodeIfPresent([String: String].self, forKey: .tabIconOverrides) ?? d.tabIconOverrides
    }

    /// Blank names fall back to the defaults so the bar never shows an empty tab.
    var primaryTitle: String { Self.clean(primaryPageName, fallback: Self.defaultPrimaryName) }
    var secondaryTitle: String { Self.clean(secondaryPageName, fallback: Self.defaultSecondaryName) }

    private static func clean(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }
}
