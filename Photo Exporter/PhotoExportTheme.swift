//
//  PhotoExportTheme.swift
//  Grim
//
//  Photo Export: the visual language shared by Export, History and the
//  album picker. Midnight-navy palette with azure, violet, teal and
//  amber accents, frosted glass cards with a light rim, glowing gradient
//  accents, and a few reusable controls (pill selector, option tile,
//  glow button, progress ring).
//

import SwiftUI

// MARK: - Palette

/// Color theme: deep midnight-navy background, blue-tinted cards, and a
/// cool accent family (azure, violet, teal) with warm amber as the
/// contrast color. Deliberately no pink, magenta or rose anywhere.
/// The screens force dark mode, so every value is tuned for a dark
/// background: body text stays at 7:1 or better, secondary text at 4.5:1+,
/// and fills are bright enough to carry dark `onAccent` text.
enum PhotoExportTheme {
    // Surfaces, darkest to lightest.
    static let background = Color(red: 0.027, green: 0.043, blue: 0.094)    // #070B18
    static let ink = Color(red: 0.043, green: 0.067, blue: 0.141)           // #0B1124
    static let surface = Color(red: 0.067, green: 0.098, blue: 0.200)       // #111933
    static let surfaceRaised = Color(red: 0.094, green: 0.137, blue: 0.259) // #182342

    // Accents.
    static let azure = Color(red: 0.302, green: 0.639, blue: 1.000)   // #4DA3FF
    static let violet = Color(red: 0.608, green: 0.529, blue: 1.000)  // #9B87FF
    static let teal = Color(red: 0.184, green: 0.839, blue: 0.769)    // #2FD6C4
    static let amber = Color(red: 1.000, green: 0.761, blue: 0.278)   // #FFC247
    /// The main accent (selection, checkmarks, primary icons).
    static let accent = azure
    /// Text or icons drawn on top of an accent fill.
    static let onAccent = Color(red: 0.035, green: 0.055, blue: 0.125)  // #090E20

    // Status.
    static let success = Color(red: 0.239, green: 0.863, blue: 0.518) // #3DDC84
    static let warning = Color(red: 1.000, green: 0.624, blue: 0.263) // #FF9F43
    static let danger = Color(red: 1.000, green: 0.353, blue: 0.306)  // #FF5A4E

    // Text and lines, cool-tinted to sit on the navy surfaces.
    static let primaryText = Color(red: 0.957, green: 0.965, blue: 1.000)   // #F4F6FF
    static let secondaryText = Color(red: 0.722, green: 0.769, blue: 0.894) // #B8C4E4
    static let tertiaryText = Color(red: 0.533, green: 0.592, blue: 0.749)  // #8897BF
    static let separator = Color(red: 0.533, green: 0.592, blue: 0.749).opacity(0.22)
    /// Hairline rims and empty tracks.
    static let rim = Color(red: 0.62, green: 0.70, blue: 1.0)
    static let card = surface

    static let cornerRadius: CGFloat = 24

    /// Primary actions and highlights: azure into violet.
    static let brandGradient = LinearGradient(
        colors: [azure, violet],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// Progress ring: teal, azure, violet, back to teal so the seam is hidden.
    static let ringGradient = AngularGradient(
        colors: [teal, azure, violet, teal],
        center: .center
    )
}

// MARK: - Background

/// Midnight navy with two soft color glows: azure from the top and violet
/// from the bottom corner. `intensity` brightens them while exporting.
struct GrimBackground: View {
    var intensity: Double = 1

    var body: some View {
        ZStack {
            PhotoExportTheme.background
            RadialGradient(
                colors: [PhotoExportTheme.azure.opacity(0.22 * intensity), .clear],
                center: .top,
                startRadius: 0,
                endRadius: 520
            )
            RadialGradient(
                colors: [PhotoExportTheme.violet.opacity(0.16 * intensity), .clear],
                center: .bottomTrailing,
                startRadius: 0,
                endRadius: 480
            )
            RadialGradient(
                colors: [PhotoExportTheme.teal.opacity(0.08 * intensity), .clear],
                center: .leading,
                startRadius: 0,
                endRadius: 360
            )
        }
        .ignoresSafeArea()
    }
}

// MARK: - Glass card

/// Navy card with a hairline rim that's brighter along the top.
struct GlassCard: ViewModifier {
    var cornerRadius: CGFloat = PhotoExportTheme.cornerRadius
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                shape.fill(PhotoExportTheme.surface)
                if let tint { shape.fill(tint.opacity(0.10)) }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [PhotoExportTheme.rim.opacity(0.22), PhotoExportTheme.rim.opacity(0.06), (tint ?? PhotoExportTheme.rim).opacity(0.18)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            }
            .clipShape(shape)
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = PhotoExportTheme.cornerRadius, tint: Color? = nil) -> some View {
        modifier(GlassCard(cornerRadius: cornerRadius, tint: tint))
    }

    /// Soft colored glow behind a view.
    func glow(_ color: Color, radius: CGFloat = 18, opacity: Double = 0.3) -> some View {
        shadow(color: color.opacity(opacity), radius: radius)
    }
}

/// Legacy container kept so older call sites still compile.
struct ExportCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
    }
}

// MARK: - Section header

