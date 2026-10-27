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
    /// Episode stills come from TMDB (when a key is saved); the add-on's thumbnail is the fallback.
    @ObservedObject private var tmdb = TMDBStore.shared
    /// Release date and rating come from TVMaze (when it is switched on and the show matches).
    @ObservedObject private var tvmaze = TVMazeStore.shared
    let episode: Episode
    /// Select mode: shows a checkbox; the caller's action toggles the selection instead of playing.
    var selectionMode = false
    var isSelected = false
    /// Used only to find the show on TMDB when the add-on's id isn't an IMDb id.
    var showTitle = ""
    let onPlay: () -> Void

    var body: some View {
        let _ = hub.progressVersion   // re-read progress after the player closes
        let entry = hub.engine.progress.entry(for: episode.id)
        let ratio = entry.map { $0.duration > 0 ? min($0.position / $0.duration, 1) : 0 } ?? 0
        let watched = entry?.watched ?? false

        Button(action: onPlay) {
            HStack(spacing: 12) {
                if selectionMode {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundColor(isSelected ? BS.link : BS.tertiary)
                        .transition(.scale.combined(with: .opacity))
                }
                thumbnail(ratio: watched ? 0 : ratio)
                VStack(alignment: .leading, spacing: 3) {
                    Text("E\(episode.number) · \(episode.title)")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(watched ? BS.secondary : .white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    tvmazeMeta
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
            .background(isSelected ? Color.white.opacity(0.06) : Color.clear)
        }
        .buttonStyle(BSRowButtonStyle())
        .animation(.easeInOut(duration: 0.18), value: selectionMode)
        .animation(.easeInOut(duration: 0.18), value: isSelected)
        .task(id: "\(tmdb.generation)|\(episode.season)") {
            guard tmdb.hasKey, episode.id != episode.mediaID else { return }   // series episodes only
            await tmdb.loadSeason(showKey: episode.mediaID, title: showTitle,
                                  imdbID: imdbID, season: episode.season)
        }
        .task(id: "\(tvmaze.generation)|\(tvQuery.cacheKey)") {   // cacheKey carries the IMDb ID, so a new pin reloads
            guard tvmaze.isEnabled, episode.id != episode.mediaID else { return }   // series episodes only
            await tvmaze.load(tvQuery)
        }
    }

    private var imdbID: String? { OMDBStore.parseIMDbID(episode.mediaID) }

    private var tvQuery: TVMazeQuery { tvmaze.query(showKey: episode.mediaID, title: showTitle) }

    /// "24 Jun 2013 · ★ 8.7". Unaired episodes show "Airs …" in orange.
    @ViewBuilder private var tvmazeMeta: some View {
        if episode.id != episode.mediaID,
           let info = tvmaze.episode(for: tvQuery, season: episode.season, number: episode.number),
           info.releaseText != nil || info.ratingValue != nil {
            HStack(spacing: 8) {
                if let date = info.releaseText {
                    Text(info.hasAired ? date : "Airs \(date)")
                        .foregroundColor(info.hasAired ? BS.tertiary : .orange)
                }
                if let rating = info.ratingValue {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill").font(.system(size: 9)).foregroundColor(.yellow)
                        Text(String(format: "%.1f", rating)).foregroundColor(BS.secondary)
                    }
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
        }
    }

    /// TVMaze episode still (nil for movies, specials, no match, or TVMaze switched off).
    private var tvmazeStill: URL? {
        guard episode.id != episode.mediaID,
              let info = tvmaze.episode(for: tvQuery, season: episode.season, number: episode.number) else { return nil }
        return info.image?.originalURL ?? info.image?.mediumURL
    }

    /// TMDB still first; if TMDB has none (not loaded yet, no match, no still), the TVMaze still;
    /// if that is missing too, whatever the add-on gave (usually the backdrop).
    private var thumbURL: URL? {
        tmdb.stillURL(showKey: episode.mediaID, imdbID: imdbID, season: episode.season, episode: episode.number)
            .flatMap { URL(string: $0) } ?? tvmazeStill ?? episode.thumbnail
    }

    private func thumbnail(ratio: Double) -> some View {
        PosterImage(url: thumbURL, title: episode.title)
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
