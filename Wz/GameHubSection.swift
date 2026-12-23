//
//  GameHubView.swift
//  Game Hub landing screen: "Deck" layout.
//
//  Instead of a stack of rows, the tools (Perks, Warzone, Gaming News, GameBrain) are tall cards in a snapping
//  horizontal deck. The focused card drives the whole screen: the background
//  glow takes its accent, the page rail below highlights it, and neighbours
//  scale / fade away. Tap a card to open it.
//
//  Re-tapping the Perks tab icon pops the stack back to this screen
//  (wired from MainAppView, same pattern as the Menu tab).
//
//  Styled per "UI Theme: Pro Utility Edition.md" — deep navy/black gradient
//  backdrop, translucent glass cards, cyan (Warzone) / violet (Perks) /
//  orange (News) / pink (GameBrain) category accents, monospaced tracked labels.
//
//  Requires iOS 17 (scrollPosition, scrollTargetBehavior, contentMargins).
//

import SwiftUI
import UIKit

// MARK: - Section

enum GameHubSection: String, CaseIterable, Identifiable, Hashable, Codable {
    case perksTool = "perks"
    case warzoneTool = "warzone"
    case newsTool = "news"
    case gameBrainTool = "gamebrain"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .perksTool:   return "Perks"
        case .warzoneTool: return "Warzone"
        case .newsTool:    return "Gaming News"
        case .gameBrainTool: return "GameBrain"
        }
    }

    var subtitle: String {
        switch self {
        case .perksTool:   return "Tier list & loadout perks"
        case .warzoneTool: return "Resurgence & Multiplayer meta"
        case .newsTool:    return "Headlines from your sources"
        case .gameBrainTool: return "News for the games you follow"
        }
    }

    var systemImage: String {
        switch self {
        case .perksTool:   return "shield.lefthalf.filled"
        case .warzoneTool: return "target"
        case .newsTool:    return "newspaper.fill"
        case .gameBrainTool: return "gamecontroller.fill"
        }
    }

    /// Category accent from the Pro Utility palette — Violet for Perks,
    /// Cyan for Warzone, Orange for News.
    var accent: Color {
        switch self {
        case .perksTool:   return Color(red: 0.62, green: 0.5, blue: 0.98)
        case .warzoneTool: return Color(red: 0.36, green: 0.82, blue: 0.98)
        case .newsTool:    return Color(red: 1.0, green: 0.62, blue: 0.27)   // orange
        case .gameBrainTool: return Color(red: 0.62, green: 0.64, blue: 0.68)   // gray
        }
    }
}

// MARK: - Hub View (owns the NavigationStack)

struct GameHubView: View {
    @Binding var path: NavigationPath
    let bottomInset: CGFloat
    /// User's custom background image (Settings), same one MenuView honors
    /// via .menuScreenBackground(image:). Optional so existing call sites
    /// that don't pass one still compile — falls back to AppHeaderTheme's
    /// plain gradient.
    var backgroundImage: UIImage? = nil
    /// Observed directly (rather than trusting the caller to already have
    /// gated it) so the "Show on Game Hub" Settings toggle takes effect
    /// immediately, even if a caller still passes the raw image through.
    @ObservedObject private var settingsStore = AppSettingsStore.shared

    private var effectiveBackgroundImage: UIImage? {
        settingsStore.showBackgroundOnGameHub ? backgroundImage : nil
    }

    var body: some View {
        NavigationStack(path: $path) {
            GameHubChoiceView(backgroundImage: effectiveBackgroundImage, bottomInset: bottomInset)
                .navigationDestination(for: GameHubSection.self) { section in
                    destination(for: section)
                }
        }
    }

    @ViewBuilder
    private func destination(for section: GameHubSection) -> some View {
        switch section {
        case .perksTool:
            PerksTierListView()
                .environmentObject(ThemeManager())
        case .warzoneTool:
            WarzoneResurgenceMetaView(bottomInset: bottomInset)
        case .newsTool:
            GameNewsView(bottomInset: bottomInset)
        case .gameBrainTool:
            GameBrainNewsView(bottomInset: bottomInset)
        }
    }
}

// MARK: - Live Stats
// Pulled straight from each destination's own data source (`perks` in
// PerkPackage.swift, `metaWeapons` in WeaponCategory.swift) so the hub
// never hardcodes counts that could drift from the real lists.

