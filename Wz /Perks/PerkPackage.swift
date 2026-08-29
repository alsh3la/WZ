//
//  PerkPackage.swift
//  Wz
//
//  Perks Tier List for Resurgence
//  Replicates wzstats.gg/warzone-2/loadouts/best-perks-tier-list/resurgence
//  Data + icons sourced live from wzstats.gg (BO7 Resurgence perks, updated Jul 16 2026, Season 2)
//

import SwiftUI

// MARK: - Theme

/// Minimal theme object so this view compiles standalone.
/// If your app already has a ThemeManager elsewhere, delete this
/// and make sure it's injected via .environmentObject(_:) instead.
final class ThemeManager: ObservableObject {
    let bgPrimary: Color = .black
    let accent: Color = .blue
}

// MARK: - Models

struct Perk: Identifiable, Hashable {
    static func == (lhs: Perk, rhs: Perk) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    let id = UUID()
    let name: String
    let tier: PerkTier
    let slot: PerkSlot
    /// Live icon asset from wzstats.gg (img.wzstats.gg/<slug>/perksV2)
    let iconURL: String
}

enum PerkSlot: Int, CaseIterable {
    case one = 1, two = 2, three = 3

    var label: String {
        switch self {
        case .one: return "Perk 1"
        case .two: return "Perk 2"
        case .three: return "Perk 3"
        }
    }

    var unlockLevel: Int {
        switch self {
        case .one: return 1
        case .two: return 10
        case .three: return 21
        }
    }
}

enum PerkTier: String, CaseIterable {
    case s = "S"
    case a = "A"
    case b = "B"
    case c = "C"
    case d = "D"

    /// Matches the header text used on wzstats.gg
    var label: String {
        switch self {
        case .s: return "META"
        case .a: return "TIER A"
        case .b: return "TIER B"
        case .c: return "TIER C"
        case .d: return "TIER D"
        }
    }

    /// Left-to-right header bar gradient, matched to the live site
    var headerGradient: [Color] {
        switch self {
        case .s: return [Color(red: 1.00, green: 0.36, blue: 0.20), Color(red: 0.93, green: 0.14, blue: 0.55)]
        case .a: return [Color(red: 0.15, green: 0.55, blue: 0.95), Color(red: 0.15, green: 0.87, blue: 0.65)]
        case .b: return [Color(red: 0.35, green: 0.45, blue: 0.95), Color(red: 0.55, green: 0.35, blue: 0.92)]
        case .c: return [Color(red: 0.55, green: 0.55, blue: 0.6), Color(red: 0.35, green: 0.35, blue: 0.4)]
        case .d: return [Color(red: 0.85, green: 0.2, blue: 0.25), Color(red: 0.55, green: 0.12, blue: 0.15)]
        }
    }

    var accentColor: Color { headerGradient[0] }

    var sortIndex: Int {
        switch self {
        case .s: return 0
        case .a: return 1
        case .b: return 2
        case .c: return 3
        case .d: return 4
        }
    }
}

// MARK: - Data
// Source of truth: wzstats.gg Warzone Perks Tier List — Resurgence (BO7), updated Jul 16, 2026, Season 2.

