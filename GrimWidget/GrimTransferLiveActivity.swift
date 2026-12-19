//
//  GrimTransferLiveActivity.swift
//  GrimWidgetExtension
//
//  Lock Screen + Dynamic Island for Drop transfers and downloads.
//  Started and updated by the app (GrimLiveActivityCenter.swift).
// RS

import ActivityKit
import WidgetKit
import SwiftUI

struct GrimTransferLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GrimTransferAttributes.self) { context in
            GTLockView(source: context.attributes.source, state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.88))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let source = context.attributes.source
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    GTIcon(source: source, state: state, size: 26)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(GT.status(state))
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(GT.tint(state))
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(state.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(.white)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        if state.phase == .active {
                            ProgressView(value: GT.clamped(state.fraction))
                                .tint(GT.tint(state))
                        }
                        Text("\(source.label) · \(state.detail)")
                            .font(.caption)
                            .lineLimit(1)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                GTIcon(source: source, state: state, size: 16)
            } compactTrailing: {
                GTRing(state: state, size: 16)
            } minimal: {
                GTRing(state: state, size: 16)
            }
            .keylineTint(GT.tint(state))
        }
    }
}

// MARK: - Pieces

private enum GT {
    static let accent = Color(red: 0.36, green: 0.62, blue: 1.0)
    static let success = Color(red: 0.20, green: 0.83, blue: 0.60)
    static let danger = Color(red: 0.97, green: 0.44, blue: 0.44)

    static func tint(_ s: GrimTransferAttributes.ContentState) -> Color {
        switch s.phase {
        case .active: accent
        case .done: success
        case .failed: danger
        }
    }

    static func status(_ s: GrimTransferAttributes.ContentState) -> String {
        switch s.phase {
        case .active: "\(Int((clamped(s.fraction) * 100).rounded()))%"
        case .done: "Done"
        case .failed: "Failed"
        }
    }

    static func clamped(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }

    static func symbol(_ source: GrimTransferAttributes.Source, _ s: GrimTransferAttributes.ContentState) -> String {
        switch s.phase {
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .active:
            if source == .download { return "arrow.down.to.line.circle.fill" }
            return s.sending ? "arrow.up.circle.fill" : "arrow.down.circle.fill"
        }
    }
}

private struct GTIcon: View {
    let source: GrimTransferAttributes.Source
    let state: GrimTransferAttributes.ContentState
    let size: CGFloat

    var body: some View {
        Image(systemName: GT.symbol(source, state))
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(GT.tint(state))
    }
}

private struct GTRing: View {
    let state: GrimTransferAttributes.ContentState
    let size: CGFloat

    var body: some View {
        if state.phase == .active {
            ZStack {
                Circle().stroke(Color.white.opacity(0.2), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: GT.clamped(state.fraction))
                    .stroke(GT.tint(state), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: size, height: size)
        } else {
            Image(systemName: state.phase == .done ? "checkmark" : "exclamationmark")
                .font(.system(size: size * 0.75, weight: .bold))
                .foregroundStyle(GT.tint(state))
        }
    }
}

private struct GTLockView: View {
    let source: GrimTransferAttributes.Source
    let state: GrimTransferAttributes.ContentState

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            GTIcon(source: source, state: state, size: 30)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(source.label.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .kerning(0.6)
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    Text(GT.status(state))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(GT.tint(state))
                }
                Text(state.title)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white)
                if state.phase == .active {
                    ProgressView(value: GT.clamped(state.fraction))
                        .tint(GT.tint(state))
                }
                Text(state.detail)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(16)
    }
}
