//
//  PlayerControlsBar.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  PlayerControlsBar.swift
//  Bottom player bar: scrubber, elapsed / remaining time, Next Episode.
//  The scrubber draws the skip segments (recap / intro / credits / preview)
//  reported by the online databases as coloured stretches of the track.
//

import SwiftUI
import UIKit

struct PlayerControlsBar: View {
    let position: TimeInterval
    let duration: TimeInterval
    /// Skip segments for this episode, in time order (empty: none known).
    var marks: [TimelineMark] = []
    let nextTitle: String?
    let onSeek: (TimeInterval) -> Void
    let onNext: () -> Void
    let onInteract: () -> Void

    /// Re-renders the bar live when the Accent Theme changes.
    @ObservedObject private var themeManager = AccentThemeManager.shared
    @State private var scrubbing = false
    @State private var scrubValue = 0.0

    private var theme: AccentTheme { themeManager.current }
    private var shown: Double { scrubbing ? scrubValue : position }

    var body: some View {
        VStack(spacing: 8) {
            scrubber

            HStack {
                Text(Self.format(shown))
                Spacer()
                if let nextTitle {
                    Button { onNext(); onInteract() } label: {
                        HStack(spacing: 6) {
                            Text("Next: \(nextTitle)").lineLimit(1)
                            Image(systemName: "forward.end.fill")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("-" + Self.format(max(duration - shown, 0)))
            }
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundColor(.white)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }

    // MARK: Scrubber (themed progress bar)

    /// Played part uses the Accent Theme gradient, the thumb carries the accent ring + glow.
    /// Segment markers sit on top of the played part as thin coloured stretches.
    private var scrubber: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let span = max(duration, 1)
            let fraction = min(max(shown / span, 0), 1)
            let trackHeight: CGFloat = scrubbing ? 8 : 5
            let thumbSize: CGFloat = scrubbing ? 22 : 16

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.22))
                    .frame(height: trackHeight)
                Capsule()
                    .fill(LinearGradient(colors: theme.gradient, startPoint: .leading, endPoint: .trailing))
                    .frame(width: width * fraction, height: trackHeight)
                // Skip segments (recap / intro / credits / preview) from SkipDB / IntroDB / TheIntroDB.
                ForEach(marks) { mark in
                    let start = min(max(mark.start / span, 0), 1)
                    let end = min(max(mark.end / span, 0), 1)
                    Capsule()
                        .fill(Self.markColor(mark.kind))
                        .frame(width: max(width * (end - start), 3), height: trackHeight + 1)
                        .offset(x: width * start)
                }
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(theme.accent, lineWidth: 3))
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: theme.accent.opacity(0.6), radius: scrubbing ? 8 : 5)
                    .offset(x: width * fraction - thumbSize / 2)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !scrubbing { scrubbing = true; onInteract() }
                        scrubValue = min(max(Double(v.location.x / width), 0), 1) * span
                    }
                    .onEnded { v in
                        let target = min(max(Double(v.location.x / width), 0), 1) * span
                        onSeek(target)
                        scrubbing = false
                        onInteract()
                    }
            )
            .animation(.easeOut(duration: 0.12), value: scrubbing)
        }
        .frame(height: 28)
    }

    /// Segment colours: recap amber, intro teal, credits violet, preview rose.
    static func markColor(_ kind: SegmentKind) -> Color {
        switch kind {
        case .recap:   return Color(hex: 0xFFB74D)
        case .intro:   return Color(hex: 0x46D6B4)
        case .credits: return Color(hex: 0x8E7CFF)
        case .preview: return Color(hex: 0xFF8A80)
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let t = Int(seconds)
        return t >= 3600
            ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }
}
