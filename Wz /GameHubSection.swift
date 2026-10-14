//
//  GameHubView.swift
//  Choice screen between PerksTierListView and WarzoneResurgenceMetaView —
//  landing on 2 large option cards instead of an always-on top switcher.
//  Re-tapping the Perks tab icon pops the stack back to this screen
//  (wired from MainAppView, same pattern as the Menu tab).
//
//  Styled per "UI Theme: Pro Utility Edition.md" — deep navy/black gradient
//  backdrop, translucent glass cards, cyan (Warzone) / violet (Perks)
//  category accents, monospaced tracked labels.
//

import SwiftUI
import UIKit

// MARK: - Section

enum GameHubSection: String, CaseIterable, Identifiable, Hashable, Codable {
    case perksTool = "perks"
    case warzoneTool = "warzone"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .perksTool:   return "Perks"
        case .warzoneTool: return "Warzone"
        }
    }

    var subtitle: String {
        switch self {
        case .perksTool:   return "Tier list & loadout perks"
        case .warzoneTool: return "Resurgence weapon meta"
        }
    }

    var systemImage: String {
        switch self {
        case .perksTool:   return "shield.lefthalf.filled"
        case .warzoneTool: return "target"
        }
    }

    /// Category accent from the Pro Utility palette — Violet for Perks,
    /// Cyan for Warzone.
    var accent: Color {
        switch self {
        case .perksTool:   return Color(red: 0.62, green: 0.5, blue: 0.98)
        case .warzoneTool: return Color(red: 0.36, green: 0.82, blue: 0.98)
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
            GameHubChoiceView(backgroundImage: effectiveBackgroundImage)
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
        }
    }
}

// MARK: - Live Stats
// Pulled straight from each destination's own data source (`perks` in
// PerkPackage.swift, `metaWeapons` in WeaponCategory.swift) so the hub
// never hardcodes counts that could drift from the real lists.

/// Two short metric chips shown under each card's subtitle. `GameHubSection`
/// cases are named `perksTool`/`warzoneTool` (rawValue "perks"/"warzone" is
/// unchanged, so Codable/NavigationPath persistence isn't affected) — kept
/// distinct from PerkPackage.swift's `perks: [Perk]` global on purpose,
/// since a same-named case previously collided with it during lookup.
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

// MARK: - Choice Screen

private struct GameHubChoiceView: View {
    var backgroundImage: UIImage?

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                header
                    .padding(.top, geo.safeAreaInsets.top + 12)

                Spacer()

                VStack(spacing: 14) {
                    ForEach(GameHubSection.allCases) { section in
                        NavigationLink(value: section) {
                            choiceCard(for: section)
                        }
                        .buttonStyle(HubCardPressStyle())
                    }
                }
                .padding(.horizontal, 20)

                Spacer()
                Spacer()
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
    }

    // MARK: Header
    // Same eyebrow-icon / bold-title / gray-caption hierarchy as
    // WarzoneResurgenceMetaView's headerView, using AppHeaderTheme's shared
    // eyebrow gradient so it matches Menu/Settings/Inbox.

    private var header: some View {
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

            Text("Pick a tool to jump in")
                .font(.system(size: 12))
                .foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }

    /// Hero-card styling from the theme doc: glass fill, 1.4pt gradient
    /// stroke (accent -> transparent), 22pt blurred accent-tinted shadow.
    /// Icon badge uses the same layered-glow treatment as WeaponMetaCard's
    /// rank badge (outer soft glow ring + inner tinted fill + stroke).
    private func choiceCard(for section: GameHubSection) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                iconBadge(for: section)

                VStack(alignment: .leading, spacing: 3) {
                    Text(section.label)
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                    Text(section.subtitle)
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.5))
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white.opacity(0.32))
            }

            HStack(spacing: 8) {
                ForEach(hubMetrics(for: section), id: \.label) { metric in
                    metricChip(value: metric.value, label: metric.label, accent: section.accent)
                }
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [section.accent.opacity(0.9), section.accent.opacity(0)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.4
                )
        )
        .shadow(color: section.accent.opacity(0.22), radius: 22, y: 10)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .simultaneousGesture(
            TapGesture().onEnded {
                UISelectionFeedbackGenerator().selectionChanged()
            }
        )
    }

    private func iconBadge(for section: GameHubSection) -> some View {
        ZStack {
            Circle()
                .fill(section.accent.opacity(0.14))
                .frame(width: 60, height: 60)
            Circle()
                .fill(section.accent.opacity(0.16))
                .frame(width: 48, height: 48)
                .overlay(
                    Circle().stroke(section.accent.opacity(0.4), lineWidth: 1.5)
                )
            Image(systemName: section.systemImage)
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(section.accent)
        }
    }

    private func metricChip(value: String, label: String, accent: Color) -> some View {
        HStack(spacing: 5) {
            Text(value)
                .font(.system(size: 12, weight: .black, design: .rounded))
                .foregroundColor(accent)
                .lineLimit(1)
            Text(label)
                .font(.system(size: 9, weight: .bold))
                .tracking(0.5)
                .foregroundColor(.gray)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(accent.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(accent.opacity(0.18), lineWidth: 1)
                )
        )
    }
}
