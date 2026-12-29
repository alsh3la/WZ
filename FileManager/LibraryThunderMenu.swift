//
//  LibraryThunderMenu.swift
//  Floating Thunder button + compact 4×2 action grid for the Library (Files) view.
//
//  Replaces the old `LibraryActionsFAB`. Hosted by `LibraryActionsModifier`
//  (LibraryAction.swift), which owns the dim layer and the action handlers.
//
//  Styles: a family of duotone looks (`ThunderStyle`), default `.duotone`,
//  stored in UserDefaults under `ThunderStyle.storageKey`. Change it by
//  long-pressing the Thunder button, or drop `ThunderStylePicker()` into Settings.
//  iOS 17+.
//

import SwiftUI

// MARK: - Style

enum ThunderStyle: String, CaseIterable, Identifiable {
    case duotone, enhanced, neon, glass, mono, inverse, spectrum, depth, oled, ember

    static let storageKey = "libraryThunderStyle"
    static let cleanIconsKey = "libraryThunderCleanIcons"   // true = no tile behind icons
    static let defaultStyle: ThunderStyle = .duotone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .duotone:  return "Duotone"
        case .enhanced: return "Enhanced Duotone"
        case .neon:     return "Duotone Neon"
        case .glass:    return "Duotone Glass"
        case .mono:     return "Duotone Mono"
        case .inverse:  return "Duotone Inverse"
        case .spectrum: return "Duotone Spectrum"
        case .depth:    return "Duotone Depth"
        case .oled:     return "Duotone OLED"
        case .ember:    return "Duotone Ember"
        }
    }

    var subtitle: String {
        switch self {
        case .duotone:  return "White symbols, accent badges"
        case .enhanced: return "Gradient tiles, glow and gradient edges"
        case .neon:     return "Black tiles, accent outlines, glow on press"
        case .glass:    return "Translucent material, bright edges"
        case .mono:     return "White and gray, no color"
        case .inverse:  return "Accent symbols, white badges"
        case .spectrum: return "White symbols, each badge in its action color"
        case .depth:    return "Accent in layered opacities"
        case .oled:     return "Pure black, no blur"
        case .ember:    return "Warm graphite with amber badges"
        }
    }

    var symbol: String {
        switch self {
        case .duotone:  return "circle.bottomhalf.filled"
        case .enhanced: return "sparkles"
        case .neon:     return "lightspectrum.horizontal"
        case .glass:    return "drop"
        case .mono:     return "circle.lefthalf.filled"
        case .inverse:  return "circle.righthalf.filled"
        case .spectrum: return "swatchpalette"
        case .depth:    return "square.3.layers.3d"
        case .oled:     return "moon.fill"
        case .ember:    return "flame"
        }
    }
}

// MARK: - Palette

struct ThunderPalette {
    enum IconMode { case palette, hierarchical }

    // Button
    var buttonFill: AnyShapeStyle
    var buttonMaterial: Material? = nil
    var buttonSheen: Double = 0.18
    var buttonIcon: Color = .white
    var buttonStroke: AnyShapeStyle = AnyShapeStyle(Color.white.opacity(0.2))
    var buttonStrokeWidth: CGFloat = 0.75
    var buttonGlow: Color

    // Panel
    var panelMaterial: Material? = .regular
    var panelFill: Color = LibraryTheme.bar.opacity(0.55)
    var panelStroke: AnyShapeStyle = AnyShapeStyle(Color.white.opacity(0.1))
    var panelShadow: Color = .black.opacity(0.45)

    // Tiles (action, pressed)
    var tileFill: (LibraryAction, Bool) -> AnyShapeStyle
    var tileStroke: (LibraryAction, Bool) -> AnyShapeStyle
    var tileStrokeWidth: CGFloat = 1
    var tileGloss: Double = 0
    var pressedGlow: Color = .clear

    // Icons: primary layer + secondary layer (badges, plus signs)
    var iconMode: IconMode = .palette
    var iconPrimary: (LibraryAction, Bool) -> Color
    var iconSecondary: (LibraryAction, Bool) -> Color
    var iconWeight: Font.Weight = .medium

    // Labels
    var label: Color = .white.opacity(0.85)
}

