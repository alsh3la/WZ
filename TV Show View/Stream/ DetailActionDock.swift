//
//  DetailActionDock.swift
//  Grim
//
//  Your original dock design, polished, now laid out UNDER the poster at full width.
//
//  • ResumeHeroButton – the dark Play / Resume card with the accent ring around the play icon.
//                       The Restart button now lives inside the card (trailing), since it belongs to Resume.
//  • Chip row         – Favorite · Customize · Cast · IMDb as four equal tiles (icon over label), one clean row.
//  • FavoritePill     – heart that pops and bursts when you add a title. `.inline` (icon + label in a capsule)
//                       is still the default, so the title page's loading fallback works unchanged.
//  • Fold button      – "Less / More" under the chips, remembered between titles.
//
//  The public inputs of DetailActionDock are unchanged.
//

import SwiftUI
import UIKit

// MARK: - Metrics

private enum DockMetrics {
    static let inlineHeight: CGFloat = 42
    static let stackedHeight: CGFloat = 58
    static let gap: CGFloat = 10
    static let cardRadius: CGFloat = 20
    static let chipRadiusCap: CGFloat = 18
}

/// How a chip lays out its icon and title.
enum DockChipLayout {
    /// Icon and title side by side, capsule shaped.
    case inline
    /// Icon above title, for a row of equal tiles.
    case stacked

    fileprivate var height: CGFloat {
        self == .inline ? DockMetrics.inlineHeight : DockMetrics.stackedHeight
    }
}

/// Springy press: shrinks slightly and dims while held.
struct DockPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.65), value: configuration.isPressed)
    }
}

/// The one chip look: continuous corners, no outline. Idle chips have no background; `active` tints with the accent.
/// `filled` brings back the card fill. The whole chip area stays tappable either way.
private struct ChipSurface: ViewModifier {
    var active = false
    var filled = false
    var height: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: min(height / 2, DockMetrics.chipRadiusCap), style: .continuous)
        content
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(shape.fill(active ? BS.link.opacity(0.14) : (filled ? BS.cardFill : Color.clear)))
            .clipShape(shape)
            .contentShape(shape)
    }
}

private extension View {
    func chipSurface(active: Bool = false, filled: Bool = false, layout: DockChipLayout) -> some View {
        modifier(ChipSurface(active: active, filled: filled, height: layout.height))
    }
}

/// Icon + short title used by the plain chips.
private struct DockChipLabel: View {
    let symbol: String
    let title: String
    var layout: DockChipLayout = .inline

    var body: some View {
        Group {
            switch layout {
            case .inline:
                HStack(spacing: 6) {
                    icon(size: 13)
                    label(size: 13)
                }
                .padding(.horizontal, 10)
            case .stacked:
                VStack(spacing: 5) {
                    icon(size: 17)
                    label(size: 11)
                }
                .padding(.horizontal, 4)
            }
        }
        .chipSurface(layout: layout)
    }

    private func icon(size: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .bold))
            .foregroundColor(BS.link)
    }

    private func label(size: CGFloat) -> some View {
        Text(title)
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .foregroundColor(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

// MARK: - Resume / Play

struct ResumeHeroButton: View {
    let resuming: Bool
    let headline: String
    /// Episode title. Always its own line: it can be Arabic, and mixing it with Latin text scrambles the order.
    let subline: String?
    /// "91 min left", also on its own line.
    var timeLeft: String? = nil
    /// 0...1, shown as the ring around the play icon while resuming.
    let ratio: Double
    /// When set (only while resuming), a round restart button sits at the trailing edge of the card.
    var onRestart: (() -> Void)? = nil
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DockMetrics.cardRadius, style: .continuous)
        HStack(spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                action()
            } label: {
                HStack(spacing: 14) {
                    orb
                    texts
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(DockPressStyle())
            .accessibilityLabel(resuming ? "Resume. \(headline)" : "Play. \(headline)")

            if let onRestart {
                RestartButton(action: onRestart)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, onRestart == nil ? 14 : 12)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.45))
        .background(BS.cardFill)
        .clipShape(shape)
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(resuming ? "RESUME" : "PLAY")
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .tracking(1.8)
                .foregroundColor(BS.link)
            Text(headline)
                .font(.system(size: 20, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let subline, !subline.isEmpty {
                Text(subline)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(BS.secondary)
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let timeLeft {
                Text(timeLeft)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(BS.tertiary)
                    .lineLimit(1)
            }
        }
    }

    private var orb: some View {
        ZStack {
            Circle().fill(BS.link.opacity(0.12))
            Circle().stroke(BS.link.opacity(resuming ? 0.25 : 0.55), lineWidth: 3)
            if resuming {
                Circle()
                    .trim(from: 0, to: max(min(ratio, 1), 0.03))
                    .stroke(BS.link, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.6), value: ratio)
            }
            Image(systemName: "play.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(BS.link)
                .offset(x: 1)
        }
        .frame(width: 50, height: 50)
    }
}

// MARK: - Favorite

struct FavoritePill: View {
    let isOn: Bool
    var layout: DockChipLayout = .inline
    let action: () -> Void

    @State private var burst: CGFloat = 0
    @State private var pop = false

    var body: some View {
        Button(action: tapped) {
            Group {
                switch layout {
                case .inline:
                    HStack(spacing: 6) {
                        heart
                        title(size: 13)
                    }
                    .padding(.horizontal, 10)
                case .stacked:
                    VStack(spacing: 5) {
                        heart
                        title(size: 11)
                    }
                    .padding(.horizontal, 4)
                }
            }
            .chipSurface(active: isOn, layout: layout)
        }
        .buttonStyle(DockPressStyle())
        .animation(.easeInOut(duration: 0.25), value: isOn)
        .accessibilityLabel(isOn ? "Remove from favorites" : "Add to favorites")
    }

    private func title(size: CGFloat) -> some View {
        Text(isOn ? "Saved" : "Favorite")
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .foregroundColor(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private var heart: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { i in
                let angle = Double(i) / 8 * 2 * .pi
                Circle()
                    .fill(BS.link)
                    .frame(width: 4, height: 4)
                    .offset(x: CGFloat(cos(angle)) * 20 * burst, y: CGFloat(sin(angle)) * 20 * burst)
                    .opacity(burst == 0 ? 0 : Double(1 - burst))
                    .scaleEffect(1 - burst * 0.5)
            }
            Image(systemName: isOn ? "heart.fill" : "heart")
                .font(.system(size: layout == .stacked ? 17 : 14, weight: .bold))
                .foregroundColor(isOn ? BS.link : BS.secondary)
                .scaleEffect(pop ? 1.4 : 1)
        }
        .frame(width: 20, height: 20)
    }

    private func tapped() {
        let adding = !isOn
        if adding {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            burst = 0
            withAnimation(.spring(response: 0.22, dampingFraction: 0.45)) { pop = true }
            withAnimation(.easeOut(duration: 0.55)) { burst = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { pop = false }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { burst = 0 }
        } else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        action()
    }
}

// MARK: - Restart

/// Round button, spins when tapped. Sits inside the Resume card.
struct RestartButton: View {
    let action: () -> Void
    @State private var turns = 0.0

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeInOut(duration: 0.5)) { turns -= 1 }
            action()
        } label: {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(BS.link)
                .rotationEffect(.degrees(turns * 360))
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.white.opacity(0.06)))
        }
        .buttonStyle(DockPressStyle())
        .accessibilityLabel("Start from the beginning")
    }
}

