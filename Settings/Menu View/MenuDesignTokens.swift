//
//  MenuDesignTokens.swift
//  Menu tab: design token system.
//
//  Centralizes every color, spacing, radius, and font used by the Menu
//  screen and its sub-views behind a small protocol so the whole look
//  can be swapped (e.g. a future "light mode" or seasonal theme) by
//  handing SwiftUI a different token provider — no view code changes.
//

import SwiftUI

// MARK: - Token Structures

/// A background/foreground pair for a colored icon badge.
struct MenuAccentColors {
    var background: Color
    var foreground: Color
}

/// The fixed set of icon-badge accents available to tool rows.
/// Assigning a distinct accent per tool (rather than one blue for
/// everything) is what makes a grouped list scannable at a glance.
struct MenuAccentPalette {
    var purple: MenuAccentColors
    var teal: MenuAccentColors
    var blue: MenuAccentColors
    var coral: MenuAccentColors
    var pink: MenuAccentColors
    var amber: MenuAccentColors
    var neutral: MenuAccentColors
}

struct MenuColorTokens {
    var background: Color
    /// Dark navy-to-black wash behind the whole screen, top to bottom.
    var backgroundGradient: [Color]
    var groupBackground: Color
    var divider: Color
    var accent: Color
    var textPrimary: Color
    var textSecondary: Color
    var textEyebrow: Color
    /// Blue-to-purple wash used for the eyebrow label above the large title.
    var eyebrowGradient: [Color]
    var chevron: Color
    var destructive: Color
    var accents: MenuAccentPalette
}

struct MenuSpacingTokens {
    var sectionSpacing: CGFloat
    var rowVerticalPadding: CGFloat
    var rowHorizontalPadding: CGFloat
    var horizontalPadding: CGFloat
    var cardPadding: CGFloat
    var avatarSpacing: CGFloat
    var rowDividerInset: CGFloat
}

struct MenuRadiusTokens {
    var group: CGFloat
    var iconBadge: CGFloat
    var avatar: CGFloat
}

struct MenuTypographyTokens {
    var largeTitle: Font
    var eyebrow: Font
    var eyebrowTracking: CGFloat
    var sectionHeader: Font
    var title: Font
    var subtitle: Font
}

// MARK: - Token Protocol

/// Any type that can fully describe the Menu tab's visual language.
/// Conform to this to define an alternate theme.
protocol MenuTokenProviding {
    var colors: MenuColorTokens { get }
    var spacing: MenuSpacingTokens { get }
    var radii: MenuRadiusTokens { get }
    var typography: MenuTypographyTokens { get }
}

// MARK: - Default Theme

struct DefaultMenuTokens: MenuTokenProviding {
    let colors = MenuColorTokens(
        background: Color.black,
        backgroundGradient: [
            Color(red: 0.043, green: 0.055, blue: 0.086),
            Color(red: 0.024, green: 0.027, blue: 0.043),
            Color.black
        ],
        groupBackground: Color.white.opacity(0.05),
        divider: Color.white.opacity(0.08),
        accent: Color(red: 0.216, green: 0.478, blue: 0.918),
        textPrimary: Color.white,
        textSecondary: Color(red: 0.557, green: 0.557, blue: 0.576),
        textEyebrow: Color(red: 0.463, green: 0.463, blue: 0.502),
        eyebrowGradient: [
            Color(red: 0.478, green: 0.686, blue: 0.988),
            Color(red: 0.616, green: 0.545, blue: 0.973)
        ],
        chevron: Color(red: 0.282, green: 0.282, blue: 0.290),
        destructive: Color(red: 0.886, green: 0.294, blue: 0.294),
        accents: MenuAccentPalette(
            purple: MenuAccentColors(background: Color(red: 0.149, green: 0.129, blue: 0.361),
                                      foreground: Color(red: 0.686, green: 0.663, blue: 0.925)),
            teal: MenuAccentColors(background: Color(red: 0.016, green: 0.204, blue: 0.173),
                                    foreground: Color(red: 0.365, green: 0.792, blue: 0.647)),
            blue: MenuAccentColors(background: Color(red: 0.016, green: 0.173, blue: 0.325),
                                    foreground: Color(red: 0.522, green: 0.718, blue: 0.922)),
            coral: MenuAccentColors(background: Color(red: 0.290, green: 0.106, blue: 0.047),
                                     foreground: Color(red: 0.941, green: 0.600, blue: 0.482)),
            pink: MenuAccentColors(background: Color(red: 0.294, green: 0.082, blue: 0.157),
                                    foreground: Color(red: 0.929, green: 0.576, blue: 0.694)),
            amber: MenuAccentColors(background: Color(red: 0.255, green: 0.141, blue: 0.008),
                                     foreground: Color(red: 0.937, green: 0.624, blue: 0.153)),
            neutral: MenuAccentColors(background: Color(red: 0.173, green: 0.173, blue: 0.180),
                                       foreground: Color(red: 0.706, green: 0.698, blue: 0.663))
        )
    )

    let spacing = MenuSpacingTokens(
        sectionSpacing: 20,
        rowVerticalPadding: 11,
        rowHorizontalPadding: 14,
        horizontalPadding: 16,
        cardPadding: 14,
        avatarSpacing: 14,
        rowDividerInset: 58
    )

    let radii = MenuRadiusTokens(
        group: 14,
        iconBadge: 8,
        avatar: 999
    )

    let typography = MenuTypographyTokens(
        largeTitle: .system(size: 42, weight: .heavy, design: .rounded),
        eyebrow: .system(size: 13, weight: .bold, design: .rounded),
        eyebrowTracking: 2.5,
        sectionHeader: .system(size: 12, weight: .semibold),
        title: .system(size: 14.5, weight: .medium),
        subtitle: .system(size: 12, weight: .regular)
    )
}

// MARK: - Environment Wiring

private struct MenuTokensKey: EnvironmentKey {
    static let defaultValue: MenuTokenProviding = DefaultMenuTokens()
}

extension EnvironmentValues {
    var menuTokens: MenuTokenProviding {
        get { self[MenuTokensKey.self] }
        set { self[MenuTokensKey.self] = newValue }
    }
}

extension View {
    /// Injects a token provider into the environment for this view and its children.
    func menuTokens(_ tokens: MenuTokenProviding) -> some View {
        environment(\.menuTokens, tokens)
    }
}
