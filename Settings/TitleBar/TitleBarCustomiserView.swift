//
//  TitleBarCustomiserView.swift
//  Grim
//  Settings > Interface > Title Bar & Layout.
//  Pick the main-screen style (Classic / X / X Black / TikTok / YouTube) and tune it.
//

import SwiftUI

struct TitleBarCustomiserView: View {
    @Environment(\.menuTokens) private var tokens
    private let settings = TitleBarSettings.shared

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                header
                TitleBarLivePreview()
                styleSection
                iconsSection
                swapIconSection
                titleBarSection
                tabBarSection
                pagesSection
                resetButton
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

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("INTERFACE · LAYOUT")
                .font(tokens.typography.eyebrow)
                .tracking(tokens.typography.eyebrowTracking)
                .foregroundStyle(
                    LinearGradient(colors: tokens.colors.eyebrowGradient,
                                   startPoint: .leading, endPoint: .trailing)
                )
            Text("Title Bar")
                .font(tokens.typography.largeTitle)
                .foregroundColor(tokens.colors.textPrimary)
        }
        .padding(.top, 4)
    }

    private var styleSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Style").menuSectionHeaderStyle()
            MenuGroupedSection {
                ForEach(Array(TitleBarStyle.allCases.enumerated()), id: \.element) { index, style in
                    if index > 0 { MenuRowDivider() }
                    Button { choose(style) } label: {
                        TitleBarStyleRow(style: style, isSelected: settings.config.style == style)
                    }
                    .buttonStyle(PressableRowStyle())
                }
            }
        }
    }

    private var iconsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Icons").menuSectionHeaderStyle()
            MenuGroupedSection {
                ForEach(TabIconPack.allCases) { pack in
                    Button { chooseIcons(pack) } label: {
                        TitleBarOptionRow(title: pack.title, subtitle: pack.subtitle, samples: pack.samples,
                                          isSelected: settings.config.iconPack == pack)
                    }
                    .buttonStyle(PressableRowStyle())
                    MenuRowDivider()
                }
                coloringRow
                MenuRowDivider()
                NavigationLink { TabIconEditorView() } label: { customiseTabsRow }
                    .buttonStyle(PressableRowStyle())
            }
        }
    }

    private var swapIconSection: some View {
        let current = settings.config.swapIcon
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Centre Button").menuSectionHeaderStyle()
            MenuGroupedSection {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(SwapIcon.allCases) { icon in
                        let selected = icon == current
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(.snappy) { settings.update { $0.swapIcon = icon } }
                        } label: {
                            VStack(spacing: 6) {
                                SwapGlyph(icon: icon, page: .primary, size: 22, weight: .medium)
                                    .foregroundStyle(selected ? tokens.colors.accent : tokens.colors.textPrimary)
                                    .frame(height: 28)
                                Text(icon.title)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(tokens.colors.textSecondary)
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
                        .accessibilityLabel(icon.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.vertical, tokens.spacing.rowVerticalPadding)
                .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
            }
        }
    }

    private var customiseTabsRow: some View {
        let count = settings.config.tabIconOverrides.count
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Customise Each Tab").font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                Text(count == 0 ? "Pick an icon per tab" : "\(count) custom")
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

    private var coloringRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Selected Icon Colour")
                .font(tokens.typography.title)
                .foregroundColor(tokens.colors.textPrimary)
            Picker("Selected Icon Colour", selection: settings.binding(\.iconColoring)) {
                ForEach(TabIconColoring.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
    }

    private func chooseIcons(_ pack: TabIconPack) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.snappy) { settings.update { $0.iconPack = pack } }
    }

    private var titleBarSection: some View {
        let config = settings.config
        let live = config.style.usesTitleBar
        return VStack(alignment: .leading, spacing: 6) {
            Text("Title Bar").menuSectionHeaderStyle()
            MenuGroupedSection {
                toggleRow("Show Title Bar", live ? "Off by default · always hidden on the Browser tab" : "Pick TikTok or YouTube to use it",
                          settings.binding(\.showsTitleBar), enabled: live)
                MenuRowDivider()
                toggleRow("Profile Photo", "Tap it to open the Menu tab",
                          settings.binding(\.showsAvatar), enabled: live && config.showsTitleBar)
                MenuRowDivider()
                toggleRow("Search Button", "Jumps to the Browser tab",
                          settings.binding(\.showsSearch), enabled: live && config.showsTitleBar)
            }
        }
    }

    private var tabBarSection: some View {
        let live = settings.config.style.usesTitleBar
        return VStack(alignment: .leading, spacing: 6) {
            Text("Tab Bar").menuSectionHeaderStyle()
            MenuGroupedSection {
                toggleRow("Tab Labels", "Text under each icon",
                          settings.binding(\.showsTabLabels), enabled: live)
                MenuRowDivider()
                toggleRow("Floating Tab Bar", live ? "Lifts into a floating bar while you scroll" : "Classic already floats",
                          settings.binding(\.floatingTabBar), enabled: live, beta: true)
                MenuRowDivider()
                toggleRow("Haptics", "Taps on tabs, pages and the centre button",
                          settings.binding(\.haptics))
            }
        }
    }

    private var pagesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Page Names").menuSectionHeaderStyle()
            MenuGroupedSection {
                nameRow("First Page", limited(\.primaryPageName), TitleBarConfig.defaultPrimaryName)
                MenuRowDivider()
                nameRow("Second Page", limited(\.secondaryPageName), TitleBarConfig.defaultSecondaryName)
            }
            .disabled(!settings.config.style.usesTitleBar)
            .opacity(settings.config.style.usesTitleBar ? 1 : 0.4)
        }
    }

    private var resetButton: some View {
        Button(role: .destructive) {
            withAnimation(.snappy) { settings.reset() }
        } label: {
            Text("Reset to Classic")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tokens.colors.destructive)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(tokens.colors.destructive.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    // MARK: Rows

    private func choose(_ style: TitleBarStyle) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.snappy) { settings.select(style) }
    }

    private func toggleRow(_ title: String, _ subtitle: String,
                           _ binding: Binding<Bool>, enabled: Bool = true,
                           beta: Bool = false) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title).font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                    if beta { betaBadge }
                }
                Text(subtitle).font(tokens.typography.subtitle).foregroundColor(tokens.colors.textSecondary)
            }
            Spacer(minLength: 4)
            Toggle("", isOn: binding).labelsHidden().tint(tokens.colors.accent)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .opacity(enabled ? 1 : 0.4)
        .disabled(!enabled)
    }

    private var betaBadge: some View {
        Text("BETA")
            .font(.system(size: 9, weight: .heavy))
            .tracking(0.6)
            .foregroundColor(tokens.colors.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tokens.colors.accent.opacity(0.18)))
            .accessibilityLabel("Beta")
    }

    private func nameRow(_ title: String, _ binding: Binding<String>, _ placeholder: String) -> some View {
        HStack(spacing: 12) {
            Text(title).font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
            Spacer(minLength: 4)
            TextField("", text: binding, prompt: Text(placeholder).foregroundColor(tokens.colors.textSecondary))
                .font(tokens.typography.title)
                .foregroundColor(tokens.colors.accent)
                .multilineTextAlignment(.trailing)
                .submitLabel(.done)
                .frame(maxWidth: 150)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
    }

    /// Page names are capped at 14 characters so the title bar never truncates.
    private func limited(_ keyPath: WritableKeyPath<TitleBarConfig, String> & Sendable) -> Binding<String> {
        let base = settings.binding(keyPath)
        return Binding(get: { base.wrappedValue },
                       set: { base.wrappedValue = String($0.prefix(14)) })
    }
}