private func fill(_ c: Color) -> AnyShapeStyle { AnyShapeStyle(c) }

private func vertical(_ top: Color, _ bottom: Color) -> AnyShapeStyle {
    AnyShapeStyle(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
}

extension ThunderStyle {
    var palette: ThunderPalette {
        let accent = LibraryTheme.accent
        let soft = LibraryTheme.accentSoft

        // Classic duotone; other styles start from this and override.
        var p = ThunderPalette(
            buttonFill: fill(LibraryTheme.fab),
            buttonGlow: accent.opacity(0.28),
            tileFill: { _, pr in fill(pr ? accent.opacity(0.25) : .white.opacity(0.06)) },
            tileStroke: { _, pr in fill(pr ? accent.opacity(0.6) : .white.opacity(0.1)) },
            iconPrimary: { _, _ in .white },
            iconSecondary: { _, _ in accent }
        )

        switch self {
        case .duotone:
            break

        case .enhanced:
            p.buttonFill = AnyShapeStyle(LibraryTheme.eyebrow)
            p.buttonSheen = 0.22
            p.buttonStroke = vertical(.white.opacity(0.55), .white.opacity(0.05))
            p.buttonStrokeWidth = 1
            p.buttonGlow = accent.opacity(0.4)
            p.panelFill = Color(hex: 0x0E0F14).opacity(0.6)
            p.panelStroke = AnyShapeStyle(LinearGradient(colors: [accent.opacity(0.45), .white.opacity(0.06),
                                                                  accent.opacity(0.2)],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            p.tileFill = { _, pr in
                pr ? vertical(accent.opacity(0.5), accent.opacity(0.2))
                   : vertical(accent.opacity(0.2), accent.opacity(0.04))
            }
            p.tileStroke = { _, pr in
                pr ? fill(accent.opacity(0.85))
                   : vertical(.white.opacity(0.22), accent.opacity(0.12))
            }
            p.tileGloss = 0.1
            p.pressedGlow = accent.opacity(0.55)
            p.iconPrimary = { _, _ in .white }
            p.iconSecondary = { _, pr in pr ? .white : soft }
            p.iconWeight = .semibold
            p.label = .white.opacity(0.9)

        case .neon:
            p.buttonFill = fill(.black)
            p.buttonSheen = 0
            p.buttonIcon = accent
            p.buttonStroke = fill(accent)
            p.buttonStrokeWidth = 1.5
            p.buttonGlow = accent.opacity(0.3)
            p.panelFill = .black.opacity(0.8)
            p.panelStroke = fill(accent.opacity(0.35))
            p.tileFill = { _, pr in fill(pr ? accent.opacity(0.12) : .black) }
            p.tileStroke = { _, pr in fill(pr ? accent : accent.opacity(0.45)) }
            p.tileStrokeWidth = 1.5
            p.pressedGlow = accent.opacity(0.6)
            p.label = .white.opacity(0.8)

        case .glass:
            p.buttonMaterial = .ultraThin
            p.buttonFill = fill(.white.opacity(0.08))
            p.buttonSheen = 0.12
            p.buttonStroke = vertical(.white.opacity(0.7), .white.opacity(0.1))
            p.buttonStrokeWidth = 1
            p.buttonGlow = .white.opacity(0.08)
            p.panelMaterial = .ultraThin
            p.panelFill = .white.opacity(0.03)
            p.panelStroke = vertical(.white.opacity(0.45), .white.opacity(0.05))
            p.tileFill = { _, pr in fill(.white.opacity(pr ? 0.15 : 0.04)) }
            p.tileStroke = { _, pr in fill(.white.opacity(pr ? 0.4 : 0.12)) }
            p.tileGloss = 0.08

        case .mono:
            let gray = Color(hex: 0x8E8E93)
            p.buttonFill = vertical(Color(hex: 0xF5F5F7), Color(hex: 0xD1D1D6))
            p.buttonSheen = 0
            p.buttonIcon = Color(hex: 0x0A0A0B)
            p.buttonStroke = fill(.white.opacity(0.6))
            p.buttonGlow = .white.opacity(0.12)
            p.panelFill = Color(hex: 0x141416).opacity(0.7)
            p.tileFill = { _, pr in fill(.white.opacity(pr ? 0.18 : 0.06)) }
            p.tileStroke = { _, pr in fill(.white.opacity(pr ? 0.35 : 0.1)) }
            p.iconSecondary = { _, pr in pr ? .white : gray }
            p.iconWeight = .regular
            p.label = .white.opacity(0.75)

        case .inverse:
            p.tileFill = { _, pr in fill(pr ? accent.opacity(0.3) : LibraryTheme.tile) }
            p.tileStroke = { _, pr in fill(accent.opacity(pr ? 0.7 : 0.25)) }
            p.iconPrimary = { _, pr in pr ? .white : soft }
            p.iconSecondary = { _, _ in .white }

        case .spectrum:
            p.tileFill = { a, pr in fill(a.tint.opacity(pr ? 0.3 : 0.08)) }
            p.tileStroke = { a, pr in fill(a.tint.opacity(pr ? 0.7 : 0.22)) }
            p.iconSecondary = { a, _ in a.tint }
            p.pressedGlow = .white.opacity(0.15)

        case .depth:
            p.iconMode = .hierarchical
            p.tileFill = { _, pr in fill(accent.opacity(pr ? 0.3 : 0.1)) }
            p.tileStroke = { _, pr in fill(accent.opacity(pr ? 0.6 : 0.2)) }
            p.iconPrimary = { _, pr in pr ? .white : soft }

        case .oled:
            p.buttonFill = fill(.black)
            p.buttonSheen = 0
            p.buttonStroke = fill(.white.opacity(0.25))
            p.buttonGlow = .clear
            p.panelMaterial = nil
            p.panelFill = .black
            p.panelStroke = fill(.white.opacity(0.12))
            p.tileFill = { _, pr in fill(pr ? .white.opacity(0.1) : .black) }
            p.tileStroke = { _, pr in fill(.white.opacity(pr ? 0.5 : 0.14)) }
            p.label = .white.opacity(0.7)

        case .ember:
            let amber = Color(hex: 0xFFB340)
            p.buttonFill = vertical(Color(hex: 0x3A3A3C), Color(hex: 0x2C2C2E))
            p.buttonSheen = 0
            p.buttonIcon = amber
            p.buttonStroke = fill(.white.opacity(0.12))
            p.buttonGlow = amber.opacity(0.22)
            p.panelFill = Color(hex: 0x1C1C1E).opacity(0.85)
            p.panelStroke = fill(.white.opacity(0.08))
            p.tileFill = { _, pr in fill(Color(hex: pr ? 0x3A3A3C : 0x2C2C2E)) }
            p.tileStroke = { _, pr in fill(pr ? amber.opacity(0.6) : .white.opacity(0.06)) }
            p.iconPrimary = { _, _ in Color(hex: 0xE5E5EA) }
            p.iconSecondary = { _, _ in amber }
            p.label = Color(hex: 0xAEAEB2)
        }
        return p
    }
}

// MARK: - Menu

struct LibraryThunderMenu: View {
    @Binding var open: Bool
    let actions: [LibraryAction]
    let perform: (LibraryAction) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(ThunderStyle.storageKey) private var styleRaw = ThunderStyle.defaultStyle.rawValue
    @AppStorage(ThunderStyle.cleanIconsKey) private var cleanIcons = false

    /// `mounted` keeps the grid in the tree while it animates out; `shown` drives its visuals.
    @State private var mounted = false
    @State private var shown = false
    @State private var taps = 0
    @State private var closeTask: Task<Void, Never>?

    /// Display order (row 1: Thunder … Mac Drop, row 2: Wi-Fi … Import Files, row 3: New Text File, New Folder).
    private static let order: [LibraryAction] =
        [.thunder, .adm, .terminal, .drop, .wifi, .cloud, .mountFolder, .importFiles, .newFile, .newFolder]

    /// Unknown stored values (e.g. a removed style) fall back to Duotone.
    private var style: ThunderStyle { ThunderStyle(rawValue: styleRaw) ?? .defaultStyle }
    private var items: [LibraryAction] { Self.order.filter { actions.contains($0) } }
    private var columnCount: Int { max(1, min(typeSize.isAccessibilitySize ? 2 : 4, items.count)) }

    private var spring: Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : .spring(duration: 0.38, bounce: 0.12)
    }

    var body: some View {
        let p = style.palette
        VStack(alignment: .trailing, spacing: 12) {
            if mounted { panel(p) }
            button(p)
        }
        .padding(.leading, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .ignoresSafeArea()
        .animation(.smooth(duration: 0.25), value: styleRaw)
        .animation(.smooth(duration: 0.25), value: cleanIcons)
        .sensoryFeedback(.impact(weight: .light), trigger: open) { _, isOpen in isOpen }
        .sensoryFeedback(.selection, trigger: taps)
        .sensoryFeedback(.selection, trigger: styleRaw)
        .sensoryFeedback(.selection, trigger: cleanIcons)
        .onChange(of: open) { _, isOpen in
            closeTask?.cancel()
            if isOpen {
                if mounted { withAnimation(spring) { shown = true } }   // re-opened mid-close
                else { mounted = true }                                 // panel's onAppear animates it in
            } else {
                withAnimation(spring) { shown = false }
                closeTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled else { return }
                    mounted = false
                }
            }
        }
    }

    // MARK: Button

    private func button(_ p: ThunderPalette) -> some View {
        Button {
            withAnimation(spring) { open.toggle() }
        } label: {
            Image(systemName: open ? "xmark" : "bolt.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(p.buttonIcon)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 56, height: 56)
                .background { ThunderButtonBackground(p: p, corner: 28) }
                .contentShape(Rectangle())
        }
        .buttonStyle(ThunderPressStyle())
        .contextMenu {
            Picker("Menu Style", selection: $styleRaw) {
                ForEach(ThunderStyle.allCases) { s in
                    Label(s.title, systemImage: s.symbol).tag(s.rawValue)
                }
            }
            Divider()
            Toggle(isOn: $cleanIcons) {
                Label("Hide Icon Backgrounds", systemImage: "square.slash")
            }
        }
        .accessibilityLabel(open ? "Close actions" : "Open actions")
        .accessibilityHint("Long-press to change the menu style")
    }

    // MARK: Grid panel

    private func panel(_ p: ThunderPalette) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columnCount),
                  spacing: 14) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, a in
                cell(a, index: i, p: p)
            }
        }
        .padding(18)
        .frame(maxWidth: CGFloat(columnCount) * 92 + 36)
        .background {
            let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
            ZStack {
                if let m = p.panelMaterial { shape.fill(m) }
                shape.fill(p.panelFill)
                shape.strokeBorder(p.panelStroke, lineWidth: 1)
            }
            .shadow(color: p.panelShadow, radius: 24, y: 10)
        }
        .environment(\.colorScheme, .dark)
        .scaleEffect(shown || reduceMotion ? 1 : 0.94, anchor: .bottomTrailing)
        .offset(y: shown || reduceMotion ? 0 : 14)
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(open)
        .accessibilityHidden(!open)
        .onAppear { withAnimation(spring) { shown = open } }
    }

    private func cell(_ a: LibraryAction, index i: Int, p: ThunderPalette) -> some View {
        Button {
            taps += 1
            withAnimation(spring) { open = false }
            perform(a)
        } label: {
            Text(a.title)
        }
        .buttonStyle(ThunderItemStyle(action: a, p: p, clean: cleanIcons))
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown || reduceMotion ? 1 : 0.85)
        .offset(y: shown || reduceMotion ? 0 : 8)
        .animation(itemAnimation(i), value: shown)
    }

    private func itemAnimation(_ i: Int) -> Animation {
        if reduceMotion { return .easeInOut(duration: 0.15) }
        return shown
            ? .spring(duration: 0.34, bounce: 0.1).delay(0.05 + 0.03 * Double(i))
            : .easeIn(duration: 0.18).delay(0.015 * Double(max(items.count - 1 - i, 0)))
    }
}

