//
//  SocialSwapButton.swift
//  The centre page-swap button in each flat style: TikTok's cyan/red-edged
//  tile, YouTube's outlined ring, X's accent dot, X Black's bare blue→violet gradient glyph.
//  The glyph is user-selectable (SwapIconCatalog.swift).
//

import SwiftUI

struct SocialSwapButton: View {
    let style: TitleBarStyle
    let page: TabPage
    let pulse: Bool
    let accent: Color
    var icon: SwapIcon = .arrows
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            glyph
                .scaleEffect(pulse ? 1.12 : 1.0)
                .frame(maxWidth: .infinity, minHeight: 49)
                .contentShape(Rectangle())
        }
        .buttonStyle(TabPressStyle())
        .accessibilityLabel("Switch page")
        .accessibilityHint(page == .primary ? "Shows the second set of tabs" : "Shows the first set of tabs")
    }

    @ViewBuilder
    private var glyph: some View {
        switch style {
        case .tiktok: tikTokTile
        case .youtube: ring
        case .xBlack: gradientGlyph
        default: accentDot
        }
    }

    private func arrows(size: CGFloat, weight: Font.Weight) -> some View {
        SwapGlyph(icon: icon, page: page, size: size, weight: weight)
    }

    private func tile(_ fill: Color, dx: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(fill)
            .frame(width: 44, height: 30)
            .offset(x: dx)
    }

    private var tikTokTile: some View {
        ZStack {
            tile(Color(hex: 0x25F4EE), dx: -3)
            tile(Color(hex: 0xFE2C55), dx: 3)
            tile(.white, dx: 0)
            arrows(size: 15, weight: .heavy).foregroundStyle(.black)
        }
    }

    private var ring: some View {
        Circle()
            .stroke(Color.white, lineWidth: 1.5)
            .frame(width: 36, height: 36)
            .overlay(arrows(size: 15, weight: .bold).foregroundStyle(.white))
    }

    private var accentDot: some View {
        Circle()
            .fill(accent)
            .frame(width: 38, height: 38)
            .overlay(arrows(size: 15, weight: .bold).foregroundStyle(.white))
            .shadow(color: accent.opacity(0.4), radius: pulse ? 10 : 5, y: 2)
    }

    /// X Black: no backing shape — just the glyph itself, painted with a
    /// blue → violet gradient and a soft violet glow that flares on each swap.
    private var gradientGlyph: some View {
        let blue = Color(hex: 0x6EA8FF)
        let violet = Color(hex: 0x7B5CFF)
        return arrows(size: 22, weight: .heavy)
            .foregroundStyle(
                LinearGradient(colors: [blue, violet],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .shadow(color: violet.opacity(pulse ? 0.7 : 0.45), radius: pulse ? 12 : 7)
            .frame(width: 54, height: 40)
    }
}
