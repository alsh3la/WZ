//
//  SocialTabItem.swift
//  One flat tab-bar item: outline icon when idle, filled when selected,
//  optional 10pt label.
//

import SwiftUI

struct SocialTabItem: View {
    let tab: MainTab
    let isSelected: Bool
    let style: TitleBarStyle
    let showsLabel: Bool

    var body: some View {
        VStack(spacing: 3) {
            TabIconView(tab: tab, isSelected: isSelected, idleColor: tint)
                .frame(height: 26)
                .scaleEffect(isSelected ? 1.06 : 1.0)
            if showsLabel {
                Text(tab.label)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, minHeight: 49)
        .contentShape(Rectangle())
        .animation(.spring(response: 0.3, dampingFraction: 0.65), value: isSelected)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tab.label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var tint: Color {
        if isSelected { return .white }
        switch style {
        case .x:       return Color(hex: 0x71767B)
        case .tiktok:  return Color.white.opacity(0.6)
        default:       return Color.white.opacity(0.85)
        }
    }
}
