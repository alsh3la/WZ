//
//  AccentTheme.swift
//  Grim
//
//  Created by rs on 15/10/2026.
//


//
//  AccentTheme.swift
//  Grim
//
//  Accent Theme Manager.
//  • AccentTheme         – one color set (accent, soft, tile, fab, header gradient)
//  • AccentThemeManager  – the selected theme, saved in UserDefaults
//  • AccentThemeView     – Settings screen: preview, preset swatches, custom color
//
//  Read by LibraryTheme.swift and AppHeaderTheme.swift, and applied app-wide
//  (tint + refresh) from MainTab.swift.
//

import SwiftUI
import UIKit

// MARK: - Theme

struct AccentTheme: Identifiable, Equatable {
    let id: String
    let name: String
    /// Links, toggles, selected chips, buttons.
    let accent: Color
    /// Icons drawn on tiles.
    let soft: Color
    /// Icon tile background.
    let tile: Color
    /// Floating + / swap button.
    let fab: Color
    /// "EYEBROW" labels above large titles.
    let gradientStart: Color
    let gradientEnd: Color

    var gradient: [Color] { [gradientStart, gradientEnd] }

    static let defaultID = "ocean"

    static let presets: [AccentTheme] = [
        AccentTheme(id: "ocean", name: "Ocean",
                    accent: Color(hex: 0x4978E2), soft: Color(hex: 0x8FB5E6), tile: Color(hex: 0x112B50),
                    fab: Color(hex: 0x71B1F2), gradientStart: Color(hex: 0x7AAFFC), gradientEnd: Color(hex: 0x5CD1FA)),
        AccentTheme(id: "sky", name: "Sky",
                    accent: Color(hex: 0x38A8F0), soft: Color(hex: 0x9AD6FA), tile: Color(hex: 0x0C3050),
                    fab: Color(hex: 0x5CC0FA), gradientStart: Color(hex: 0x5CD1FA), gradientEnd: Color(hex: 0x458CFF)),
        AccentTheme(id: "emerald", name: "Emerald",
                    accent: Color(hex: 0x2FA36B), soft: Color(hex: 0x7FD6A8), tile: Color(hex: 0x0F3A2A),
                    fab: Color(hex: 0x52C690), gradientStart: Color(hex: 0x6EE7B7), gradientEnd: Color(hex: 0x38BDF8)),
        AccentTheme(id: "teal", name: "Teal",
                    accent: Color(hex: 0x1FA3A8), soft: Color(hex: 0x76D3D6), tile: Color(hex: 0x0B3A3D),
                    fab: Color(hex: 0x45C3C8), gradientStart: Color(hex: 0x5EEAD4), gradientEnd: Color(hex: 0x60A5FA)),
        AccentTheme(id: "sunset", name: "Sunset",
                    accent: Color(hex: 0xE8742C), soft: Color(hex: 0xF5B27A), tile: Color(hex: 0x4A2410),
                    fab: Color(hex: 0xF59A55), gradientStart: Color(hex: 0xFDBA74), gradientEnd: Color(hex: 0xF87141)),
        AccentTheme(id: "gold", name: "Gold",
                    accent: Color(hex: 0xD4A017), soft: Color(hex: 0xF0CF73), tile: Color(hex: 0x4A3A0A),
                    fab: Color(hex: 0xE8BB3C), gradientStart: Color(hex: 0xFDE68A), gradientEnd: Color(hex: 0xFB923C)),
        AccentTheme(id: "midnight", name: "Midnight",
                    accent: Color(hex: 0x2F54C8), soft: Color(hex: 0x8AA4F0), tile: Color(hex: 0x0C1840),
                    fab: Color(hex: 0x5578E8), gradientStart: Color(hex: 0x7A9CFB), gradientEnd: Color(hex: 0x38BDF8)),
        AccentTheme(id: "crimson", name: "Crimson",
                    accent: Color(hex: 0xD15651), soft: Color(hex: 0xE8A09D), tile: Color(hex: 0x4A1816),
                    fab: Color(hex: 0xE57873), gradientStart: Color(hex: 0xFCA5A5), gradientEnd: Color(hex: 0xFDBA74)),
        AccentTheme(id: "graphite", name: "Graphite",
                    accent: Color(hex: 0x8E8E93), soft: Color(hex: 0xC7C7CC), tile: Color(hex: 0x2C2C2E),
                    fab: Color(hex: 0xAEAEB2), gradientStart: Color(hex: 0xD1D5DB), gradientEnd: Color(hex: 0x9CA3AF))
    ]

    /// Builds a full theme from one picked color.
    static func custom(from color: Color) -> AccentTheme {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getHue(&h, saturation: &s, brightness: &b, alpha: &a)

        func make(_ hue: CGFloat, _ sat: CGFloat, _ bri: CGFloat) -> Color {
            Color(hue: Double(hue.truncatingRemainder(dividingBy: 1)),
                  saturation: Double(min(max(sat, 0), 1)),
                  brightness: Double(min(max(bri, 0), 1)))
        }
        return AccentTheme(
            id: "custom", name: "Custom",
            accent: make(h, s, max(b, 0.55)),          // stays readable on the dark UI
            soft: make(h, s * 0.45, 0.95),
            tile: make(h, min(s, 0.85), 0.30),
            fab: make(h, s * 0.65, 0.98),
            gradientStart: make(h, s * 0.5, 1.0),
            gradientEnd: make(h + 0.95, s * 0.6, 1.0)      // hue -0.05 (mod 1): drifts toward cyan
        )
    }
}

