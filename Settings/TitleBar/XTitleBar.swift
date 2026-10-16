//
//  XTitleBar.swift
//  Grim
//
//  Created by rs on 16/10/2026.
//


//
//  XTitleBar.swift
//  X-style: avatar left, centred name, search right, full-width underlined page tabs.
//

import SwiftUI

struct XTitleBar: View {
    let config: TitleBarConfig
    let page: TabPage
    let avatar: UIImage?
    let accent: Color
    let onPage: (TabPage) -> Void
    let onAvatar: () -> Void
    let onSearch: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            topRow
            TitleBarPageTabs(layout: .fullWidth, page: page,
                             primaryName: config.primaryTitle, secondaryName: config.secondaryTitle,
                             accent: accent, onSelect: onPage)
        }
        .barChrome(background: TitleBarStyle.x.barBackground,
                   hairline: TitleBarStyle.x.topHairline, edge: .top)
    }

    private var topRow: some View {
        ZStack {
            Text(TitleBarSettings.appName)
                .font(.system(size: 17, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 56)
            HStack(spacing: 0) {
                if config.showsAvatar {
                    TitleBarAvatar(image: avatar, size: 32, action: onAvatar)
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
                Spacer(minLength: 0)
                if config.showsSearch {
                    TitleBarIconButton(symbol: "magnifyingglass", label: "Search", action: onSearch)
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 44)
    }
}
