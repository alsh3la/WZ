//
//  SocialTabBar.swift
//  Full-width flat tab bar shell: 49pt content, background bleeding under the
//  home indicator, hairline on top. Content = four slots + the swap button.
//

import SwiftUI

struct SocialTabBar<Content: View>: View {
    let style: TitleBarStyle
    private let content: Content

    init(style: TitleBarStyle, @ViewBuilder content: () -> Content) {
        self.style = style
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 0) { content }
            .padding(.horizontal, 4)
            .frame(minHeight: 49)
            .barChrome(background: style.barBackground, hairline: style.bottomHairline, edge: .bottom)
    }
}

#Preview {
    SocialTabBar(style: .youtube) {
        SocialTabItem(tab: .inbox, isSelected: true, style: .youtube, showsLabel: true)
        SocialTabItem(tab: .tvShows, isSelected: false, style: .youtube, showsLabel: true)
        SocialSwapButton(style: .youtube, page: .primary, pulse: false, accent: .red) {}
        SocialTabItem(tab: .folder, isSelected: false, style: .youtube, showsLabel: true)
        SocialTabItem(tab: .menu, isSelected: false, style: .youtube, showsLabel: true)
    }
}