// MARK: - Shared pieces

struct ThunderButtonBackground: View {
    let p: ThunderPalette
    let corner: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        ZStack {
            if let m = p.buttonMaterial { shape.fill(m) }
            shape.fill(p.buttonFill)
            if p.buttonSheen > 0 {
                shape.fill(LinearGradient(colors: [.white.opacity(p.buttonSheen), .clear],
                                          startPoint: .top, endPoint: .bottom))
            }
            shape.strokeBorder(p.buttonStroke, lineWidth: p.buttonStrokeWidth)
        }
        .compositingGroup()
        .shadow(color: p.buttonGlow, radius: 10)
        .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
    }
}

/// Tile + two-tone symbol, shared by the grid and the style swatches.
struct ThunderTile: View {
    let action: LibraryAction
    let p: ThunderPalette
    var pressed = false
    /// Clean UI: no tile at rest; the tile only flashes in while pressed.
    var clean = false
    var corner: CGFloat = 16
    var iconSize: CGFloat = 22

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        ZStack {
            Group {
                shape.fill(p.tileFill(action, pressed))
                if p.tileGloss > 0 {
                    shape.fill(LinearGradient(colors: [.white.opacity(p.tileGloss), .clear],
                                              startPoint: .top, endPoint: .center))
                }
                shape.strokeBorder(p.tileStroke(action, pressed), lineWidth: p.tileStrokeWidth)
            }
            .opacity(clean && !pressed ? 0 : 1)
            icon
        }
    }

    @ViewBuilder
    private var icon: some View {
        let size = clean ? iconSize * 1.2 : iconSize
        let image = Image(systemName: action.icon).font(.system(size: size, weight: p.iconWeight))
        switch p.iconMode {
        case .palette:
            image.symbolRenderingMode(.palette)
                .foregroundStyle(p.iconPrimary(action, pressed), p.iconSecondary(action, pressed))
        case .hierarchical:
            image.symbolRenderingMode(.hierarchical)
                .foregroundStyle(p.iconPrimary(action, pressed))
        }
    }
}

