//
//  TitleBarStyleRow.swift
//  One selectable style row in the customiser (same look as SettingsRow).
//

import SwiftUI

struct TitleBarStyleRow: View {
    @Environment(\.menuTokens) private var tokens

    let style: TitleBarStyle
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                    .fill(tokens.colors.accents.blue.background)
                    .frame(width: 32, height: 32)
                Image(systemName: style.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(tokens.colors.accents.blue.foreground)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(style.title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                Text(style.subtitle)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 20))
                .foregroundColor(isSelected ? tokens.colors.accent : tokens.colors.chevron)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#Preview {
    TitleBarStyleRow(style: .tiktok, isSelected: true)
}
