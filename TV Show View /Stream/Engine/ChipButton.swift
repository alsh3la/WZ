//
//  ChipButton.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  ChipButton.swift
//  Pill used for genre and season selection.
//

import SwiftUI

struct ChipButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundColor(isSelected ? .black : BS.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(isSelected ? Color.white : Color.white.opacity(0.06)))
        }
        .buttonStyle(.plain)
    }
}