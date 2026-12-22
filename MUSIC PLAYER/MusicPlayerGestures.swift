//
//  MusicPlayerGestures.swift
//  Touch parts shared by the two full-screen players:
//  - MusicScrubber: the seek bar (time + lyric above the finger, drag up to cancel)
//  - MusicCoverCarousel: swipe the cover to change song
//

import SwiftUI
import UIKit

// MARK: - Scrubber

/// Thin capsule seek bar. Grows while held, shows where the finger is in a bubble above it,
/// and seeks on release. Dragging well above the bar puts the song back where it was.
struct MusicScrubber: View {
    let time: Double
    let duration: Double
    /// Text for a moment of the song (the lyric line sung there); nil shows only the time.
    var preview: (Double) -> String? = { _ in nil }
    /// True while the finger is down, so the screen can dim what's around the bar.
    var onScrubbing: (Bool) -> Void = { _ in }
    let onSeek: (Double) -> Void

    private struct Hold: Equatable {
        var fraction: Double
        var cancelling: Bool
    }

    /// Gesture state, not @State: it clears itself if iOS takes the touch away (a call, an alert),
    /// so the bar can't stay stuck under a finger that is gone.
    @GestureState private var hold: Hold?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let cancelDistance: CGFloat = 110

    private var liveFraction: Double {
        duration > 0 ? min(max(time / duration, 0), 1) : 0
    }

    private var fraction: Double {
        guard let hold, !hold.cancelling else { return liveFraction }
        return hold.fraction
    }

    private var shownTime: Double { fraction * duration }

    private var line: String? {
        guard let hold, !hold.cancelling else { return nil }
        return preview(hold.fraction * duration)
    }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                bar(width: max(geo.size.width, 1))
            }
            .frame(height: 24)

            timeLabels
        }
        .environment(\.layoutDirection, .leftToRight)     // time runs left to right in every language
        .onChange(of: hold != nil) { _, held in onScrubbing(held) }
        .sensoryFeedback(trigger: line) { (old: String?, new: String?) -> SensoryFeedback? in
            old != nil && new != nil ? .selection : nil
        }
        .sensoryFeedback(trigger: hold?.cancelling) { (old: Bool?, new: Bool?) -> SensoryFeedback? in
            old != nil && new != nil ? .impact(weight: .medium) : nil
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue(spokenPosition)
        .accessibilityAdjustableAction { direction in step(direction) }
    }

    private var spokenPosition: Text {
        Text(verbatim: musicTime(shownTime) + " of " + musicTime(duration))
    }

    private func step(_ direction: AccessibilityAdjustmentDirection) {
        guard duration > 0 else { return }
        switch direction {
        case .increment: onSeek(min(time + 15, duration))
        case .decrement: onSeek(max(time - 15, 0))
        @unknown default: break
        }
    }

    private func bar(width w: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.18))
            Capsule().fill(Color.white)
                .frame(width: max(w * CGFloat(fraction), 0))
        }
        .frame(height: hold != nil ? 10 : 6)
        .frame(maxHeight: .infinity)              // centred in a taller hit area
        .contentShape(Rectangle())
        .gesture(scrubGesture(width: w))
        .animation(.easeOut(duration: 0.15), value: hold != nil)
        .overlay(alignment: .topLeading) { floatingBubble(width: w) }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hold != nil)
    }

    private func scrubGesture(width w: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($hold) { v, state, _ in
                guard duration > 0 else { return }
                state = holdValue(v, width: w)
            }
            .onEnded { v in
                guard duration > 0 else { return }
                let end = holdValue(v, width: w)
                if !end.cancelling { onSeek(end.fraction * duration) }
            }
    }

    @ViewBuilder
    private func floatingBubble(width w: CGFloat) -> some View {
        if let hold {
            let finger: CGFloat = w * CGFloat(hold.fraction)
            bubble(time: shownTime, line: line, cancelling: hold.cancelling)
                .alignmentGuide(.top) { d in d[.bottom] + 12 }
                .alignmentGuide(.leading) { d in      // over the finger, kept inside the bar
                    let farthest: CGFloat = max(w - d.width, 0)
                    let x: CGFloat = min(max(finger - d.width / 2, 0), farthest)
                    return -x
                }
                .allowsHitTesting(false)
                .transition(bubbleTransition)
        }
    }

    private var bubbleTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85, anchor: .bottom))
    }

    private var timeLabels: some View {
        HStack {
            Text(musicTime(shownTime))
            Spacer()
            Text("-" + musicTime(max(duration - shownTime, 0)))
        }
        .font(.system(size: 12, weight: .medium, design: .monospaced))
        .foregroundColor(LibraryTheme.secondary)
    }

    private func holdValue(_ v: DragGesture.Value, width: CGFloat) -> Hold {
        Hold(fraction: min(max(v.location.x / width, 0), 1),
             cancelling: v.translation.height < -cancelDistance)
    }

    private func bubble(time: Double, line: String?, cancelling: Bool) -> some View {
        VStack(spacing: 3) {
            Text(musicTime(time))
                .font(.system(size: 24, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white)
            if cancelling {
                Text("Release to cancel")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(LibraryTheme.secondary)
            } else if let line {
                Text(line)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(LibraryTheme.accentSoft)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LibraryTheme.bar)
                .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
        )
    }
}