// MARK: - Customizer, Cast, IMDb

struct CustomizerButton: View {
    var layout: DockChipLayout = .inline
    let action: () -> Void

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            DockChipLabel(symbol: "slider.horizontal.3", title: "Customize", layout: layout)
        }
        .buttonStyle(DockPressStyle())
        .accessibilityLabel("Customizer")
    }
}

struct CastCrewButton: View {
    var layout: DockChipLayout = .inline
    let action: () -> Void

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            DockChipLabel(symbol: "person.2.fill", title: "Cast", layout: layout)
        }
        .buttonStyle(DockPressStyle())
        .accessibilityLabel("Cast and crew")
    }
}

struct IMDbButton: View {
    var layout: DockChipLayout = .inline
    let action: () -> Void

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            DockChipLabel(symbol: "arrow.up.right.square", title: "IMDb", layout: layout)
        }
        .buttonStyle(DockPressStyle())
        .accessibilityLabel("Open in IMDb")
    }
}

// MARK: - Dock

/// Full-width column that sits under the poster: Play card, a row of four tiles, and a fold toggle.
struct DetailActionDock: View {
    let resuming: Bool
    let headline: String
    let subline: String?
    var timeLeft: String? = nil
    let ratio: Double
    let isFavorite: Bool
    let onPlay: () -> Void
    let onRestart: () -> Void
    let onToggleFavorite: () -> Void
    /// Cast & Crew sheet (series: TVMaze, movies: TMDB).
    let showCast: Bool
    let onCustomize: () -> Void
    let onCast: () -> Void
    /// nil hides the IMDb button (no IMDb id known).
    let onIMDb: (() -> Void)?

    /// Remembered between titles: the chips can be folded away under the Play card.
    @AppStorage("qrmzi.dock.expanded") private var expanded = true

    var body: some View {
        VStack(spacing: DockMetrics.gap) {
            ResumeHeroButton(resuming: resuming, headline: headline, subline: subline,
                             timeLeft: timeLeft, ratio: ratio,
                             onRestart: resuming ? onRestart : nil,
                             action: onPlay)

            if expanded {
                HStack(spacing: DockMetrics.gap) {
                    FavoritePill(isOn: isFavorite, layout: .stacked, action: onToggleFavorite)
                    CustomizerButton(layout: .stacked, action: onCustomize)
                    if showCast { CastCrewButton(layout: .stacked, action: onCast) }
                    if let onIMDb { IMDbButton(layout: .stacked, action: onIMDb) }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            foldButton
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.82), value: expanded)
        .animation(.easeInOut(duration: 0.2), value: resuming)
    }

    /// Folds / unfolds the chips. While folded, a heart reminds you the title is saved.
    private var foldButton: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            expanded.toggle()
        } label: {
            HStack(spacing: 6) {
                if !expanded && isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(BS.link)
                        .transition(.opacity)
                }
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .heavy))
                    .rotationEffect(.degrees(expanded ? 0 : 180))
                Text(expanded ? "Less" : "More")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
            }
            .foregroundColor(BS.tertiary)
            .frame(maxWidth: .infinity)
            .frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "Hide extra actions" : "Show extra actions")
    }
}
