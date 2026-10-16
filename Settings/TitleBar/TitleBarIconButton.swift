//
//  TitleBarIconButton.swift
//  22pt glyph inside a 44pt hit target, with the tab bar's press feedback.
//

import SwiftUI

struct TitleBarIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .regular))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TabPressStyle())
        .accessibilityLabel(label)
    }
}

#Preview {
    TitleBarIconButton(symbol: "magnifyingglass", label: "Search") {}
        .background(Color.black)
}
