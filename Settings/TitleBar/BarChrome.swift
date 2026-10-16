//
//  BarChrome.swift
//  Flat bar background that bleeds under the status bar / home indicator,
//  plus a true 1-pixel hairline on the inner edge.
//

import SwiftUI

struct BarChrome: ViewModifier {
    let background: Color
    let hairline: Color?
    /// The screen edge the bar is attached to.
    let edge: VerticalEdge

    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        content
            .background(background.ignoresSafeArea(edges: edge == .top ? .top : .bottom))
            .overlay(alignment: edge == .top ? .bottom : .top) {
                if let hairline {
                    hairline.frame(height: 1 / displayScale)
                }
            }
    }
}

extension View {
    func barChrome(background: Color, hairline: Color?, edge: VerticalEdge) -> some View {
        modifier(BarChrome(background: background, hairline: hairline, edge: edge))
    }
}

#Preview {
    Text("Bar")
        .frame(maxWidth: .infinity, minHeight: 44)
        .barChrome(background: .black, hairline: .gray, edge: .top)
}
