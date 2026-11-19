//
//  CountdownStyle.swift
//  Grim
//
//  Countdowns, part 2 of 4: the shared look.
//
//  Quiet, editorial dark style: flat surfaces, hairline borders, light-weight numerals,
//  one accent per event used sparingly. No glows, no shadows on colour, no rainbow or
//  pink accents. Icons are SF Symbols plus the event's own CountdownIcon.
//

import SwiftUI

// MARK: - Tokens

enum CDStyle {
    static let background    = Color(hex: 0x09090B)
    static let surface       = Color.white.opacity(0.045)
    static let surfaceRaised = Color.white.opacity(0.07)
    static let hairline      = Color.white.opacity(0.08)
    static let textPrimary   = Color.white
    static let textSecondary = Color.white.opacity(0.62)
    static let textTertiary  = Color.white.opacity(0.36)
    static let done          = Color(hex: 0x86C9A4)       // muted green
    static var danger: Color { LibraryTheme.danger }
    static var accent: Color { LibraryTheme.accent }      // follows Settings → Accent Theme

    static let radius: CGFloat = 20
    static let rowRadius: CGFloat = 16

    /// Event colours: muted, no pinks.
    static let palette: [(hex: String, name: String)] = [
        (CountdownEvent.themeAccent, "Theme"),
        ("#94A3B8", "Slate"),
        ("#60A5FA", "Blue"),
        ("#38BDF8", "Sky"),
        ("#2DD4BF", "Teal"),
        ("#4ADE80", "Mint"),
        ("#FBBF24", "Amber"),
        ("#D6C7A1", "Sand"),
    ]

    static func numerals(_ size: CGFloat) -> Font {
        .system(size: size, weight: .light, design: .rounded).monospacedDigit()
    }

    static let eyebrow = Font.system(size: 11, weight: .semibold)
}

// MARK: - Surfaces

struct CDCard: ViewModifier {
    var radius: CGFloat = CDStyle.radius
    var selected = false
    var accent: Color = CDStyle.accent

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(CDStyle.surface))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(selected ? accent : CDStyle.hairline, lineWidth: selected ? 1.5 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

extension View {
    func cdCard(radius: CGFloat = CDStyle.radius, selected: Bool = false, accent: Color = CDStyle.accent) -> some View {
        modifier(CDCard(radius: radius, selected: selected, accent: accent))
    }
}

/// Spring scale on press.
struct CDPressStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.75), value: configuration.isPressed)
    }
}

// MARK: - Icon tile

struct CDIconTile: View {
    let raw: String
    let accent: Color
    var side: CGFloat = 40

    var body: some View {
        CountdownIconView(raw: raw, accent: accent, size: side * 0.46)
            .frame(width: side, height: side)
            .background(
                RoundedRectangle(cornerRadius: side * 0.3, style: .continuous)
                    .fill(accent.opacity(0.12))
            )
    }
}

// MARK: - Section header

struct CDSectionHeader: View {
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title.uppercased())
                .font(CDStyle.eyebrow)
                .tracking(1.4)
                .foregroundColor(CDStyle.textTertiary)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(CDStyle.textTertiary)
            }
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - Live digits (hero)

/// D · H · M · S in four equal tiles, updated every second. Only this view ticks, not the whole screen.
struct CDLiveDigits: View {
    let event: CountdownEvent
    var size: CGFloat = 34

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let c = event.components(now: context.date)
            HStack(spacing: 8) {
                unit("\(c.days)", "days", value: c.days)
                unit(String(format: "%02d", c.hours), "hrs", value: c.hours)
                unit(String(format: "%02d", c.minutes), "min", value: c.minutes)
                unit(String(format: "%02d", c.seconds), "sec", value: c.seconds)
            }
        }
    }

    private func unit(_ text: String, _ label: String, value: Int) -> some View {
        VStack(spacing: 4) {
            Text(text)
                .font(CDStyle.numerals(size))
                .foregroundColor(CDStyle.textPrimary)
                .contentTransition(.numericText(countsDown: true))
                .animation(.smooth(duration: 0.35), value: value)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .tracking(1.2)
                .foregroundColor(CDStyle.textTertiary)
        }
        .frame(maxWidth: .infinity)          // four equal columns
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(CDStyle.surfaceRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(CDStyle.hairline, lineWidth: 1)
        )
    }
}

// MARK: - Countdown pill (rows)

