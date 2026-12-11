//
//  PerksTierListLiveView.swift
//  Grim
//
//  Created by rs on 25/07/2026.
//


//
//  PerksTierListLiveView.swift
//  Grim
//
//  Matches wzstats.gg/warzone-2/loadouts/best-perks-tier-list/resurgence:
//  Perk 1/2/3 filter row, tier band headers (gradient bars), rows with
//  icon + name + slot label. Separate from the existing PerkPackage
//  screen — this is the live-scraped, flat per-perk list; that one is
//  the package-grouped mock UI. Not wired together on purpose.
//

import SwiftUI

struct PerksTierListLiveView: View {
    @State private var entries: [PerkTierEntry] = []
    @State private var selectedSlot: PerkSlotFilter = .all
    @State private var isLoading = true
    @State private var isRefreshing = false

    enum PerkSlotFilter: String, CaseIterable, Identifiable {
        case all = "All", perk1 = "Perk 1", perk2 = "Perk 2", perk3 = "Perk 3"
        var id: String { rawValue }
    }

    private var filtered: [PerkTierEntry] {
        selectedSlot == .all ? entries : entries.filter { $0.slotLabel == selectedSlot.rawValue }
    }

    private var grouped: [(tier: String, entries: [PerkTierEntry])] {
        let order = ["META", "TIER A", "TIER B", "TIER C", "TIER D"]
        var dict: [String: [PerkTierEntry]] = [:]
        for e in filtered { dict[e.tier, default: []].append(e) }
        return order.compactMap { tier in
            guard let list = dict[tier], !list.isEmpty else { return nil }
            return (tier, list)
        }
    }

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.08).ignoresSafeArea()

            VStack(spacing: 0) {
                header
                slotFilterBar

                if isLoading {
                    Spacer()
                    ProgressView().tint(.orange)
                    Spacer()
                } else if entries.isEmpty {
                    Spacer()
                    emptyState
                    Spacer()
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            ForEach(grouped, id: \.tier) { group in
                                tierSection(group.tier, group.entries)
                            }
                        }
                        .padding(.top, 12)
                        .padding(.bottom, 24)
                    }
                }
            }
        }
        .task {
            entries = await PerkTierListService.shared.currentEntries()
            isLoading = false
            await refresh()
        }
    }

    private func refresh() async {
        isRefreshing = true
        let fresh = await PerkTierListService.shared.refreshInBackground()
        if !fresh.isEmpty { entries = fresh }
        isRefreshing = false
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("WARZONE PERKS TIER LIST")
                    .font(.system(size: 13, weight: .black, design: .rounded))
                    .tracking(1.5)
                    .foregroundColor(.orange)
                Spacer()
                Button {
                    Task { await refresh() }
                } label: {
                    if isRefreshing {
                        ProgressView().tint(.orange)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .foregroundColor(.orange)
                    }
                }
                .disabled(isRefreshing)
            }
            Text("Resurgence")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    // MARK: - Slot filter

    private var slotFilterBar: some View {
        HStack(spacing: 8) {
            ForEach(PerkSlotFilter.allCases) { filter in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { selectedSlot = filter }
                } label: {
                    Text(filter.rawValue)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(selectedSlot == filter ? .black : .white.opacity(0.7))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            Capsule().fill(selectedSlot == filter ? Color.orange : Color.white.opacity(0.06))
                        )
                }
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    // MARK: - Tier section

    private func tierSection(_ tier: String, _ items: [PerkTierEntry]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tier)
                .font(.system(size: 13, weight: .black, design: .rounded))
                .tracking(1.5)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 10)
                .background(
                    LinearGradient(colors: tierGradient(tier), startPoint: .leading, endPoint: .trailing)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 16)

            VStack(spacing: 1) {
                ForEach(items) { entry in
                    perkRow(entry)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func perkRow(_ entry: PerkTierEntry) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: entry.iconURLString.flatMap(URL.init)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                } else {
                    Circle().fill(Color.white.opacity(0.08))
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                Text(entry.slotLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.gray)
            }

            Spacer()

            Image(systemName: "chevron.down")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.gray.opacity(0.6))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func tierGradient(_ tier: String) -> [Color] {
        switch tier {
        case "META":
            return [Color(red: 0.95, green: 0.25, blue: 0.35), Color(red: 0.95, green: 0.35, blue: 0.65)]
        case "TIER A":
            return [Color(red: 0.2, green: 0.8, blue: 0.55), Color(red: 0.25, green: 0.55, blue: 0.95)]
        case "TIER B":
            return [Color(red: 0.25, green: 0.55, blue: 0.95), Color(red: 0.4, green: 0.4, blue: 0.9)]
        case "TIER C":
            return [Color.gray.opacity(0.6), Color.gray.opacity(0.35)]
        default: // TIER D
            return [Color(red: 0.7, green: 0.2, blue: 0.2), Color(red: 0.45, green: 0.15, blue: 0.15)]
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 32))
                .foregroundColor(.gray.opacity(0.5))
            Text("No perk data yet")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white.opacity(0.7))
            Button("Retry") { Task { await refresh() } }
                .foregroundColor(.orange)
        }
    }
}
