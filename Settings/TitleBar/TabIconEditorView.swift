//
//  TabIconEditorView.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  TabIconEditorView.swift
//  Settings > Interface > Title Bar > Icons > Customise Each Tab.
//  Lists all 8 tabs; tap one to pick its icon from that tab's list.
//

import SwiftUI

struct TabIconEditorView: View {
    @Environment(\.menuTokens) private var tokens
    private let settings = TitleBarSettings.shared

    var body: some View {
        let config = settings.config
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("INTERFACE · ICONS")
                        .font(tokens.typography.eyebrow)
                        .tracking(tokens.typography.eyebrowTracking)
                        .foregroundStyle(LinearGradient(colors: tokens.colors.eyebrowGradient,
                                                        startPoint: .leading, endPoint: .trailing))
                    Text("Tab Icons")
                        .font(tokens.typography.largeTitle)
                        .foregroundColor(tokens.colors.textPrimary)
                }
                .padding(.top, 4)

                section("Page 1", tabs: TabPage.primary.tabs, config: config)
                section("Page 2", tabs: TabPage.secondary.tabs, config: config)

                Button(role: .destructive) {
                    withAnimation(.snappy) { settings.clearAllTabIcons() }
                } label: {
                    Text("Reset All to Pack Default")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(tokens.colors.destructive)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(tokens.colors.destructive.opacity(0.15)))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .disabled(config.tabIconOverrides.isEmpty)
                .opacity(config.tabIconOverrides.isEmpty ? 0.4 : 1)
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .menuScreenBackground(image: nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    private func section(_ title: String, tabs: [MainTab], config: TitleBarConfig) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).menuSectionHeaderStyle()
            MenuGroupedSection {
                ForEach(Array(tabs.enumerated()), id: \.element) { index, tab in
                    if index > 0 { MenuRowDivider() }
                    NavigationLink { TabIconPickerView(tab: tab) } label: { row(tab, config) }
                        .buttonStyle(PressableRowStyle())
                }
            }
        }
    }

    private func row(_ tab: MainTab, _ config: TitleBarConfig) -> some View {
        let custom = config.tabIconOverrides[tab.storageKey] != nil
        return HStack(spacing: 12) {
            Image(systemName: config.symbol(for: tab, filled: true))
                .font(.system(size: 18, weight: .medium))
                .foregroundColor(tokens.colors.accent)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(tab.label).font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                Text(custom ? "Custom icon" : "Pack default")
                    .font(tokens.typography.subtitle).foregroundColor(tokens.colors.textSecondary)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tokens.colors.chevron)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .contentShape(Rectangle())
    }
}

// MARK: - Per-tab picker

struct TabIconPickerView: View {
    @Environment(\.menuTokens) private var tokens
    let tab: MainTab
    private let settings = TitleBarSettings.shared
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        let config = settings.config
        let current = config.tabIconOverrides[tab.storageKey]
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                Text(tab.label)
                    .font(tokens.typography.largeTitle)
                    .foregroundColor(tokens.colors.textPrimary)
                    .padding(.top, 4)

                LazyVGrid(columns: columns, spacing: 12) {
                    cell(symbol: config.iconPack.symbol(for: tab, filled: true),
                         caption: "Default", selected: current == nil) { choose(nil) }
                    ForEach(TabIconCatalog.options(for: tab), id: \.self) { base in
                        cell(symbol: TabIconCatalog.pair(base).filled,
                             caption: nil, selected: current == base) { choose(base) }
                    }
                }
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.bottom, 24)
        }
        .menuScreenBackground(image: nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    private func choose(_ base: String?) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.snappy) { settings.setTabIcon(base, for: tab) }
    }

    private func cell(symbol: String, caption: String?, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundColor(selected ? tokens.colors.accent : tokens.colors.textPrimary)
                    .frame(height: 28)
                if let caption {
                    Text(caption)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(tokens.colors.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 68)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(selected ? 0.12 : 0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(selected ? tokens.colors.accent : .clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(TabPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}