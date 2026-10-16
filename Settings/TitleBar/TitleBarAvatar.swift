//
//  TitleBarAvatar.swift
//  Profile photo button for the title bar (falls back to a person glyph).
//

import SwiftUI

struct TitleBarAvatar: View {
    let image: UIImage?
    var size: CGFloat = 32
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            avatar
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TabPressStyle())
        .accessibilityLabel("Profile and menu")
    }

    private var avatar: some View {
        Group {
            if let image {
                // Overlay + no hit testing: a scaledToFill photo overflows its frame.
                Color.clear.overlay {
                    Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false)
                }
            } else {
                ZStack {
                    Circle().fill(Color.white.opacity(0.14))
                    Image(systemName: "person.fill")
                        .font(.system(size: size * 0.45, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.7))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
    }
}

#Preview {
    TitleBarAvatar(image: nil) {}
        .background(Color.black)
}
