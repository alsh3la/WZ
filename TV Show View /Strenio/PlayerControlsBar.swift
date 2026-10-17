//
//  PlayerControlsBar.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  PlayerControlsBar.swift
//  Bottom player bar: scrubber, elapsed / remaining time, Next Episode.
//

import SwiftUI

struct PlayerControlsBar: View {
    let position: TimeInterval
    let duration: TimeInterval
    let nextTitle: String?
    let onSeek: (TimeInterval) -> Void
    let onNext: () -> Void
    let onInteract: () -> Void

    @State private var scrubbing = false
    @State private var scrubValue = 0.0

    private var shown: Double { scrubbing ? scrubValue : position }

    var body: some View {
        VStack(spacing: 8) {
            Slider(
                value: Binding(get: { shown }, set: { scrubValue = $0 }),
                in: 0...max(duration, 1)
            ) { editing in
                if editing {
                    scrubbing = true
                    scrubValue = position
                } else {
                    onSeek(scrubValue)
                    scrubbing = false
                }
                onInteract()
            }
            .tint(.white)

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

    static func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let t = Int(seconds)
        return t >= 3600
            ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }
}