let perks: [Perk] = [
    // MARK: META
    Perk(name: "Sprinter", tier: .s, slot: .two, iconURL: "https://img.wzstats.gg/sprinter-warzone-bo7/perksV2"),
    Perk(name: "Ghost", tier: .s, slot: .three, iconURL: "https://img.wzstats.gg/ghost-warzone-bo7/perksV2"),
    Perk(name: "Hunter", tier: .s, slot: .three, iconURL: "https://img.wzstats.gg/hunter-warzone-bo7/perksV2"),
    Perk(name: "Momentum", tier: .s, slot: .two, iconURL: "https://img.wzstats.gg/momentum-warzone-bo7/perksV2"),
    Perk(name: "Scavenger", tier: .s, slot: .one, iconURL: "https://img.wzstats.gg/scavenger-warzone-bo7/perksV2"),

    // MARK: Tier A
    Perk(name: "Tempered", tier: .a, slot: .three, iconURL: "https://img.wzstats.gg/tempered-warzone-bo7/perksV2"),
    Perk(name: "Field Medic", tier: .a, slot: .one, iconURL: "https://img.wzstats.gg/field-medic-warzone-bo7/perksV2"),
    Perk(name: "Quick Fix", tier: .a, slot: .two, iconURL: "https://img.wzstats.gg/quick-fix-warzone-bo7/perksV2"),
    Perk(name: "Berserker", tier: .a, slot: .two, iconURL: "https://img.wzstats.gg/berserker-warzone-bo7/perksV2"),
    Perk(name: "Adaptive", tier: .a, slot: .three, iconURL: "https://img.wzstats.gg/adaptive-warzone-bo7-v3/perksV2"),
    Perk(name: "Survivor", tier: .a, slot: .three, iconURL: "https://img.wzstats.gg/survivor-warzone-bo7-v2/perksV2"),
    Perk(name: "Surveyor", tier: .a, slot: .one, iconURL: "https://img.wzstats.gg/surveyor-warzone-bo7/perksV2"),
    Perk(name: "Drill Instructor", tier: .a, slot: .one, iconURL: "https://img.wzstats.gg/drill-instructor-warzone-bo7/perksV2"),

    // MARK: Tier B
    Perk(name: "Reactive Armor", tier: .b, slot: .two, iconURL: "https://img.wzstats.gg/reactive-armor-warzone-bo7/perksV2"),
    Perk(name: "Mountaineer", tier: .b, slot: .one, iconURL: "https://img.wzstats.gg/mountaineer-warzone-bo7/perksV2"),
]

// MARK: - Main View

struct PerksTierListView: View {
    @EnvironmentObject private var theme: ThemeManager
    @State private var selectedSlot: PerkSlot?
    @State private var selectedPerk: Perk?
    @State private var showInfo: Bool = false

    var filteredPerks: [Perk] {
        guard let slot = selectedSlot else { return perks }
        return perks.filter { $0.slot == slot }
    }

    var tierGroups: [(tier: PerkTier, perks: [Perk])] {
        let grouped = Dictionary(grouping: filteredPerks) { $0.tier }
        return PerkTier.allCases.compactMap { tier in
            if let items = grouped[tier], !items.isEmpty {
                return (tier, items)
            }
            return nil
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.bgPrimary.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 0) {
                        headerSection
                        slotFilterBar
                        tierListContent
                            .padding(.bottom, 100)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("PERKS")
                        .font(.system(size: 13, weight: .black, design: .rounded))
                        .tracking(2)
                        .foregroundColor(theme.accent)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showInfo = true
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))
                    }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .tint(theme.accent)
            .sheet(item: $selectedPerk) { perk in
                PerkDetailSheet(perk: perk)
                    .presentationDetents([.fraction(0.42)])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showInfo) {
                PerksInfoSheet()
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    // MARK: Header

    var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Warzone Perks Tier List")
                .font(.system(size: 22, weight: .black, design: .rounded))
                .foregroundColor(.white)

            Text("Updated Jul 16, 2026 · Season 2 · Resurgence")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    // MARK: Slot Filter

    var slotFilterBar: some View {
        HStack(spacing: 8) {
            FilterPill(label: "All", isSelected: selectedSlot == nil, color: .white) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { selectedSlot = nil }
            }
            ForEach(PerkSlot.allCases, id: \.self) { slot in
                FilterPill(label: slot.label, isSelected: selectedSlot == slot, color: theme.accent) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                        selectedSlot = (selectedSlot == slot) ? nil : slot
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    // MARK: Tier List

    var tierListContent: some View {
        LazyVStack(spacing: 18, pinnedViews: []) {
            ForEach(tierGroups, id: \.tier) { group in
                tierSection(tier: group.tier, items: group.perks)
            }

            if tierGroups.isEmpty {
                emptyState
            }
        }
    }

    func tierSection(tier: PerkTier, items: [Perk]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Gradient header bar, matches wzstats.gg tier banners
            Text(tier.label)
                .font(.system(size: 15, weight: .black, design: .rounded))
                .tracking(1.5)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    LinearGradient(
                        colors: tier.headerGradient,
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )

            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, perk in
                    PerkRow(perk: perk)
                        .onTapGesture { selectedPerk = perk }

                    if index < items.count - 1 {
                        Divider().background(Color.white.opacity(0.06))
                    }
                }
            }
            .background(Color.white.opacity(0.03))
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.06), lineWidth: 1)
        )
        .padding(.horizontal, 16)
    }

    var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 32))
                .foregroundColor(.gray.opacity(0.4))
            Text("No perks in this slot")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white.opacity(0.5))
        }
        .padding(.top, 60)
    }
}

