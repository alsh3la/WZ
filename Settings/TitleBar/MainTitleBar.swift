//
//  MainTitleBar.swift
//  Picks the title bar for the selected style and feeds it the live profile photo,
//  accent colour and page names. Renders nothing for `.classic`.
//

import SwiftUI

struct MainTitleBar: View {
    /// nil = use the saved style.
    var style: TitleBarStyle? = nil
    let page: TabPage
    let onPage: (TabPage) -> Void
    let onAvatar: () -> Void
    let onSearch: () -> Void

    @ObservedObject private var appSettings = AppSettingsStore.shared
    @ObservedObject private var accentTheme = AccentThemeManager.shared
    private let settings = TitleBarSettings.shared

    var body: some View {
        let config = settings.config
        let avatar = appSettings.profileImage
        let accent = accentTheme.current.accent
        switch style ?? config.style {
        case .classic:
            EmptyView()
        case .x:
            XTitleBar(config: config, page: page, avatar: avatar, accent: accent,
                      onPage: onPage, onAvatar: onAvatar, onSearch: onSearch)
        case .xBlack:
            XBlackTitleBar(config: config, page: page, avatar: avatar, accent: accent,
                           onPage: onPage, onAvatar: onAvatar, onSearch: onSearch)
        case .tiktok:
            TikTokTitleBar(config: config, page: page, avatar: avatar,
                           onPage: onPage, onAvatar: onAvatar, onSearch: onSearch)
        case .youtube:
            YouTubeTitleBar(config: config, page: page, avatar: avatar, accent: accent,
                            onPage: onPage, onAvatar: onAvatar, onSearch: onSearch)
        }
    }
}