/// Small preview of a style: a "New Folder" tile in that style.
struct ThunderStyleSwatch: View {
    let style: ThunderStyle
    var side: CGFloat = 36

    var body: some View {
        ThunderTile(action: .newFolder, p: style.palette,
                    corner: side * 0.28, iconSize: side * 0.45)
            .frame(width: side, height: side)
            .background(Color.black, in: RoundedRectangle(cornerRadius: side * 0.28, style: .continuous))
    }
}

/// Style list for a Settings screen. Shares storage with the menu.
struct ThunderStylePicker: View {
    @AppStorage(ThunderStyle.storageKey) private var styleRaw = ThunderStyle.defaultStyle.rawValue
    @AppStorage(ThunderStyle.cleanIconsKey) private var cleanIcons = false

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                LibraryIconTile(symbol: "square.slash", side: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hide Icon Backgrounds")
                        .font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                    Text("Clean look: icons only, tile shows on press")
                        .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Toggle("Hide Icon Backgrounds", isOn: $cleanIcons)
                    .labelsHidden()
                    .tint(LibraryTheme.accent)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .libraryCard()

            styleList
        }
        .sensoryFeedback(.selection, trigger: cleanIcons)
    }

    private var styleList: some View {
        VStack(spacing: 0) {
            ForEach(Array(ThunderStyle.allCases.enumerated()), id: \.element.id) { i, s in
                if i > 0 { Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 66) }
                Button { styleRaw = s.rawValue } label: {
                    HStack(spacing: 14) {
                        ThunderStyleSwatch(style: s)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title)
                                .font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                            Text(s.subtitle)
                                .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if s.rawValue == styleRaw {
                            Image(systemName: "checkmark")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(LibraryTheme.accent)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .libraryCard()
        .sensoryFeedback(.selection, trigger: styleRaw)
    }
}

// MARK: - Button styles

/// Floating button: quick pressed-state scale.
private struct ThunderPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

/// Grid item: styled tile + label (the Button's label).
private struct ThunderItemStyle: ButtonStyle {
    let action: LibraryAction
    let p: ThunderPalette
    var clean = false

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        VStack(spacing: clean ? 4 : 7) {
            ThunderTile(action: action, p: p, pressed: pressed, clean: clean)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 58)
                .shadow(color: pressed ? p.pressedGlow : .clear, radius: 10)

            configuration.label
                .font(.caption2.weight(.medium))
                .foregroundStyle(p.label)
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
                .minimumScaleFactor(0.75)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .scaleEffect(pressed ? 0.94 : 1)
        .animation(.spring(duration: 0.2), value: pressed)
    }
}