/// Two short metrics shown at the bottom of each card. `GameHubSection`
/// cases are named `perksTool`/`warzoneTool` (rawValue "perks"/"warzone" is
/// unchanged, so Codable/NavigationPath persistence isn't affected) — kept
/// distinct from PerkPackage.swift's `perks: [Perk]` global on purpose,
/// since a same-named case previously collided with it during lookup.
@MainActor
private func hubMetrics(for section: GameHubSection) -> [(value: String, label: String)] {
    switch section {
    case .perksTool:
        let allPerks = perks
        let sTierCount = allPerks.filter { $0.tier == .s }.count
        return [
            ("\(allPerks.count)", "PERKS"),
            ("\(sTierCount)", "META")
        ]
    case .warzoneTool:
        let topWeapon = metaWeapons.first(where: { $0.tier == .s })?.name ?? metaWeapons.first?.name ?? "—"
        return [
            ("\(metaWeapons.count)", "WEAPONS"),
            (topWeapon, "TOP PICK")
        ]
    case .newsTool:
        let store = GameNewsStore.shared
        return [
            ("\(store.enabledSources.count)", "SOURCES"),
            (store.visibleArticles.isEmpty ? "—" : "\(store.visibleArticles.count)", "HEADLINES")
        ]
    case .gameBrainTool:
        let store = GameBrainNewsStore.shared
        return [
            ("\(store.trackedGames.count)", "GAMES"),
            (store.latest.isEmpty ? "—" : "\(store.latest.count)", "HEADLINES")
        ]
    }
}

// MARK: - Press Feedback
// Same tactile scale-down/spring-back language as MainTab's TabPressStyle,
// so the hub cards feel consistent with the tab bar's press response.

private struct HubCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - Emblem
// Concentric rings with a slow "radar" pulse around the section icon.

private struct HubEmblem: View {
    let symbol: String
    let accent: Color
    let active: Bool

    @State private var pulse = false

    var body: some View {
        ZStack {
            // Soft halo
            Circle()
                .fill(RadialGradient(colors: [accent.opacity(0.38), accent.opacity(0)],
                                     center: .center, startRadius: 4, endRadius: 96))
                .frame(width: 190, height: 190)

            // Pulsing ring
            Circle()
                .stroke(accent.opacity(0.35), lineWidth: 1.2)
                .frame(width: 128, height: 128)
                .scaleEffect(pulse ? 1.32 : 1)
                .opacity(pulse ? 0 : 0.8)

            // Static rings
            Circle()
                .stroke(accent.opacity(0.18), lineWidth: 1)
                .frame(width: 148, height: 148)
            Circle()
                .stroke(style: StrokeStyle(lineWidth: 1, dash: [2, 7]))
                .foregroundColor(accent.opacity(0.35))
                .frame(width: 118, height: 118)

            // Core
            Circle()
                .fill(accent.opacity(0.16))
                .frame(width: 88, height: 88)
                .overlay(Circle().stroke(accent.opacity(0.5), lineWidth: 1.5))

            Image(systemName: symbol)
                .font(.system(size: 36, weight: .semibold))
                .foregroundColor(accent)
                .shadow(color: accent.opacity(0.6), radius: 10)
        }
        .onAppear { restartPulse() }
        .onChange(of: active) { _, _ in restartPulse() }
    }

    private func restartPulse() {
        pulse = false
        guard active else { return }
        withAnimation(.easeOut(duration: 2.2).repeatForever(autoreverses: false)) { pulse = true }
    }
}

// MARK: - Dot grid texture

private struct HubDotGrid: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 16
            var y: CGFloat = step / 2
            while y < size.height {
                var x: CGFloat = step / 2
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6)),
                             with: .color(color))
                    x += step
                }
                y += step
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Choice Screen

private struct GameHubChoiceView: View {
    var backgroundImage: UIImage?
    var bottomInset: CGFloat = 0

    private let sections = GameHubSection.allCases
    @State private var focused: GameHubSection? = GameHubSection.allCases.first

    private var focusedSection: GameHubSection { focused ?? sections[0] }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                header
                    .padding(.top, geo.safeAreaInsets.top + 12)

                Spacer(minLength: 12)

                deck

                pageRail
                    .padding(.top, 22)

                Spacer(minLength: 12)

