//
//  TVNextUpViews.swift
//  Grim
//
//  Premium "Up Next" hero card (show detail) and the compact card shared by the
//  "Continue Watching" rows of the Movies and TV libraries. Add this file to the Xcode target.
//

import SwiftUI

// MARK: - TVNextUp presentation helpers

extension TVNextUp {
    /// Small label above the episode title.
    var eyebrow: String {
        switch kind {
        case .resume:  return "CONTINUE WATCHING"
        case .next:    return "UP NEXT"
        case .start:   return "START WATCHING"
        case .rewatch: return "WATCH AGAIN"
        }
    }

    /// Icon shown next to the eyebrow.
    var symbol: String {
        switch kind {
        case .resume:  return "play.circle.fill"
        case .next:    return "forward.end.fill"
        case .start:   return "sparkles"
        case .rewatch: return "arrow.counterclockwise"
        }
    }

    /// Icon inside the round play button.
    var actionSymbol: String { kind == .rewatch ? "arrow.counterclockwise" : "play.fill" }
}

// MARK: - Premium hero card

struct TVNextUpHero: View {
    let up: TVNextUp
    /// Real episode title from TMDB, if loaded.
    let episodeTitle: String?
    /// Episode still from TMDB, if loaded.
    let stillURL: String?
    let action: () -> Void

    private var ep: TVEpisode { up.episode }
    private var hasProgress: Bool { up.progress > 0 }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                thumbnail

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Image(systemName: up.symbol)
                            .font(.system(size: 10, weight: .bold))
                        Text(up.eyebrow)
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .tracking(1.4)
                    }
                    .foregroundColor(MediaStyle.soft)

                    Text(episodeTitle ?? ep.code)
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    Text(hasProgress
                         ? "\(ep.code) · \(Int(up.progress * 100))% watched"
                         : ep.code)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.6))

                    if hasProgress {
                        MediaProgressBar(value: up.progress, height: 3)
                            .padding(.top, 2)
                    }
                }

                Spacer(minLength: 0)

                playOrb
            }
            .padding(10)
            .background(glass)
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.05)],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(MediaPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(up.buttonTitle), \(ep.code)")
        .accessibilityAddTraits(.isButton)
    }

    // MARK: Pieces

    private var thumbnail: some View {
        EpisodeThumbnail(urlString: stillURL, number: ep.episode)
    }

    /// White round button; shows a progress ring when resuming.
    private var playOrb: some View {
        ZStack {
            Circle().fill(Color.white)
            if hasProgress {
                Circle()
                    .stroke(MediaStyle.accent.opacity(0.18), lineWidth: 3)
                    .padding(3)
                Circle()
                    .trim(from: 0, to: CGFloat(up.progress))
                    .stroke(MediaStyle.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(3)
            }
            Image(systemName: up.actionSymbol)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(MediaStyle.accent)
        }
        .frame(width: 46, height: 46)
        .shadow(color: MediaStyle.accent.opacity(0.5), radius: 10, y: 4)
    }

    private var glass: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(colors: [MediaStyle.accent.opacity(0.45),
                                              MediaStyle.accent.opacity(0.12)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }
}

// MARK: - Compact "Continue Watching" card (Movies + TV)

/// Shared compact card for the Continue Watching rows. Uses PosterFill so the
/// placeholder follows the app's accent theme.
struct MediaContinueCompactCard: View {
    let posterURL: String?
    let title: String
    /// Small pill, e.g. "Resume" / "Up Next".
    let chip: String
    /// Secondary line, e.g. "S01 · E03" or "42% watched".
    let subtitle: String
    /// 0 = no bar, otherwise 0...1.
    let progress: Float
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                PosterFill(urlString: posterURL, symbol: symbol)
                    .frame(width: 46, height: 68)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(MediaStyle.stroke, lineWidth: 0.5))

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(chip.uppercased())
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .tracking(0.8)
                            .foregroundColor(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(MediaStyle.accent.opacity(0.85)))
                        Text(subtitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))
                            .lineLimit(1)
                    }

                    if progress > 0 {
                        MediaProgressBar(value: progress, height: 3)
                    }
                }

                Spacer(minLength: 0)

                Image(systemName: "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(MediaStyle.accent)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white))
            }
            .padding(8)
            .frame(width: 274)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(MediaStyle.card))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(MediaStyle.stroke, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(MediaPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(chip), \(subtitle)")
        .accessibilityAddTraits(.isButton)
    }
}
