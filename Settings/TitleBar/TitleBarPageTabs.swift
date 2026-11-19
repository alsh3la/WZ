//
//  TitleBarPageTabs.swift
//  The two pages (primary / secondary tab sets) as a title-bar switch.
//  .fullWidth = X "For you | Following", .centered = TikTok "Following | For You",
//  .chips = YouTube category chips, .segmented = X Black sliding accent pill.
//

import SwiftUI

struct TitleBarPageTabs: View {
    enum Layout { case fullWidth, centered, chips, segmented }

    let layout: Layout
    let page: TabPage
    let primaryName: String
    let secondaryName: String
    var accent: Color = .white
    /// Unselected label colour; nil = the layout's default white tint.
    var idleColor: Color? = nil
    let onSelect: (TabPage) -> Void

    @Namespace private var indicator
    private let settings = TitleBarSettings.shared

    var body: some View {
        switch layout {
        case .fullWidth:
            HStack(spacing: 0) {
                underlined(.primary, primaryName)
                underlined(.secondary, secondaryName)
            }
        case .centered:
            HStack(spacing: 0) {
                underlined(.primary, primaryName)
                Rectangle().fill(Color.white.opacity(0.3)).frame(width: 1, height: 12)
                underlined(.secondary, secondaryName)
            }
        case .chips:
            HStack(spacing: 8) {
                chip(.primary, primaryName)
                chip(.secondary, secondaryName)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .animation(.snappy(duration: 0.2), value: page)
        case .segmented:
            HStack(spacing: 0) {
                segment(.primary, primaryName)
                segment(.secondary, secondaryName)
            }
            .padding(3)
            .background(Capsule().fill(Color.white.opacity(0.07)))
            .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
            .animation(.spring(response: 0.32, dampingFraction: 0.8), value: page)
        }
    }

    private func segment(_ target: TabPage, _ name: String) -> some View {
        let on = page == target
        return Button { select(target) } label: {
            Text(name)
                .font(.system(size: 14, weight: on ? .bold : .semibold, design: .rounded))
                .foregroundStyle(on ? Color.white : (idleColor ?? Color.white.opacity(0.55)))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background {
                    if on {
                        Capsule()
                            .fill(LinearGradient(colors: [accent, accent.opacity(0.78)],
                                                 startPoint: .top, endPoint: .bottom))
                            .shadow(color: accent.opacity(0.4), radius: 6, y: 2)
                            .matchedGeometryEffect(id: "pageSegment", in: indicator)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func select(_ target: TabPage) {
        guard target != page else { return }
        if settings.config.haptics { UISelectionFeedbackGenerator().selectionChanged() }
        onSelect(target)
    }

    private func underlined(_ target: TabPage, _ name: String) -> some View {
        let on = page == target
        let full = layout == .fullWidth
        let idle = idleColor ?? Color.white.opacity(full ? 0.5 : 0.6)
        return Button { select(target) } label: {
            Text(name)
                .font(.system(size: full ? 15 : 17, weight: on ? .bold : .semibold))
                .foregroundStyle(on ? Color.white : idle)
                .lineLimit(1)
                .padding(.horizontal, full ? 0 : 14)
                .padding(.vertical, 13)
                .background(alignment: .bottom) { if on { underline(full: full) } }
                .frame(maxWidth: full ? .infinity : nil, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func underline(full: Bool) -> some View {
        Group {
            if full {
                Capsule().fill(accent).frame(height: 4).padding(.horizontal, -8)
            } else {
                Capsule().fill(Color.white).frame(width: 22, height: 2).offset(y: -7)
            }
        }
        .matchedGeometryEffect(id: "pageUnderline", in: indicator)
    }

    private func chip(_ target: TabPage, _ name: String) -> some View {
        let on = page == target
        return Button { select(target) } label: {
            Text(name)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(on ? Color.black : Color.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(on ? Color.white : Color.white.opacity(0.1))
                )
        }
        .buttonStyle(TabPressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