struct ExportSectionHeader: View {
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack {
            Text(title.uppercased())
                .font(.caption.weight(.bold))
                .tracking(1.4)
                .foregroundStyle(PhotoExportTheme.tertiaryText)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(PhotoExportTheme.tertiaryText)
            }
        }
        .padding(.horizontal, 6)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Buttons

/// Big gradient call-to-action with a moving sheen.
struct GlowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        configuration.label
            .font(.headline)
            .foregroundStyle(isEnabled ? PhotoExportTheme.onAccent : PhotoExportTheme.secondaryText)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .background {
                if isEnabled {
                    shape.fill(PhotoExportTheme.brandGradient)
                    if !reduceMotion { Sheen().clipShape(shape) }
                } else {
                    shape.fill(PhotoExportTheme.rim.opacity(0.10))
                }
            }
            .overlay { shape.strokeBorder(PhotoExportTheme.rim.opacity(isEnabled ? 0.0 : 0.12), lineWidth: 1) }
            .shadow(color: isEnabled ? PhotoExportTheme.violet.opacity(0.40) : .clear, radius: 18, y: 4)
            .opacity(isEnabled ? 1 : 0.55)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }

    /// A soft highlight that sweeps across every few seconds.
    private struct Sheen: View {
        var body: some View {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let cycle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.2) / 3.2
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, .white.opacity(0.45), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.35)
                        .rotationEffect(.degrees(18))
                        .offset(x: -geo.size.width * 0.5 + geo.size.width * 1.8 * cycle)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// Secondary / destructive glass buttons.
struct ExportActionButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive }
    var kind: Kind = .secondary
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if kind == .primary {
                GlowButtonStyle().makeBody(configuration: configuration)
            } else {
                let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                configuration.label
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(kind == .destructive ? PhotoExportTheme.danger : PhotoExportTheme.primaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background {
                        shape.fill(PhotoExportTheme.surfaceRaised)
                        if kind == .destructive { shape.fill(PhotoExportTheme.danger.opacity(0.12)) }
                    }
                    .overlay { shape.strokeBorder((kind == .destructive ? PhotoExportTheme.danger : PhotoExportTheme.azure).opacity(0.30), lineWidth: 1) }
                    .clipShape(shape)
                    .opacity(isEnabled ? 1 : 0.45)
                    .scaleEffect(configuration.isPressed ? 0.97 : 1)
                    .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
            }
        }
    }
}

// MARK: - Pill selector

/// Capsule segmented control with a sliding gradient highlight.
struct PillSelector<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var icon: ((Option) -> String?)? = nil

    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { selection = option }
                } label: {
                    HStack(spacing: 6) {
                        if let name = icon?(option) { Image(systemName: name) }
                        Text(title(option)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSelected ? PhotoExportTheme.onAccent : PhotoExportTheme.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(PhotoExportTheme.brandGradient)
                                .matchedGeometryEffect(id: "pill", in: namespace)
                                .shadow(color: PhotoExportTheme.azure.opacity(0.35), radius: 8)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Capsule().fill(PhotoExportTheme.surface))
        .overlay(Capsule().strokeBorder(PhotoExportTheme.rim.opacity(0.14), lineWidth: 1))
    }
}

// MARK: - Option tile

/// Square-ish toggle tile used in the options grid.
struct OptionTile: View {
    let icon: String
    let title: String
    let detail: String
    @Binding var isOn: Bool
    var tint: Color = PhotoExportTheme.accent

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { isOn.toggle() }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(isOn ? PhotoExportTheme.onAccent : PhotoExportTheme.secondaryText)
                        .frame(width: 36, height: 36)
                        .background(
                            Circle().fill(isOn ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(PhotoExportTheme.rim.opacity(0.10)))
                        )
                        .glow(isOn ? tint : .clear, radius: 8, opacity: 0.25)
                        .symbolEffect(.bounce, value: isOn)
                    Spacer()
                    Capsule()
                        .fill(isOn ? tint : PhotoExportTheme.rim.opacity(0.16))
                        .frame(width: 30, height: 18)
                        .overlay(alignment: isOn ? .trailing : .leading) {
                            Circle().fill(isOn ? PhotoExportTheme.onAccent : PhotoExportTheme.secondaryText).padding(2)
                        }
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PhotoExportTheme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(PhotoExportTheme.secondaryText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 148, alignment: .topLeading)
            .glassCard(cornerRadius: 20, tint: isOn ? tint : nil)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

// MARK: - Progress ring

/// Thick gradient ring with a glowing leading cap.
struct GradientRing: View {
    var progress: Double
    var lineWidth: CGFloat = 14

    var body: some View {
        ZStack {
            Circle()
                .stroke(PhotoExportTheme.rim.opacity(0.10), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(progress, 0.001))
                .stroke(PhotoExportTheme.ringGradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: PhotoExportTheme.azure.opacity(0.45), radius: 8)
        }
        .animation(.easeOut(duration: 0.4), value: progress)
    }
}

// MARK: - Badge

struct GlowBadge: View {
    let text: String
    var systemImage: String? = nil
    var color: Color

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.bold))
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(color.opacity(0.16)))
        .overlay(Capsule().strokeBorder(color.opacity(0.35), lineWidth: 1))
    }
}

// MARK: - Helpers

extension Int64 {
    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}
