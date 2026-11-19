//
//  XBlackTitleBar.swift
//  Grim
//
//  Created by rs on 17/11/2026.
//


//
//  XBlackTitleBar.swift
//  Upgraded pure-black X layout: accent-ringed avatar, centred name,
//  glass search button, and the two pages as a sliding accent pill switch.
//

import SwiftUI

struct XBlackTitleBar: View {
    let config: TitleBarConfig
    let page: TabPage
    let avatar: UIImage?
    let accent: Color
    let onPage: (TabPage) -> Void
    let onAvatar: () -> Void
    let onSearch: () -> Void

    private let style = TitleBarStyle.xBlack

    var body: some View {
        VStack(spacing: 0) {
            topRow
            TitleBarPageTabs(layout: .segmented, page: page,
                             primaryName: config.primaryTitle, secondaryName: config.secondaryTitle,
                             accent: accent, idleColor: style.idleTextColor, onSelect: onPage)
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .padding(.bottom, 10)
        }
        .barChrome(background: style.barBackground, hairline: style.topHairline, edge: .top)
    }

    private var topRow: some View {
        ZStack {
            Text(TitleBarSettings.appName)
                .font(.system(size: 18, weight: .heavy, design: .rounded))
                .tracking(-0.3)
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 60)
            HStack(spacing: 0) {
                if config.showsAvatar {
                    TitleBarAvatar(image: avatar, size: 30, action: onAvatar)
                        .overlay(
                            Circle()
                                .stroke(
                                    LinearGradient(colors: [accent, accent.opacity(0.35)],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                                    lineWidth: 1.5
                                )
                                .frame(width: 36, height: 36)
                                .allowsHitTesting(false)
                        )
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
                Spacer(minLength: 0)
                if config.showsSearch {
                    glassButton(symbol: "magnifyingglass", label: "Search", action: onSearch)
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 48)
    }

    private func glassButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            if config.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .overlay(
                    Circle().stroke(
                        LinearGradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0.04)],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 1
                    )
                )
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TabPressStyle())
        .accessibilityLabel(label)
    }
}

#Preview {
    XBlackTitleBar(config: TitleBarConfig(), page: .primary, avatar: nil, accent: Color(hex: 0x1D9BF0),
                   onPage: { _ in }, onAvatar: {}, onSearch: {})
}