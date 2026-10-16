//
//  AppHeaderTheme.swift
//  Shared "eyebrow + heavy rounded title" header theme used across screens
//  (Menu, Settings, Inbox, ...). Kept as plain static values rather than
//  the full MenuTokenProviding environment system so any screen can pick
//  it up without being wired into the Menu tab's environment chain.
//

import SwiftUI

enum AppHeaderTheme {
    /// Dark navy-to-black wash painted behind a themed screen, top to bottom.
    static let backgroundGradient: [Color] = [
        Color(red: 0.043, green: 0.055, blue: 0.086),
        Color(red: 0.024, green: 0.027, blue: 0.043),
        Color.black
    ]

    /// Blue-to-purple wash used for the small eyebrow label above a large title.
    /// Follows the Accent Theme chosen in Settings (AccentTheme.swift).
    static var eyebrowGradient: [Color] {
        AccentThemeManager.shared.current.gradient
    }

    static let largeTitleFont: Font = .system(size: 42, weight: .heavy, design: .rounded)
    static let eyebrowFont: Font = .system(size: 13, weight: .bold, design: .rounded)
    static let eyebrowTracking: CGFloat = 2.5

    /// Convenience so callers don't repeat the same LinearGradient boilerplate.
    /// Pass the user's custom background image (set in Settings) when the
    /// screen should honor it — it's layered over the gradient and dimmed
    /// for legibility, matching MenuView's own background treatment.
    static func backgroundView(image: UIImage? = nil) -> some View {
        ZStack {
            LinearGradient(colors: backgroundGradient, startPoint: .top, endPoint: .bottom)
            if let image {
                // The photo is an *overlay* on a flexible Color.clear, so its
                // intrinsic pixel size never reaches layout. A bare
                // scaledToFill Image here makes this view as big as the photo,
                // which pushed content off-screen whenever the view was used
                // as a ZStack child (e.g. Game Hub) instead of in .background.
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .allowsHitTesting(false)
                    }
                    .overlay(Color.black.opacity(0.45))
                    .clipped()
            }
        }
        .ignoresSafeArea()
    }

    static func eyebrowText(_ label: String) -> some View {
        Text(label)
            .font(eyebrowFont)
            .tracking(eyebrowTracking)
            .foregroundStyle(
                LinearGradient(colors: eyebrowGradient, startPoint: .leading, endPoint: .trailing)
            )
    }
}
