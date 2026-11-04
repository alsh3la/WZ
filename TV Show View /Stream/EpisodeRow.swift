//
//  EpisodeRow.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  EpisodeRow.swift
//  Episode line: wide still with state (watched / progress / airs in N days), number + title,
//  Resume / Up Next tag, release date, rating, runtime and overview.
//

import SwiftUI

struct EpisodeRow: View {
    @Environment(StreamingHub.self) private var hub
    /// Episode stills come from TMDB (when a key is saved); the add-on's thumbnail is the fallback.
    @ObservedObject private var tmdb = TMDBStore.shared
    /// Release date, rating and runtime come from TVMaze (when it is switched on and the show matches).
    @ObservedObject private var tvmaze = TVMazeStore.shared
    let episode: Episode
    /// Select mode: shows a checkbox; the caller's action toggles the selection instead of playing.
    var selectionMode = false
    var isSelected = false
    /// Used only to find the show on TMDB when the add-on's id isn't an IMDb id.
    var showTitle = ""
    /// Last resort for rows that have no still anywhere yet (added upcoming episodes): the title's backdrop.
    var fallbackImage: URL? = nil
    /// "RESUME" / "UP NEXT": the episode the Play button would start.
    var badge: String? = nil
    /// Add-on of the title; scopes watch progress per add-on.
    var addonID = ""
    let onPlay: () -> Void

    var body: some View {
        let _ = hub.progressVersion   // re-read progress after the player closes
        let entry = hub.engine.progress.entry(for: ProgressStore.key(addonID, episode.id))
        let ratio = entry.map { $0.duration > 0 ? min($0.position / $0.duration, 1) : 0 } ?? 0
        let watched = entry?.watched ?? false
        let highlighted = badge != nil && !watched && !selectionMode

        Button(action: onPlay) {
            HStack(spacing: 12) {
                if selectionMode {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundColor(isSelected ? BS.link : BS.tertiary)
                        .transition(.scale.combined(with: .opacity))
                }
                thumbnail(ratio: watched ? 0 : ratio, watched: watched)
                VStack(alignment: .leading, spacing: 4) {
                    (Text("E\(episode.number)  ").foregroundColor(BS.link)
                        + Text(displayTitle).foregroundColor(watched ? BS.secondary : .white))
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    metaLine(watched: watched)
                    if episode.isFiller {
                        Text(episode.isUpcoming ? "Not aired yet"
                             : episode.canTryPlay ? "Added from metadata · tries IMDb id" : "Added from metadata · no add-on source")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.orange.opacity(0.85))
                            .lineLimit(1)
                    }
                    if let overview = displayOverview {
                        Text(overview)
                            .font(.system(size: 12))
                            .foregroundColor(BS.tertiary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(isSelected ? Color.white.opacity(0.06) : (highlighted ? BS.link.opacity(0.08) : Color.clear))
        }
        .buttonStyle(BSRowButtonStyle())
        .opacity(episode.isUpcoming ? 0.85 : (episode.isFiller && !episode.canTryPlay ? 0.55 : 1))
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

    /// An added (filler) episode has no add-on title: use TMDB's, then TVMaze's, else just "Episode N".
    private var displayTitle: String {
        guard episode.isFiller else { return episode.title }
        let tmdbName = tmdb.episodeName(showKey: episode.mediaID, imdbID: imdbID,
                                        season: episode.season, episode: episode.number)
        let tvmazeName = tvmaze.episode(for: tvQuery, season: episode.season, number: episode.number)?.name
        return [tmdbName, tvmazeName].compactMap { $0 }.first { !$0.isEmpty } ?? episode.title
    }

    /// The add-on's overview; for an added episode, TVMaze's summary.
    private var displayOverview: String? {
        if let o = episode.overview, !o.isEmpty { return o }
        guard episode.isFiller else { return nil }
        return tvmaze.episode(for: tvQuery, season: episode.season, number: episode.number)?.plainSummary
    }

    private var tvQuery: TVMazeQuery { tvmaze.query(showKey: episode.mediaID, title: showTitle) }

    /// TVMaze info for this episode (nil for movies, specials, no match, or TVMaze switched off).
    private var tvmazeInfo: TVMazeEpisode? {
        guard episode.id != episode.mediaID else { return nil }
        return tvmaze.episode(for: tvQuery, season: episode.season, number: episode.number)
    }

    /// Tag, then "24 Jun 2013 · ★ 8.7 · 45m". Unaired episodes show "Airs …" in orange.
    @ViewBuilder private func metaLine(watched: Bool) -> some View {
        let info = tvmazeInfo
        let tag = watched ? nil : badge
        let hasInfo = info.map { $0.releaseText != nil || $0.ratingValue != nil || $0.runtime != nil } ?? false
        if tag != nil || hasInfo {
            HStack(spacing: 8) {
                if let tag {
                    Text(tag)
                        .font(.system(size: 9, weight: .heavy, design: .rounded))
                        .tracking(0.8)
                        .foregroundColor(.black)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(BS.link))
                }
                if let info {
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
                    if let minutes = info.runtime, minutes > 0 {
                        Text("\(minutes)m").foregroundColor(BS.tertiary)
                    }
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
        }
    }

    /// "Today" / "Tomorrow" / "In 5 days" for an episode that has not aired yet.
    private var airsBadge: String? {
        guard let info = tvmazeInfo, !info.hasAired, let air = info.airDate else { return nil }
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: air)).day ?? 0
        switch days {
        case ...0: return "Today"
        case 1: return "Tomorrow"
        default: return "In \(days) days"
        }
    }

    /// TVMaze episode still (nil for movies, specials, no match, or TVMaze switched off).
    private var tvmazeStill: URL? {
        guard let info = tvmazeInfo else { return nil }
        return info.image?.originalURL ?? info.image?.mediumURL
    }

    /// TMDB still first; if TMDB has none (not loaded yet, no match, no still), the TVMaze still;
    /// if that is missing too, whatever the add-on gave (usually the backdrop), then the title's backdrop
    /// (added episodes) until TMDB / TVMaze publish a real still.
    private var thumbURL: URL? {
        tmdb.stillURL(showKey: episode.mediaID, imdbID: imdbID, season: episode.season, episode: episode.number)
            .flatMap { URL(string: $0) } ?? tvmazeStill ?? episode.thumbnail ?? fallbackImage
    }

    private func thumbnail(ratio: Double, watched: Bool) -> some View {
        PosterImage(url: thumbURL, title: episode.title)
            .frame(width: 132, height: 74)
            .overlay { if watched { Color.black.opacity(0.5) } }
            .overlay {
                if watched {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundColor(.green)
                } else if !episode.isUpcoming {
                    Image(systemName: "play.fill").font(.system(size: 14)).foregroundColor(.white.opacity(0.85))
                }
            }
            .overlay(alignment: .topLeading) {
                if let airs = airsBadge {
                    HStack(spacing: 3) {
                        Image(systemName: "clock.fill").font(.system(size: 8))
                        Text(airs).font(.system(size: 9, weight: .bold, design: .rounded))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.65)))
                    .padding(5)
                }
            }
            .overlay(alignment: .bottomLeading) {
                GeometryReader { geo in
                    Rectangle().fill(BS.link).frame(width: geo.size.width * ratio, height: 4)
                }
                .frame(height: 4)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
