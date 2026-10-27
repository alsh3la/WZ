//
//  DetailActionDock.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  DetailActionDock.swift
//  Standalone, interactive action area for the title page. Deliberately NOT tied to
//  AccentTheme / BS: it has its own black + cyan palette and knows nothing about the hub.
//
//  • ResumeHeroButton – black card with a cyan glow, progress ring around the play orb,
//                       animated light sweep (resuming) or pulse (fresh play).
//  • FavoritePill     – heart that pops and bursts particles when you add a title.
//  • RestartButton    – small round button that spins when tapped (only while resuming).
//  • CustomizerButton – opens the Customizer sheet (next to the favorite pill; also holds Backdrop).
//  • CastCrewButton   – opens the TVMaze cast & crew sheet (under Customizer).
//  • IMDbButton       – opens the title's IMDb page (next to Cast & Crew).
//  • DetailActionDock – all of them laid out together.
//

import SwiftUI
import UIKit

// MARK: - Palette

private enum Noir {
    static let cyan = Color(red: 0.25, green: 0.70, blue: 0.78)
    static let deepCyan = Color(red: 0.12, green: 0.46, blue: 0.56)
    static let ink = Color(red: 0.015, green: 0.02, blue: 0.025)
    static let teal = Color(red: 0.035, green: 0.12, blue: 0.15)

    /// Cyan accents: ring, heart, outlines.
    static var accent: LinearGradient {
        LinearGradient(colors: [cyan, deepCyan], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// The hero card: black fading into a deep teal corner.
    static var card: LinearGradient {
        LinearGradient(colors: [ink, ink, teal], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Shared width of the compact side buttons (Customizer, IMDb) so they line up and match.
private enum DockMetrics {
    static let sideWidth: CGFloat = 148
}

/// Springy press: shrinks slightly and dims while held.
struct DockPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - Resume / Play

struct ResumeHeroButton: View {
    let resuming: Bool
    let headline: String
    let subline: String?
    /// 0...1, shown as the ring around the play icon while resuming.
    let ratio: Double
    let action: () -> Void

    @State private var sweep = false
    @State private var pulse = false

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            action()
        } label: {
            HStack(spacing: 14) {
                orb
                VStack(alignment: .leading, spacing: 3) {
                    Text(resuming ? "RESUME" : "PLAY")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .tracking(2.4)
                        .foregroundColor(Noir.cyan)
                    Text(headline)
                        .font(.system(size: 22, weight: .heavy, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let subline, !subline.isEmpty {
                        Text(subline)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.7))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.right")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.black)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Noir.cyan))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .stroke(Noir.cyan.opacity(0.28), lineWidth: 1)
            )
            .shadow(color: Noir.cyan.opacity(0.12), radius: 16, y: 8)
        }
        .buttonStyle(DockPressStyle())
        .onAppear {
            withAnimation(.linear(duration: 5).repeatForever(autoreverses: false)) { sweep = true }
            withAnimation(.easeOut(duration: 2.6).repeatForever(autoreverses: false)) { pulse = true }
        }
    }

    private var orb: some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.55))
            if resuming {
                Circle().stroke(Noir.cyan.opacity(0.22), lineWidth: 4)
                Circle()
                    .trim(from: 0, to: max(min(ratio, 1), 0.02))
                    .stroke(Noir.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: Noir.cyan.opacity(0.3), radius: 3)
                    .animation(.easeOut(duration: 0.6), value: ratio)
            } else {
                Circle()
                    .stroke(Noir.cyan.opacity(0.6), lineWidth: 2)
                    .scaleEffect(pulse ? 1.35 : 1)
                    .opacity(pulse ? 0 : 0.5)
                Circle().stroke(Noir.cyan.opacity(0.25), lineWidth: 2)
            }
            Image(systemName: "play.fill")
                .font(.system(size: 19, weight: .bold))
                .foregroundColor(Noir.cyan)
                .offset(x: 1.5)
        }
        .frame(width: 56, height: 56)
    }

    private var cardBackground: some View {
        ZStack {
            Noir.card
            // Faint gloss on the top half.
            LinearGradient(colors: [Color.white.opacity(0.05), .clear], startPoint: .top, endPoint: .center)
            // Cyan light sweep (subtle).
            LinearGradient(colors: [.clear, Noir.cyan.opacity(0.07), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: 120)
                .rotationEffect(.degrees(18))
                .offset(x: sweep ? 420 : -420)
        }
    }
}

// MARK: - Favorite

struct FavoritePill: View {
    let isOn: Bool
    let action: () -> Void

    @State private var burst: CGFloat = 0
    @State private var pop = false

    var body: some View {
        Button(action: tapped) {
            HStack(spacing: 10) {
                heart
                Text(isOn ? "In Favorites" : "Add To Favorite")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .contentTransition(.opacity)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .background(background)
            .overlay(Capsule().stroke(isOn ? AnyShapeStyle(Noir.accent) : AnyShapeStyle(Color.white.opacity(0.14)),
                                      lineWidth: isOn ? 1.5 : 1))
            .clipShape(Capsule())
        }
        .buttonStyle(DockPressStyle())
        .animation(.easeInOut(duration: 0.25), value: isOn)
        .accessibilityLabel(isOn ? "Remove from favorites" : "Add to favorites")
    }

    private var background: some View {
        ZStack {
            Noir.ink
            Color.white.opacity(0.04)
            if isOn { Noir.cyan.opacity(0.09) }
        }
    }

    private var heart: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { i in
                let angle = Double(i) / 8 * 2 * .pi
                Circle()
                    .fill(i.isMultiple(of: 2) ? Noir.cyan : Color.white)
                    .frame(width: 5, height: 5)
                    .offset(x: CGFloat(cos(angle)) * 24 * burst, y: CGFloat(sin(angle)) * 24 * burst)
                    .opacity(burst == 0 ? 0 : Double(1 - burst))
                    .scaleEffect(1 - burst * 0.5)
            }
            Image(systemName: isOn ? "heart.fill" : "heart")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(isOn ? AnyShapeStyle(Noir.accent) : AnyShapeStyle(Color.white.opacity(0.85)))
                .scaleEffect(pop ? 1.4 : 1)
        }
        .frame(width: 30, height: 30)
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
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(Noir.cyan)
                .rotationEffect(.degrees(turns * 360))
                .frame(width: 54, height: 54)
                .background(Circle().fill(Noir.ink))
                .overlay(Circle().stroke(Noir.cyan.opacity(0.25), lineWidth: 1))
        }
        .buttonStyle(DockPressStyle())
        .accessibilityLabel("Start from the beginning")
    }
}

