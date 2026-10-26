//
//  MenuViewModifiers.swift
//  Menu tab: reusable view modifiers built on MenuDesignTokens.
//

import SwiftUI

// MARK: - Grouped Section

/// iOS Settings-style grouped container: one rounded surface holding
/// several rows, hairline dividers between them (inset past the icon),
/// no divider after the last row. Rows are supplied as a plain array
/// of closures so a section can mix row kinds without extra plumbing.
struct MenuGroupedSection<Content: View>: View {
    @Environment(\.menuTokens) private var tokens
    /// Pass `false` for a section that should sit directly on the screen
    /// background (no fill, no border) — e.g. the Settings profile block.
    var showsBackground: Bool = true
    @ViewBuilder var content: Content

    init(showsBackground: Bool = true, @ViewBuilder content: () -> Content) {
        self.showsBackground = showsBackground
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background {
            if showsBackground {
                RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                    .fill(tokens.colors.groupBackground)
            }
        }
        .overlay {
            if showsBackground {
                RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                    .strokeBorder(tokens.colors.divider, lineWidth: 0.5)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous))
    }
}

/// Hairline divider inset to start after the icon badge, matching the
/// native grouped-list look. Place between rows, never after the last one.
struct MenuRowDivider: View {
    @Environment(\.menuTokens) private var tokens

    var body: some View {
        tokens.colors.divider
            .frame(height: 0.5)
            .padding(.leading, tokens.spacing.rowDividerInset)
    }
}

// MARK: - Section Header

/// Uppercased, muted eyebrow-style header sitting above a grouped section.
struct MenuSectionHeaderStyle: ViewModifier {
    @Environment(\.menuTokens) private var tokens

    func body(content: Content) -> some View {
        content
            .font(tokens.typography.sectionHeader)
            .foregroundColor(tokens.colors.textSecondary)
            .textCase(.uppercase)
            .tracking(0.4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}

// MARK: - Screen Background

/// Applies the screen's background: a custom image (dimmed for legibility)
/// when the user has set one in Settings, otherwise the flat token color.
struct MenuScreenBackground: ViewModifier {
    @Environment(\.menuTokens) private var tokens
    var backgroundImage: UIImage?

    func body(content: Content) -> some View {
        content
            .background(
                ZStack {
                    LinearGradient(
                        colors: tokens.colors.backgroundGradient,
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    if let backgroundImage {
                        Image(uiImage: backgroundImage)
                            .resizable()
                            .scaledToFill()
                            .overlay(Color.black.opacity(0.45))
                    }
                }
                .ignoresSafeArea()
            )
    }
}

// MARK: - Card (used by Settings' standalone preview blocks)

struct MenuCardBackground: ViewModifier {
    @Environment(\.menuTokens) private var tokens

    func body(content: Content) -> some View {
        content
            .padding(tokens.spacing.cardPadding)
            .background(
                RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                    .fill(tokens.colors.groupBackground)
            )
    }
}

// MARK: - Pressable Row

/// Subtle scale-down feedback for tappable rows, used in place of the
/// default button highlight so rows still feel interactive without a
/// system highlight breaking the grouped background.
struct PressableRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background(configuration.isPressed ? Color.white.opacity(0.06) : Color.clear)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - View Extensions

extension View {
    func menuCardStyle() -> some View {
        modifier(MenuCardBackground())
    }

    func menuSectionHeaderStyle() -> some View {
        modifier(MenuSectionHeaderStyle())
    }

    func menuScreenBackground(image: UIImage?) -> some View {
        modifier(MenuScreenBackground(backgroundImage: image))
    }
}
