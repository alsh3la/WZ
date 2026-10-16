//
//  TabIconView.swift
//  One tab glyph: icon pack + selected colouring + a symbol "replace" morph
//  when it flips between outline and filled.
//

import SwiftUI

struct TabIconView: View {
    let tab: MainTab
    let isSelected: Bool
    var size: CGFloat = 22
    /// nil = automatic (semibold selected / regular idle; Minimal goes lighter).
    var weight: Font.Weight? = nil
    var outlineWhenIdle = true
    var idleColor: Color = Color.white.opacity(0.85)

    @ObservedObject private var accentTheme = AccentThemeManager.shared
    private let settings = TitleBarSettings.shared

    var body: some View {
        let config = settings.config
        let filled = isSelected || !outlineWhenIdle
        Image(systemName: config.iconPack.symbol(for: tab, filled: filled))
            .font(.system(size: size, weight: weight ?? autoWeight(config.iconPack)))
            .foregroundStyle(fill(config.iconColoring))
            .shadow(color: glow(config.iconColoring), radius: 7)
            .contentTransition(.symbolEffect(.replace.downUp))
    }

    private func autoWeight(_ pack: TabIconPack) -> Font.Weight {
        if pack == .minimal { return isSelected ? .regular : .light }
        return isSelected ? .semibold : .regular
    }

    private func fill(_ coloring: TabIconColoring) -> AnyShapeStyle {
        guard isSelected else { return AnyShapeStyle(idleColor) }
        switch coloring {
        case .mono:
            return AnyShapeStyle(Color.white)
        case .accent:
            return AnyShapeStyle(accentTheme.current.accent)
        case .gradient:
            return AnyShapeStyle(LinearGradient(
                colors: [LibraryTheme.accentSoft, accentTheme.current.accent],
                startPoint: .top, endPoint: .bottom))
        }
    }

    private func glow(_ coloring: TabIconColoring) -> Color {
        isSelected && coloring != .mono ? accentTheme.current.accent.opacity(0.45) : .clear
    }
}

#Preview {
    HStack(spacing: 24) {
        TabIconView(tab: .inbox, isSelected: true)
        TabIconView(tab: .folder, isSelected: false)
        TabIconView(tab: .music, isSelected: true, outlineWhenIdle: false)
    }
    .padding()
    .background(Color.black)
}