// MARK: - Customizer

/// Opens the Customizer sheet (thumbnails, season layout). Sits next to the favorite pill.
struct CustomizerButton: View {
    let action: () -> Void

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Noir.accent)
                Text("Customizer")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .frame(width: DockMetrics.sideWidth, height: 54)
            .background(Noir.ink)
            .overlay(Capsule().stroke(Noir.cyan.opacity(0.28), lineWidth: 1))
            .clipShape(Capsule())
        }
        .buttonStyle(DockPressStyle())
        .accessibilityLabel("Customizer")
    }
}

// MARK: - Cast & Crew

/// Opens the TVMaze cast & crew sheet. Sits under the Customizer row.
struct CastCrewButton: View {
    let action: () -> Void

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "person.2.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Noir.accent)
                Text("Cast & Crew")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .background(Noir.ink)
            .overlay(Capsule().stroke(Noir.cyan.opacity(0.28), lineWidth: 1))
            .clipShape(Capsule())
        }
        .buttonStyle(DockPressStyle())
        .accessibilityLabel("Cast and crew")
    }
}

// MARK: - IMDb

/// Opens the title's general IMDb page (movie or TV show). Sits next to Cast & Crew.
struct IMDbButton: View {
    let action: () -> Void

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Noir.accent)
                Text("IMDb")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .frame(width: DockMetrics.sideWidth, height: 54)
            .background(Noir.ink)
            .overlay(Capsule().stroke(Noir.cyan.opacity(0.28), lineWidth: 1))
            .clipShape(Capsule())
        }
        .buttonStyle(DockPressStyle())
        .accessibilityLabel("Open in IMDb")
    }
}

// MARK: - Dock

struct DetailActionDock: View {
    let resuming: Bool
    let headline: String
    let subline: String?
    let ratio: Double
    let isFavorite: Bool
    let onPlay: () -> Void
    let onRestart: () -> Void
    let onToggleFavorite: () -> Void
    /// Cast & Crew comes from TVMaze (series only).
    let showCast: Bool
    let onCustomize: () -> Void
    let onCast: () -> Void
    /// nil hides the IMDb button (no IMDb id known).
    let onIMDb: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            ResumeHeroButton(resuming: resuming, headline: headline, subline: subline, ratio: ratio, action: onPlay)
            HStack(spacing: 10) {
                FavoritePill(isOn: isFavorite, action: onToggleFavorite)
                CustomizerButton(action: onCustomize)
            }
            HStack(spacing: 10) {
                if showCast { CastCrewButton(action: onCast) }
                if !showCast { Spacer(minLength: 0) }
                if let onIMDb { IMDbButton(action: onIMDb) }
                if resuming { RestartButton(action: onRestart).transition(.scale.combined(with: .opacity)) }
            }
        }
    }
}
