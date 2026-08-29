//
//  GameHubView.swift
//  Choice screen between PerksTierListView and WarzoneResurgenceMetaView —
//  landing on 2 large option cards instead of an always-on top switcher.
//  Re-tapping the .perks tab icon pops the stack back to this screen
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
    case perks
    case warzone

    var id: String { rawValue }

    var label: String {
        switch self {
        case .perks:   return "Perks"
        case .warzone: return "Warzone"
        }
    }

    var subtitle: String {
        switch self {
        case .perks:   return "Tier list & loadout perks"
        case .warzone: return "Resurgence weapon meta"
        }
    }

    var systemImage: String {
        switch self {
        case .perks:   return "shield.lefthalf.filled"
        case .warzone: return "target"
        }
    }

    /// Category accent from the Pro Utility palette — Violet for Perks,
    /// Cyan for Warzone.
    var accent: Color {
        switch self {
        case .perks:   return Color(red: 0.62, green: 0.5, blue: 0.98)
        case .warzone: return Color(red: 0.36, green: 0.82, blue: 0.98)
        }
    }
}

// MARK: - Hub View (owns the NavigationStack)

struct GameHubView: View {
    @Binding var path: NavigationPath
    let bottomInset: CGFloat

    var body: some View {
        NavigationStack(path: $path) {
            GameHubChoiceView()
                .navigationDestination(for: GameHubSection.self) { section in
                    destination(for: section)
                }
        }
    }

    @ViewBuilder
    private func destination(for section: GameHubSection) -> some View {
        switch section {
        case .perks:
            PerksTierListView()
                .environmentObject(ThemeManager())
        case .warzone:
            WarzoneResurgenceMetaView(bottomInset: bottomInset)
        }
    }
}

// MARK: - Choice Screen

private struct GameHubChoiceView: View {
    var body: some View {
        ZStack {
            backgroundLayer

            VStack(spacing: 14) {
                Spacer()

                Text("CHOOSE A TOOL")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(1.5)
                    .foregroundColor(.white.opacity(0.32))
                    .padding(.bottom, 6)

                ForEach(GameHubSection.allCases) { section in
                    NavigationLink(value: section) {
                        choiceCard(for: section)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()
                Spacer()
            }
            .padding(.horizontal, 20)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    private var backgroundLayer: some View {
        LinearGradient(
            colors: [Color(red: 0.05, green: 0.055, blue: 0.075), Color.black],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    /// Hero-card styling from the theme doc: glass fill, 1.4pt gradient
    /// stroke (accent -> transparent), 22pt blurred accent-tinted shadow.
    private func choiceCard(for section: GameHubSection) -> some View {
        HStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(section.accent.opacity(0.16))
                    .frame(width: 52, height: 52)
                Image(systemName: section.systemImage)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(section.accent)
            }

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
}