// MARK: - Cover carousel

/// The big cover with the previous / next covers waiting just off screen. The drag moves all three;
/// letting go past a third of the cover, or with a flick, changes song.
/// Previous here always means the previous song (the button restarts the current one first).
struct MusicCoverCarousel: View {
    @ObservedObject var player: MusicPlayerEngine
    let side: CGFloat
    let screenWidth: CGFloat

    @State private var drag: CGFloat = 0
    @State private var startX: CGFloat = 0
    @State private var lastX: CGFloat = 0
    @State private var lastMove = Date.distantPast
    @State private var speed: CGFloat = 0            // points per second
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Slot: Identifiable {
        let id: String
        let url: URL?
        let position: CGFloat                        // -1 previous, 0 current, 1 next
    }

    private var slots: [Slot] {
        var out = [Slot(id: player.current?.url.absoluteString ?? "none", url: player.current?.url, position: 0)]
        let sides: [(Int?, CGFloat)] = [(player.nextIndex, 1), (player.previousIndex, -1)]
        for (i, position) in sides {
            guard let i, player.queue.indices.contains(i) else { continue }
            let url = player.queue[i].url
            // The same song can sit on both sides (a queue of two on repeat): keep one of it.
            if !out.contains(where: { $0.id == url.absoluteString }) {
                out.append(Slot(id: url.absoluteString, url: url, position: position))
            }
        }
        return out
    }

    var body: some View {
        // Far enough apart that nothing peeks in at rest.
        let step = (screenWidth + side) / 2 + 12

        ZStack {
            // Keyed by song, so the cover that slides in is the one already on screen (no reload flash).
            ForEach(slots) { slot in
                cover(slot.url)
                    .offset(x: slot.position * step + drag)
                    .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86),
                               value: player.current?.id)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
        .gesture(LibraryHorizontalPan(
            enabled: player.current != nil,
            onBegan: { p in
                startX = p.x
                lastX = p.x
                lastMove = Date()
                speed = 0
            },
            onChanged: { p in
                let now = Date()
                let dt = now.timeIntervalSince(lastMove)
                if dt > 0.001 { speed = (p.x - lastX) / CGFloat(dt) }
                lastX = p.x
                lastMove = now
                let dx = p.x - startX
                drag = target(for: dx) == nil ? dx * 0.25 : dx     // nothing that way: resist
            },
            onEnded: { cancelled in finish(cancelled: cancelled) }
        ))
    }

    private func target(for dx: CGFloat) -> Int? {
        dx < 0 ? player.nextIndex : player.previousIndex
    }

    private func finish(cancelled: Bool) {
        let dx = lastX - startX
        // A finger that stopped before lifting is not a flick.
        let flick = Date().timeIntervalSince(lastMove) < 0.08 ? speed : 0
        let far = abs(dx) > side / 3
        let flicked = abs(flick) > 600 && abs(dx) > 24
        let sameWay = flick == 0 || (flick < 0) == (dx < 0) || abs(flick) < 200

        if !cancelled, far || flicked, sameWay, let i = target(for: dx) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            player.jump(toQueueIndex: i)
            drag = 0                                 // the covers' own animation carries on from here
        } else {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { drag = 0 }
        }
    }

    private func cover(_ url: URL?) -> some View {
        MusicArtworkView(url: url, side: side, corner: 28, iconSize: 80)
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(Color.white.opacity(0.1), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.55), radius: 28, y: 16)
            // Cover "breathes": full size while playing, slightly smaller paused.
            .scaleEffect(player.isPlaying ? 1 : 0.9)
            .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)
    }
}
