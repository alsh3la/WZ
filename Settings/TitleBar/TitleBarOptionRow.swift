//
//  TitleBarOptionRow.swift
//  Selectable row with a strip of sample glyphs (used for icon packs).
//

import SwiftUI

struct TitleBarOptionRow: View {
    @Environment(\.menuTokens) private var tokens

    let title: String
    let subtitle: String
    let samples: [String]
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                Text(subtitle).font(tokens.typography.subtitle).foregroundColor(tokens.colors.textSecondary)
            }
            Spacer(minLength: 4)
            HStack(spacing: 10) {
                ForEach(samples, id: \.self) { name in
                    Image(systemName: name)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(tokens.colors.textSecondary)
                }
            }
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
    TitleBarOptionRow(title: "Soft", subtitle: "Rounded, friendly shapes",
                      samples: ["tray.full.fill", "books.vertical.fill", "music.note.list"], isSelected: true)
}