/// Compact remaining time: "3 mo", "12 d", or a live "04:12:33" inside the last day.
struct CDCountdownPill: View {
    let event: CountdownEvent
    let accent: Color

    var body: some View {
        let lastDay = !event.isPast && event.targetDate.timeIntervalSinceNow < 86_400
        TimelineView(.periodic(from: .now, by: lastDay ? 1 : 60)) { context in
            let text = Self.label(for: event, now: context.date)
            Text(text)
                .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundColor(event.isPast ? CDStyle.done : CDStyle.textPrimary)
                .contentTransition(.numericText(countsDown: true))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Capsule().fill(event.isPast ? CDStyle.done.opacity(0.12) : accent.opacity(0.14)))
        }
    }

    static func label(for event: CountdownEvent, now: Date) -> String {
        let s = Int(event.targetDate.timeIntervalSince(now))
        if s <= 0 { return "Done" }
        if s < 86_400 {
            return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        }
        let days = s / 86_400
        if days < 60 { return "\(days) d" }
        if days < 730 { return "\(days / 30) mo" }
        return "\(days / 365) yr"
    }
}

// MARK: - Progress line

struct CDProgressLine: View {
    let fraction: Double
    let accent: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(CDStyle.hairline)
                Capsule().fill(accent)
                    .frame(width: max(3, geo.size.width * fraction))
            }
        }
        .frame(height: 3)
    }
}

// MARK: - Segmented control

struct CDSegmented<T: Hashable>: View {
    @Binding var selection: T
    let options: [(value: T, title: String, count: Int?)]
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.value) { opt in
                let on = opt.value == selection
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { selection = opt.value }
                } label: {
                    HStack(spacing: 6) {
                        Text(opt.title)
                            .font(.system(size: 13, weight: .semibold))
                        if let n = opt.count {
                            Text("\(n)")
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundColor(on ? CDStyle.textSecondary : CDStyle.textTertiary)
                        }
                    }
                    .foregroundColor(on ? CDStyle.textPrimary : CDStyle.textSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background {
                        if on {
                            Capsule().fill(CDStyle.surfaceRaised)
                                .overlay(Capsule().strokeBorder(CDStyle.hairline, lineWidth: 1))
                                .matchedGeometryEffect(id: "pill", in: pill)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Capsule().fill(CDStyle.surface))
        .overlay(Capsule().strokeBorder(CDStyle.hairline, lineWidth: 1))
    }
}

// MARK: - Form pieces (editor)

struct CDFormSection<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CDSectionHeader(title: title)
            VStack(spacing: 0) { content }
                .cdCard(radius: CDStyle.rowRadius)
            if let footer {
                Text(footer)
                    .font(.system(size: 12))
                    .foregroundColor(CDStyle.textTertiary)
                    .padding(.horizontal, 4)
            }
        }
    }
}

struct CDFormDivider: View {
    var body: some View {
        Rectangle().fill(CDStyle.hairline).frame(height: 1).padding(.leading, 16)
    }
}

/// Flat colour dots; the selected one gets a thin outline ring (no glow).
struct CDColorSwatches: View {
    @Binding var selection: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(CDStyle.palette, id: \.hex) { item in
                    let on = selection == item.hex
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { selection = item.hex }
                    } label: {
                        VStack(spacing: 6) {
                            Circle()
                                .fill(cdAccentColor(item.hex))
                                .frame(width: 28, height: 28)
                                .padding(4)
                                .overlay(Circle().strokeBorder(on ? CDStyle.textPrimary : .clear, lineWidth: 1.5))
                            Text(item.name)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(on ? CDStyle.textPrimary : CDStyle.textTertiary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.name)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }
}

struct CDPrimaryButton: View {
    let title: String
    var enabled = true
    var accent: Color = CDStyle.accent
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(enabled ? .black : CDStyle.textTertiary)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(enabled ? Color.white : CDStyle.surfaceRaised)
                )
        }
        .buttonStyle(CDPressStyle())
        .disabled(!enabled)
    }
}

/// Small circular toolbar button (back, add, more).
struct CDCircleButton: View {
    let symbol: String
    var tint: Color = CDStyle.textPrimary

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(tint)
            .frame(width: 38, height: 38)
            .background(Circle().fill(CDStyle.surface))
            .overlay(Circle().strokeBorder(CDStyle.hairline, lineWidth: 1))
            .contentShape(Circle())
    }
}