// MARK: - Manager

final class AccentThemeManager: ObservableObject {
    static let shared = AccentThemeManager()

    private let idKey = "accent.theme.id"
    private let customKey = "accent.theme.customHex"

    @Published private(set) var current: AccentTheme
    /// Bumped on every change; MainTab uses it to refresh screens that read the theme.
    @Published private(set) var revision = 0
    private(set) var customColor: Color

    private init() {
        let defaults = UserDefaults.standard
        let hex = (defaults.object(forKey: "accent.theme.customHex") as? Int) ?? 0x4978E2
        let custom = Color(hex: UInt32(truncatingIfNeeded: hex))
        customColor = custom
        current = Self.resolve(id: defaults.string(forKey: "accent.theme.id") ?? AccentTheme.defaultID,
                               custom: custom)
    }

    private static func resolve(id: String, custom: Color) -> AccentTheme {
        if id == "custom" { return .custom(from: custom) }
        return AccentTheme.presets.first { $0.id == id } ?? AccentTheme.presets[0]
    }

    var isDefault: Bool { current.id == AccentTheme.defaultID }

    func select(_ id: String) {
        guard let theme = AccentTheme.presets.first(where: { $0.id == id }) else { return }
        UserDefaults.standard.set(id, forKey: idKey)
        current = theme
        revision += 1
    }

    func applyCustom(_ color: Color) {
        UserDefaults.standard.set(Self.hex(of: color), forKey: customKey)
        UserDefaults.standard.set("custom", forKey: idKey)
        customColor = color
        current = .custom(from: color)
        revision += 1
    }

    func reset() { select(AccentTheme.defaultID) }

    private static func hex(of color: Color) -> Int {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Int((r * 255).rounded()) << 16) | (Int((g * 255).rounded()) << 8) | Int((b * 255).rounded())
    }
}

// MARK: - Settings screen

struct AccentThemeView: View {
    @ObservedObject private var manager = AccentThemeManager.shared
    @Environment(\.menuTokens) private var tokens

    @State private var customDraft: Color = AccentThemeManager.shared.customColor
    @State private var previewToggle = true

    private let columns = [GridItem(.adaptive(minimum: 78), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                header
                previewSection
                presetsSection
                customSection
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .menuScreenBackground(image: nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("APPEARANCE · COLOR")
                .font(tokens.typography.eyebrow)
                .tracking(tokens.typography.eyebrowTracking)
                .foregroundStyle(
                    LinearGradient(colors: manager.current.gradient,
                                   startPoint: .leading, endPoint: .trailing)
                )
            Text("Accent Theme")
                .font(tokens.typography.largeTitle)
                .foregroundColor(tokens.colors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.top, 4)
    }

    // MARK: Preview

    private var previewSection: some View {
        let theme = manager.current
        return VStack(alignment: .leading, spacing: 6) {
            Text("Preview").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(theme.soft)
                            .frame(width: 40, height: 40)
                            .background(theme.tile, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(theme.name)
                                .font(tokens.typography.title)
                                .foregroundColor(tokens.colors.textPrimary)
                            Text("Icons, toggles and buttons use this color")
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.textSecondary)
                        }
                        Spacer(minLength: 0)
                    }

                    Toggle(isOn: $previewToggle) {
                        Text("Sample toggle")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textPrimary)
                    }
                    .tint(theme.accent)

                    HStack(spacing: 10) {
                        Text("Primary")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(theme.accent))

                        Text("Selected")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(theme.fab))

                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(LinearGradient(colors: [theme.fab, theme.accent],
                                                                     startPoint: .topLeading,
                                                                     endPoint: .bottomTrailing)))
                    }
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    // MARK: Presets

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Presets").menuSectionHeaderStyle()

            MenuGroupedSection {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(AccentTheme.presets) { theme in
                        swatch(theme)
                    }
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }

    private func swatch(_ theme: AccentTheme) -> some View {
        let selected = manager.current.id == theme.id
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            manager.select(theme.id)
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [theme.accent, theme.gradientEnd],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    Circle()
                        .strokeBorder(selected ? Color.white : Color.white.opacity(0.12),
                                      lineWidth: selected ? 3 : 1)
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)
                    }
                }
                .frame(width: 52, height: 52)

                Text(theme.name)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(selected ? tokens.colors.textPrimary : tokens.colors.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    // MARK: Custom

    private var customSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Custom").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 14) {
                    ColorPicker(selection: $customDraft, supportsOpacity: false) {
                        Text("Pick your own color")
                            .font(tokens.typography.title)
                            .foregroundColor(tokens.colors.textPrimary)
                    }

                    HStack {
                        Button {
                            manager.applyCustom(customDraft)
                        } label: {
                            Text(manager.current.id == "custom" ? "Update Custom Color" : "Apply Custom Color")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundColor(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 9)
                                .background(Capsule().fill(manager.current.accent))
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        if !manager.isDefault {
                            Button("Reset", role: .destructive) { manager.reset() }
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.destructive)
                        }
                    }

                    Text("Applying a color rebuilds the screens so every tab picks it up. A custom color is turned into a full set of matching shades.")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                }
                .padding(tokens.spacing.cardPadding)
            }
        }
    }
}