                Color.clear.frame(height: bottomInset)
            }
            // The content fills the screen on its own. The wallpaper goes
            // in `.background` (like every other screen: Menu, Movies, Library) so
            // its intrinsic size can never take part in layout — as a ZStack child,
            // a scaledToFill photo made the ZStack as big as the image and pushed
            // the header/cards off-screen.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(alignment: .top) {
                ZStack(alignment: .top) {
                    AppHeaderTheme.backgroundView(image: backgroundImage)

                    // The focused card tints the whole screen.
                    RadialGradient(
                        colors: [focusedSection.accent.opacity(0.26), focusedSection.accent.opacity(0)],
                        center: .init(x: 0.5, y: 0.42),
                        startRadius: 10,
                        endRadius: 380
                    )
                    .ignoresSafeArea()
                    .animation(.easeInOut(duration: 0.45), value: focusedSection)

                    // Scrim: only needed when there's a photo behind the text —
                    // the plain gradient background is already dark enough on
                    // its own and a scrim on top of it just muddies the color.
                    if backgroundImage != nil {
                        LinearGradient(
                            colors: [Color.black.opacity(0.6), Color.black.opacity(0)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: geo.safeAreaInsets.top + 150)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
                .clipped()
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
            .ignoresSafeArea(edges: .top)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .onChange(of: focused) { _, _ in
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }

    // MARK: Header
    // Same eyebrow-icon / bold-title / gray-caption hierarchy as
    // WarzoneResurgenceMetaView's headerView, using AppHeaderTheme's shared
    // eyebrow gradient so it matches Menu/Settings/Inbox.

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white.opacity(0.5))

                    AppHeaderTheme.eyebrowText("GAME HUB")
                }

                Text("Loadout Tools")
                    .font(.system(size: 22, weight: .black, design: .rounded))
                    .foregroundColor(.white)

                Text("Swipe the deck, tap to jump in")
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
            }

            Spacer()

            // Live "now focused" readout, tinted with the focused accent.
            VStack(alignment: .trailing, spacing: 2) {
                Text(String(format: "%02d", (sections.firstIndex(of: focusedSection) ?? 0) + 1))
                    .font(.system(size: 26, weight: .black, design: .monospaced))
                    .foregroundColor(focusedSection.accent)
                    .contentTransition(.numericText())
                Text("OF \(String(format: "%02d", sections.count))")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1.5)
                    .foregroundColor(.gray)
            }
            .animation(.easeInOut(duration: 0.25), value: focusedSection)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }

    // MARK: Deck

    private var deck: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 14) {
                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                    NavigationLink(value: section) {
                        deckCard(for: section, index: index)
                    }
                    .buttonStyle(HubCardPressStyle())
                    .containerRelativeFrame(.horizontal)  { width, _ in width - 72 }
                    .id(section)
                    .scrollTransition(axis: .horizontal) { content, phase in
                        content
                            .scaleEffect(phase.isIdentity ? 1 : 0.9)
                            .opacity(phase.isIdentity ? 1 : 0.5)
                            .rotation3DEffect(.degrees(phase.value * -8), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                    }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 36, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $focused)
        .frame(height: 430)
    }

    /// Tall glass card: index + status row, emblem, big title, two stat
    /// blocks, and an "OPEN" capsule. Border and shadow use the section accent.
    private func deckCard(for section: GameHubSection, index: Int) -> some View {
        let accent = section.accent
        let isFocused = focusedSection == section

        return VStack(alignment: .leading, spacing: 0) {
            // Top row
            HStack(spacing: 8) {
                Text(String(format: "%02d", index + 1))
                    .font(.system(size: 12, weight: .black, design: .monospaced))
                    .foregroundColor(accent)
                Rectangle()
                    .fill(accent.opacity(0.4))
                    .frame(width: 18, height: 1)
                Text(section.rawValue.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .tracking(1.6)
                    .foregroundColor(.white.opacity(0.45))
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(accent).frame(width: 6, height: 6)
                        .shadow(color: accent, radius: 4)
                    Text("LIVE")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .tracking(1.2)
                        .foregroundColor(.white.opacity(0.55))
                }
            }

            Spacer(minLength: 0)

            HubEmblem(symbol: section.systemImage, accent: accent, active: isFocused)
                .frame(maxWidth: .infinity)

            Spacer(minLength: 0)

            // Title block
            Text(section.label)
                .font(.system(size: 30, weight: .black, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(section.subtitle)
                .font(.system(size: 13))
                .foregroundColor(.white.opacity(0.5))
                .padding(.top, 2)

            // Stats
            HStack(spacing: 10) {
                ForEach(hubMetrics(for: section), id: \.label) { metric in
                    statBlock(value: metric.value, label: metric.label, accent: accent)
                }
            }
            .padding(.top, 14)

            // CTA
            HStack(spacing: 8) {
                Text("OPEN")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .tracking(2)
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .bold))
            }
            .foregroundColor(.black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Capsule().fill(accent))
            .shadow(color: accent.opacity(0.45), radius: 12, y: 4)
            .padding(.top, 14)
        }
        .padding(20)
        .frame(maxHeight: .infinity)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accent.opacity(0.16), Color.white.opacity(0.04), Color.black.opacity(0.35)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                HubDotGrid(color: accent.opacity(0.10))
                    .mask(
                        LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .center)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [accent.opacity(0.9), accent.opacity(0.05), accent.opacity(0.35)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.4
                )
        )
        .shadow(color: accent.opacity(isFocused ? 0.30 : 0.08), radius: 26, y: 12)
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private func statBlock(value: String, label: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.system(size: 22, weight: .black, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(1.2)
                .foregroundColor(accent.opacity(0.9))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(0.28))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(accent.opacity(0.18), lineWidth: 1)
                )
        )
    }

    // MARK: Page rail
    // Tappable pills: the focused one stretches and fills with its accent,
    // with the section name next to it.

    private var pageRail: some View {
        HStack(spacing: 8) {
            ForEach(sections) { section in
                let on = focusedSection == section
                Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { focused = section }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: section.systemImage)
                            .font(.system(size: 11, weight: .bold))
                        if on {
                            Text(section.label.uppercased())
                                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                .tracking(1)
                                .lineLimit(1)
                                .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
                        }
                    }
                    .foregroundColor(on ? .black : .white.opacity(0.45))
                    .padding(.horizontal, on ? 14 : 11)
                    .frame(height: 30)
                    .background(Capsule().fill(on ? section.accent : Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(section.label)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: focusedSection)
    }
}
