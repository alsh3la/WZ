//
//  SwipeBackModifier.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  SwipeBackModifier.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  SwipeBackModifier.swift
//  Pure-SwiftUI "swipe from the left edge to go back" for screens that hide the
//  navigation bar / back button:
//
//      SomeScreen()
//          .swipeBack()
//
//  Drag right from the left edge: a chevron bubble follows your finger and goes
//  solid when you've pulled far enough; release to go back (a quick flick works too).
//
//  This replaces the old SwipeBack.swift (UIKit hook). DELETE that file.
//

import SwiftUI
import UIKit

private struct SwipeBackModifier: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @State private var progress: CGFloat = 0
    @State private var armed = false

    /// Distance (pt) that commits the back action.
    private let threshold: CGFloat = 90
    /// Width of the touch strip on the left edge.
    private let edgeWidth: CGFloat = 28
    /// Keeps the strip clear of a top-left back button.
    private let topClearance: CGFloat = 64

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            ZStack(alignment: .leading) {
                Color.clear
                    .frame(width: edgeWidth)
                    .frame(maxHeight: .infinity)
                    .padding(.top, topClearance)
                    .contentShape(Rectangle())
                    .gesture(drag)
                bubble
            }
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { v in
                let w = max(v.translation.width, 0)
                progress = min(w / threshold, 1)
                let nowArmed = progress >= 1
                if nowArmed != armed {
                    armed = nowArmed
                    if nowArmed { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                }
            }
            .onEnded { v in
                let flick = v.predictedEndTranslation.width > threshold * 2.2 && v.translation.width > 30
                let go = v.translation.width > threshold || flick
                withAnimation(.easeOut(duration: 0.2)) { progress = 0 }
                armed = false
                if go { dismiss() }
            }
    }

    private var bubble: some View {
        Image(systemName: "chevron.left")
            .font(.system(size: 16, weight: .bold))
            .foregroundColor(.white)
            .frame(width: 40, height: 40)
            .background(.ultraThinMaterial, in: Circle())
            .background(Circle().fill(Color.white.opacity(armed ? 0.25 : 0)))
            .overlay(Circle().stroke(Color.white.opacity(armed ? 0.7 : 0.2), lineWidth: 1))
            .scaleEffect(0.6 + 0.4 * progress)
            .offset(x: -44 + 64 * progress)
            .opacity(Double(progress))
            .allowsHitTesting(false)
    }
}

extension View {
    /// Swipe from the left edge to go back (pop) from this screen.
    func swipeBack() -> some View { modifier(SwipeBackModifier()) }
}