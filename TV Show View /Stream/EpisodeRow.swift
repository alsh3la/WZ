//
//  EpisodeRow.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  EpisodeRow.swift
//  Episode line: thumbnail with progress bar, number, title, overview, watched mark.
//

import SwiftUI

struct EpisodeRow: View {
    @Environment(StreamingHub.self) private var hub
    let episode: Episode
    let onPlay: () -> Void

    var body: some View {
        let _ = hub.progressVersion   // re-read progress after the player closes
        let entry = hub.engine.progress.entry(for: episode.id)
        let ratio = entry.map { $0.duration > 0 ? min($0.position / $0.duration, 1) : 0 } ?? 0
        let watched = entry?.watched ?? false

        Button(action: onPlay) {
            HStack(spacing: 12) {
                thumbnail(ratio: watched ? 0 : ratio)
                VStack(alignment: .leading, spacing: 3) {
                    Text("E\(episode.number) · \(episode.title)")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(watched ? BS.secondary : .white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let overview = episode.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.system(size: 12))
                            .foregroundColor(BS.tertiary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                if watched {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                }
            }
            .padding(10)
        }
        .buttonStyle(BSRowButtonStyle())
    }

    private func thumbnail(ratio: Double) -> some View {
        PosterImage(url: episode.thumbnail, title: episode.title)
            .frame(width: 124, height: 70)
            .overlay { Image(systemName: "play.fill").font(.system(size: 14)).foregroundColor(.white.opacity(0.85)) }
            .overlay(alignment: .bottomLeading) {
                GeometryReader { geo in
                    Rectangle().fill(BS.link).frame(width: geo.size.width * ratio, height: 3)
                }
                .frame(height: 3)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}