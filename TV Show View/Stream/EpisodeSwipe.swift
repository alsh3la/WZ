//
//  EpisodeSwipe.swift
//  Grim
//
//  Swipe actions for an episode row. The rows live in a ScrollView (not a List), so SwiftUI's
//  .swipeActions is not available; this is the same idea built from a drag gesture.
//    • swipe LEFT  : mark watched / unwatched
//    • swipe RIGHT : mark everything up to this episode as watched
//  Release past the threshold to run the action; the row snaps back either way.
//

import SwiftUI
import UIKit

struct EpisodeSwipe: ViewModifier {
    let enabled: Bool
    let watched: Bool
    /// True from the moment a swipe starts until just after it ends, so the row's tap (Play) is ignored.
    @Binding var blockTap: Bool
    let onToggle: () -> Void
    let onUpToHere: () -> Void

    @State private var dx: CGFloat = 0
    @State private var engaged = false
    @State private var armed = false
    /// Goes back to false by itself when the system cancels the drag (scroll took over, call, etc.).
    @GestureState private var dragging = false

    private let threshold: CGFloat = 80
    private let maxPull: CGFloat = 130
    /// Keeps a right swipe clear of the screen-edge "swipe back" strip.
    private let edgeGuard: CGFloat = 44

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content
                .offset(x: dx)
                .overlay(alignment: dx < 0 ? .trailing : .leading) {
                    if dx != 0 { reveal }
                }
                .clipped()
                .simultaneousGesture(drag)
                .onChange(of: dragging) { _, isDragging in
                    if !isDragging { recoverIfCancelled() }
                }
        } else {
            content
        }
    }

    private var reveal: some View {
        let left = dx < 0
        let color: Color = left ? (watched ? .orange : .green) : BS.link
        let symbol = left ? (watched ? "eye.slash.fill" : "checkmark.circle.fill") : "checkmark.circle.fill"
        let title = left ? (watched ? "Unwatched" : "Watched") : "Up to here"
        return HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 16, weight: .bold))
            Text(title).font(.system(size: 12, weight: .bold, design: .rounded)).lineLimit(1)
        }
        .foregroundColor(.black.opacity(0.85))
        .scaleEffect(armed ? 1.06 : 1)
        .frame(width: abs(dx))
        .frame(maxHeight: .infinity)
        .background(color.opacity(armed ? 0.95 : 0.7))
        .clipped()
        .animation(.easeOut(duration: 0.12), value: armed)
        .allowsHitTesting(false)
    }

    /// A cancelled drag never calls `onEnded`, which used to leave `blockTap` stuck on and every row ignoring taps.
    /// If the drag is over and the swipe is still engaged after a moment, `onEnded` didn't run: clean up here.
    private func recoverIfCancelled() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !dragging, engaged else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dx = 0 }
            engaged = false
            armed = false
            blockTap = false
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .global)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { v in
                let w = v.translation.width
                if !engaged {
                    // Only a clearly horizontal swipe; vertical drags stay with the scroll view.
                    guard abs(w) > abs(v.translation.height) * 1.6,
                          w < 0 || v.startLocation.x > edgeGuard else { return }
                    engaged = true
                    blockTap = true
                }
                dx = min(max(w, -maxPull), maxPull)
                let nowArmed = abs(dx) >= threshold
                if nowArmed != armed {
                    armed = nowArmed
                    if nowArmed { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                }
            }
            .onEnded { _ in
                let run = engaged && armed
                let leftSwipe = dx < 0
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dx = 0 }
                engaged = false
                armed = false
                if run { leftSwipe ? onToggle() : onUpToHere() }
                // The row's button fires on touch-up, around the same moment as this: keep Play blocked a beat longer.
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    blockTap = false
                }
            }
    }
}
