//
//  LibraryTheme.swift
//  Wz
//
//  Created by rs on 11/10/2026.
//


//
//  LibraryTheme.swift
//  Shared theme for the Library tab (colors sampled from the app's Settings screen).
//

import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

enum LibraryTheme {
    static let bgTop       = Color(hex: 0x0B0D14)
    static let bgBottom    = Color(hex: 0x000000)
    static let card        = Color(hex: 0x111216)
    static let stroke      = Color.white.opacity(0.06)
    static let accent      = Color(hex: 0x4978E2)   // links, toggles, selected chips
    static let accentSoft  = Color(hex: 0x8FB5E6)   // icons on tiles
    static let tile        = Color(hex: 0x112B50)   // icon tile background
    static let fab         = Color(hex: 0x71B1F2)   // floating + (same as tab bar +)
    static let danger      = Color(hex: 0xD15651)
    static let secondary   = Color(hex: 0x8E8E92)
    static let chevron     = Color(hex: 0x48484A)
    static let bar         = Color(hex: 0x1C1C1E)   // floating bar / chips
    static let corner: CGFloat = 22

    static let eyebrow = LinearGradient(colors: [Color(hex: 0x86ACF5), Color(hex: 0x9A8DF1)],
                                        startPoint: .leading, endPoint: .trailing)
}

struct LibraryBackground: View {
    var body: some View {
        LinearGradient(stops: [
            .init(color: LibraryTheme.bgTop, location: 0),
            .init(color: Color(hex: 0x010101), location: 0.6),
            .init(color: LibraryTheme.bgBottom, location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }
}

extension View {
    func libraryBackground() -> some View {
        background(LibraryBackground().ignoresSafeArea())
    }

    func libraryCard(corner: CGFloat = LibraryTheme.corner) -> some View {
        background(RoundedRectangle(cornerRadius: corner, style: .continuous).fill(LibraryTheme.card))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).stroke(LibraryTheme.stroke, lineWidth: 1))
    }
}

/// "PROFILE · APPEARANCE" eyebrow + big heavy title.
struct LibraryHeader: View {
    let eyebrow: String
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(eyebrow.uppercased())
                .font(.system(size: 16, weight: .heavy))
                .tracking(4)
                .foregroundStyle(LibraryTheme.eyebrow)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(title)
                .font(.system(size: 44, weight: .heavy))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LibrarySectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 13, weight: .semibold))
            .tracking(1.2)
            .foregroundColor(LibraryTheme.secondary)
            .padding(.leading, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Card-shaped list row background (use with List + hidden separators).
struct LibraryRowBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(LibraryTheme.card)
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(LibraryTheme.stroke, lineWidth: 1))
            .padding(.horizontal, 16)
            .padding(.vertical, 3)
    }
}

/// Navy tile with light-blue symbol (like the Import & Export icon).
struct LibraryIconTile: View {
    let symbol: String
    var side: CGFloat = 40

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.45, weight: .medium))
            .foregroundColor(LibraryTheme.accentSoft)
            .frame(width: side, height: side)
            .background(LibraryTheme.tile, in: RoundedRectangle(cornerRadius: side * 0.26, style: .continuous))
    }
}