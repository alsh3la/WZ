//
//  TitleBarLivePreview.swift
//  Interactive mock of the main screen using the real title bar / tab bar views.
//  Page tabs, icons and the swap button work locally; nothing else is touched.
//

import SwiftUI

struct TitleBarLivePreview: View {
    @ObservedObject private var accentTheme = AccentThemeManager.shared
    private let settings = TitleBarSettings.shared

    @State private var page: TabPage = .primary
    @State private var tab: MainTab = .inbox

    var body: some View {
        let config = settings.config
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                if config.style.usesTitleBar && config.showsTitleBar {
                    MainTitleBar(page: page, onPage: setPage, onAvatar: {}, onSearch: {})
                }
                skeleton
                bottomBar(config)
            }
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(Color.white.opacity(0.1), lineWidth: 1)
            )
            Text("Try the page tabs, icons and centre button.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .animation(.snappy, value: config)
    }

    private func setPage(_ target: TabPage) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            page = target
            tab = target.tabs[0]
        }
    }

    private var skeleton: some View {
        VStack(spacing: 10) {
            ForEach(0..<4, id: \.self) { i in
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 5) {
                        Capsule().fill(Color.white.opacity(0.10)).frame(width: i % 2 == 0 ? 120 : 90, height: 8)
                        Capsule().fill(Color.white.opacity(0.06)).frame(width: 170, height: 6)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func bottomBar(_ config: TitleBarConfig) -> some View {
        if config.style == .classic {
            classicPill
        } else {
            SocialTabBar(style: config.style) {
                item(0, config); item(1, config)
                SocialSwapButton(style: config.style, page: page, pulse: false,
                                 accent: accentTheme.current.fab) { setPage(page.toggled) }
                item(2, config); item(3, config)
            }
        }
    }

    private func item(_ index: Int, _ config: TitleBarConfig) -> some View {
        let target = page.tabs[index]
        return Button { tab = target } label: {
            SocialTabItem(tab: target, isSelected: tab == target, style: config.style,
                          showsLabel: config.showsTabLabels)
        }
        .buttonStyle(.plain)
    }

    private var classicPill: some View {
        HStack(spacing: 2) {
            pillIcon(0); pillIcon(1)
            Button { setPage(page.toggled) } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(accentTheme.current.fab))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            pillIcon(2); pillIcon(3)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color(red: 0.11, green: 0.11, blue: 0.12)))
        .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 1))
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private func pillIcon(_ index: Int) -> some View {
        let target = page.tabs[index]
        let on = tab == target
        return Button { tab = target } label: {
            TabIconView(tab: target, isSelected: on, size: 16, weight: .semibold,
                        outlineWhenIdle: settings.config.iconPack != .classic,
                        idleColor: Color.gray.opacity(0.55))
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.white.opacity(on ? 0.14 : 0)))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    TitleBarLivePreview()
        .padding()
        .background(Color.black)
}
