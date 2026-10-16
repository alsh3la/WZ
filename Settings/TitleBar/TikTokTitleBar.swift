//
//  TikTokTitleBar.swift
//  TikTok-style: centred "Home | Explore" switch with a short underline,
//  avatar left and search right. No hairline (the real bar floats on content).
//

import SwiftUI

struct TikTokTitleBar: View {
    let config: TitleBarConfig
    let page: TabPage
    let avatar: UIImage?
    let onPage: (TabPage) -> Void
    let onAvatar: () -> Void
    let onSearch: () -> Void

    var body: some View {
        ZStack {
            TitleBarPageTabs(layout: .centered, page: page,
                             primaryName: config.primaryTitle, secondaryName: config.secondaryTitle,
                             onSelect: onPage)
            HStack(spacing: 0) {
                if config.showsAvatar {
                    TitleBarAvatar(image: avatar, size: 28, action: onAvatar)
                }
                Spacer(minLength: 0)
                if config.showsSearch {
                    TitleBarIconButton(symbol: "magnifyingglass", label: "Search", action: onSearch)
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 44)
        .barChrome(background: TitleBarStyle.tiktok.barBackground, hairline: nil, edge: .top)
    }
}

#Preview {
    TikTokTitleBar(config: TitleBarConfig(), page: .primary, avatar: nil,
                   onPage: { _ in }, onAvatar: {}, onSearch: {})
}
