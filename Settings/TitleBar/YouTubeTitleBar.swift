//
//  YouTubeTitleBar.swift
//  YouTube-style: brand mark + name left, search + avatar right,
//  and the two pages as category chips underneath.
//

import SwiftUI

struct YouTubeTitleBar: View {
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
            TitleBarPageTabs(layout: .chips, page: page,
                             primaryName: config.primaryTitle, secondaryName: config.secondaryTitle,
                             onSelect: onPage)
        }
        .barChrome(background: TitleBarStyle.youtube.barBackground, hairline: nil, edge: .top)
    }

    private var topRow: some View {
        HStack(spacing: 0) {
            brand
            Spacer(minLength: 8)
            if config.showsSearch {
                TitleBarIconButton(symbol: "magnifyingglass", label: "Search", action: onSearch)
            }
            if config.showsAvatar {
                TitleBarAvatar(image: avatar, size: 26, action: onAvatar)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 48)
    }

    private var brand: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(accent)
                .frame(width: 29, height: 20)
                .overlay(
                    Image(systemName: "play.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                )
            Text(TitleBarSettings.appName)
                .font(.system(size: 20, weight: .semibold))
                .tracking(-0.9)
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    YouTubeTitleBar(config: TitleBarConfig(), page: .primary, avatar: nil, accent: .red,
                    onPage: { _ in }, onAvatar: {}, onSearch: {})
}