// MARK: - Perk Row

struct PerkRow: View {
    let perk: Perk

    var body: some View {
        HStack(spacing: 14) {
            perkIcon(size: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text(perk.name)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                Text(perk.slot.label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.gray)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.25))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    func perkIcon(size: CGFloat) -> some View {
        AsyncImage(url: URL(string: perk.iconURL)) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            case .failure:
                Image(systemName: "shield.fill")
                    .font(.system(size: size * 0.4))
                    .foregroundColor(.gray)
                    .frame(width: size, height: size)
            default:
                ProgressView().tint(.gray)
            }
        }
        .frame(width: size, height: size)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Filter Pill

struct FilterPill: View {
    let label: String
    let isSelected: Bool
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .foregroundColor(isSelected ? .black : color)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Capsule().fill(isSelected ? color : color.opacity(0.08)))
                .overlay(
                    Capsule().stroke(isSelected ? .clear : color.opacity(0.15), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Perk Detail Sheet

struct PerkDetailSheet: View {
    let perk: Perk
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            Capsule()
                .fill(Color.white.opacity(0.15))
                .frame(width: 36, height: 4)
                .padding(.top, 8)

            AsyncImage(url: URL(string: perk.iconURL)) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    Image(systemName: "shield.fill").font(.system(size: 32)).foregroundColor(.gray)
                }
            }
            .frame(width: 84, height: 84)
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 16))

            Text(perk.name)
                .font(.system(size: 22, weight: .black, design: .rounded))
                .foregroundColor(.white)

            HStack(spacing: 10) {
                Text(perk.tier.label)
                    .font(.system(size: 12, weight: .bold))
                    .tracking(1)
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(perk.tier.accentColor))

                Text(perk.slot.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.gray)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.06)))
            }

            Text("Unlocks at Level \(perk.slot.unlockLevel)")
                .font(.system(size: 13))
                .foregroundColor(.gray.opacity(0.7))

            Spacer()

            Button {
                dismiss()
            } label: {
                Text("Done")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity)
        .background(Color(red: 0.07, green: 0.07, blue: 0.08).ignoresSafeArea())
    }
}

// MARK: - Info Sheet

struct PerksInfoSheet: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 28))
                            .foregroundColor(theme.accent)

                        Text("How This Tier List Works")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(.white)

                        Text("Rankings are pulled live from wzstats.gg and reflect current Resurgence perk performance.")
                            .font(.system(size: 14))
                            .foregroundColor(.gray)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 8)

                    infoCard(items: PerkTier.allCases.map { ($0.label, tierMeaning($0)) })

                    Text("Data updated periodically from wzstats.gg.")
                        .font(.system(size: 12))
                        .foregroundColor(.gray.opacity(0.6))
                        .padding(.top, 4)
                        .padding(.bottom, 20)
                }
                .padding(.horizontal, 20)
            }
            .background(theme.bgPrimary)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("PERK INFO")
                        .font(.system(size: 13, weight: .black))
                        .tracking(1.5)
                        .foregroundColor(theme.accent)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundColor(theme.accent)
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
    }

    func tierMeaning(_ tier: PerkTier) -> String {
        switch tier {
        case .s: return "The absolute best. Run these whenever the slot allows."
        case .a: return "Strong picks, slightly more situational than META."
        case .b: return "Viable, with clear trade-offs versus higher tiers."
        case .c: return "Niche use only."
        case .d: return "Outclassed — better options almost always exist."
        }
    }

    func infoCard(items: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(items, id: \.0) { label, desc in
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                    Text(desc)
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color.white.opacity(0.04))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.06), lineWidth: 1))
        )
    }
}
