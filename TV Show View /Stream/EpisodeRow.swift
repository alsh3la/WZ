//
//  EpisodeRow.swift
//  Grim
//
//  Template D: number-first list. Quiet and text-led, with a small still on the right.
//
//    [ 10 ]  Title                              [ still ]
//            Resume · 91 min left · ★ 8.7
//            ━━━━━━━━━━───────  (progress, only when partly watched)
//
//  • The episode number is the anchor: accent on the Resume / Up Next row, muted elsewhere.
//  • Line 1 is the title alone (Arabic and Latin never share a line, so the order can't scramble).
//  • Line 2 is meta: [Resume | Up next] · time left · date · ★ rating · runtime. The date is dropped while
//    "min left" is showing, so the line never gets long.
//  • The overview shows on the current row only. Set `overviewOnEveryRow` to show it everywhere.
//  • The current row gets a soft accent wash. Watched rows fade back and get a small check on the still.
//  • No card behind the list: DetailModel's `episodeCard` is now a plain container and rows are
//    separated by `EpisodeDivider`, inset to the text column.
//
//  Also in this file: SeasonSummaryBar, the "9 of 26 watched" progress header.
//
//  Upcoming rows (added from TVMaze, not aired yet) also ask Trakt for the exact air moment and show it in
//  the device's time zone: "Airs Thu 9:00 PM". TVMaze's date is the fallback. Skipped when the TV Calendar
//  source is TVMaze only. In Auto, Trakt's time is dropped when it is clearly later than TVMaze's date
//  (TVCalMerge.traktIsLate: a streaming drop listed at the later TV slot).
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
    /// The tap was accepted and the episode is about to start (the short delay in DetailModel).
    var isPending = false
    /// Used only to find the show on TMDB when the add-on's id isn't an IMDb id.
    var showTitle = ""
    /// Last resort for rows that have no still anywhere yet (added upcoming episodes): the title's backdrop.
    var fallbackImage: URL? = nil
    /// "RESUME" / "UP NEXT": the episode the Play button would start.
    var badge: String? = nil
    /// Add-on of the title; scopes watch progress per add-on.
    var addonID = ""
    let onPlay: () -> Void

    /// Exact air moment from Trakt (upcoming rows only).
    @State private var traktAir: Date?
    /// TV Calendar's per-show source pins; a change re-runs the Trakt lookup.
    @AppStorage(TVCalShowSource.storageKey) private var pinsRaw = ""

    // MARK: Metrics

    static let numberWidth: CGFloat = 34
    static let rowPadding: CGFloat = 12
    static let columnGap: CGFloat = 12
    private static let thumbWidth: CGFloat = 116
    private static let thumbHeight: CGFloat = 65   // 16:9
    private static let star = Color(red: 1.0, green: 0.78, blue: 0.28)
    /// false: the overview only shows on the Resume / Up Next row.
    private static let overviewOnEveryRow = false

    // MARK: Body

    var body: some View {
        let _ = hub.progressVersion   // re-read progress after the player closes
        let entry = hub.engine.progress.entry(for: ProgressStore.key(addonID, episode.id))
        let ratio = entry.map { $0.duration > 0 ? min($0.position / $0.duration, 1) : 0 } ?? 0
        let watched = entry?.watched ?? false
        let isCurrent = badge != nil && !watched

        var timeLeft: String?
        if isCurrent, let e = entry, e.position >= 10, e.duration > e.position {
            timeLeft = "\(max(Int((e.duration - e.position) / 60), 1)) min left"
        }

        return Button(action: onPlay) {
            HStack(alignment: .center, spacing: Self.columnGap) {
                if selectionMode {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundColor(isSelected ? BS.link : BS.tertiary)
                        .transition(.scale.combined(with: .opacity))
                }
                numeral(isCurrent: isCurrent, watched: watched)
                textColumn(isCurrent: isCurrent, watched: watched, ratio: watched ? 0 : ratio, timeLeft: timeLeft)
                thumbnail(watched: watched)
            }
            .opacity(rowOpacity(watched: watched))
            .padding(.horizontal, Self.rowPadding)
            .padding(.vertical, 11)
            .background(rowBackground(isCurrent: isCurrent))
            .contentShape(Rectangle())   // the whole row is the touch target, including the empty gaps
        }
        .buttonStyle(BSRowButtonStyle())
        .animation(.easeInOut(duration: 0.18), value: selectionMode)
        .animation(.easeInOut(duration: 0.18), value: isSelected)
        .animation(.easeOut(duration: 0.12), value: isPending)
        .task(id: "\(tmdb.generation)|\(episode.season)") {
            guard tmdb.hasKey, episode.id != episode.mediaID else { return }   // series episodes only
            await tmdb.loadSeason(showKey: episode.mediaID, title: showTitle,
                                  imdbID: imdbID, season: episode.season)
        }
        .task(id: "\(tvmaze.generation)|\(tvQuery.cacheKey)") {   // cacheKey carries the IMDb ID, so a new pin reloads
            guard tvmaze.isEnabled, episode.id != episode.mediaID else { return }   // series episodes only
            await tvmaze.load(tvQuery)
        }
        .task(id: "\(episode.id)|\(episode.isUpcoming)|\(traktIMDb ?? "")|\(pinsRaw)") {
            let source = TVCalSource.effective(for: episode.mediaID)   // the show's pin from TV Calendar, if any
            guard episode.isUpcoming, episode.id != episode.mediaID, source != .tvmaze else { return }
            let schedule = await TraktAirAPI.shared.schedule(title: showTitle, imdb: traktIMDb)
            guard let air = schedule?.episode(season: episode.season, number: episode.number)?.firstAired else {
                traktAir = nil
                return
            }
            if source == .auto {
                let item = CatalogItem(itemID: episode.mediaID, type: "series", name: showTitle, poster: nil,
                                       addonID: addonID, addonName: "")
                let id = await TVCalModel.tvmazeID(for: item)
                if let maze = await TVCalAPI.shared.entries(for: item, tvmazeID: id, imdb: traktIMDb, force: false)?
                    .first(where: { $0.season == episode.season && $0.number == episode.number }),
                   TVCalMerge.traktIsLate(air, tvmaze: maze) {
                    traktAir = nil   // TVMaze's earlier date is shown instead
                    return
                }
            }
            traktAir = air
        }
    }

    // MARK: Pieces

    private func numeral(isCurrent: Bool, watched: Bool) -> some View {
        Text("\(episode.number)")
            .font(.system(size: 26, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundColor(isCurrent ? BS.link : BS.tertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.55)
            .frame(width: Self.numberWidth)
            .accessibilityHidden(true)
    }

    private func textColumn(isCurrent: Bool, watched: Bool, ratio: Double, timeLeft: String?) -> some View {
        let parts = metaParts(isCurrent: isCurrent, timeLeft: timeLeft)
        return VStack(alignment: .leading, spacing: 4) {
            Text(displayTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(watched ? BS.secondary : .white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let meta = joined(parts) {
                meta
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            if ratio > 0 {
                progressLine(ratio)
                    .padding(.top, 3)
            }
            if episode.isFiller {
                Text(fillerNote)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(BS.tertiary)
                    .lineLimit(1)
            }
            if let overview = displayOverview, isCurrent || episode.isFiller || Self.overviewOnEveryRow {
                Text(overview)
                    .font(.system(size: 12))
                    .foregroundColor(BS.tertiary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 1)
            }
        }
    }

    private func progressLine(_ ratio: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(BS.link).frame(width: max(geo.size.width * ratio, 4))
            }
        }
        .frame(height: 3)
    }

    @ViewBuilder private func rowBackground(isCurrent: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        if isSelected {
            shape.fill(Color.white.opacity(0.06))
        } else if isPending {
            shape.fill(Color.white.opacity(0.1))
        } else if isCurrent {
            shape.fill(BS.link.opacity(0.12))
        } else {
            Color.clear
        }
    }

    private func rowOpacity(watched: Bool) -> Double {
        if episode.isFiller && !episode.canTryPlay { return 0.55 }
        if episode.isUpcoming { return 0.85 }
        return watched ? 0.6 : 1
    }

    // MARK: Data

    private var imdbID: String? { OMDBStore.parseIMDbID(episode.mediaID) }

    /// The user's IMDb pin for this show wins over the add-on's id (same rule as the TV Calendar).
    private var traktIMDb: String? { tmdb.imdbOverride(for: episode.mediaID) ?? imdbID }

    private var fillerNote: String {
        if episode.isUpcoming { return "Not aired yet" }
        return episode.canTryPlay ? "From metadata · tries IMDb id" : "From metadata · no source"
    }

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

    // MARK: Meta line

    /// "Resume" / "Up next" from the caller's RESUME / UP NEXT badge.
    private var tagText: String? {
        guard let badge, !badge.isEmpty else { return nil }
        return badge.prefix(1).uppercased() + badge.dropFirst().lowercased()
    }

    /// Resume · 91 min left · ★ 8.7 · 45m   or   11 Jan 2021 · ★ 8.7 · 45m   (unaired: "Airs 11 Jan 2021" in accent)
    private func metaParts(isCurrent: Bool, timeLeft: String?) -> [Text] {
        var parts: [Text] = []
        if isCurrent, let tag = tagText {
            parts.append(Text(tag).foregroundColor(BS.link).fontWeight(.bold))
        }
        if let timeLeft {
            parts.append(Text(timeLeft).foregroundColor(BS.secondary))
        }
        if let info = tvmazeInfo {
            if timeLeft == nil, !info.hasAired, let air = traktAir {
                parts.append(Text("Airs \(TraktAirText.short(air))").foregroundColor(BS.link))
            } else if timeLeft == nil, let date = info.releaseText {
                parts.append(info.hasAired ? Text(date).foregroundColor(BS.tertiary)
                                           : Text("Airs \(date)").foregroundColor(BS.link))
            }
            if let rating = info.ratingValue {
                parts.append(Text("★ ").foregroundColor(Self.star)
                             + Text(String(format: "%.1f", rating)).foregroundColor(BS.secondary))
            }
            if let minutes = info.runtime, minutes > 0 {
                parts.append(Text("\(minutes)m").foregroundColor(BS.tertiary))
            }
        } else if timeLeft == nil, let air = traktAir {   // TVMaze off or no match: Trakt alone
            parts.append(Text("Airs \(TraktAirText.short(air))").foregroundColor(BS.link))
        }
        return parts
    }

    private func joined(_ parts: [Text]) -> Text? {
        guard let first = parts.first else { return nil }
        let dot = Text("  ·  ").foregroundColor(BS.tertiary)
        return parts.dropFirst().reduce(first) { $0 + dot + $1 }
    }

    // MARK: Thumbnail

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

    private func thumbnail(watched: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return PosterImage(url: thumbURL, title: episode.title)
            .frame(width: Self.thumbWidth, height: Self.thumbHeight)
            .overlay(alignment: .topTrailing) {
                if watched {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, BS.link)
                        .font(.system(size: 18))
                        .padding(5)
                }
            }
            .clipShape(shape)
            .overlay(shape.stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}

// MARK: - Divider

/// Hairline between rows, inset to the text column (past the episode number).
struct EpisodeDivider: View {
    var body: some View {
        Rectangle()
            .fill(BS.cardStroke)
            .frame(height: 0.5)
            .padding(.leading, EpisodeRow.rowPadding + EpisodeRow.numberWidth + EpisodeRow.columnGap)
            .padding(.trailing, EpisodeRow.rowPadding)
    }
}

// MARK: - Season summary

/// "9 of 26 watched · 17 left" with a rounded accent progress bar under it.
struct SeasonSummaryBar: View {
    let watched: Int
    let total: Int

    var body: some View {
        if total > 0 {
            let done = watched >= total
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if done {
                        Image(systemName: "checkmark.seal.fill").foregroundColor(BS.link)
                    }
                    Text(done ? "All \(total) watched" : "\(watched) of \(total) watched")
                        .foregroundColor(done ? BS.secondary : BS.tertiary)
                    Spacer()
                    if !done {
                        Text("\(total - watched) left").foregroundColor(BS.tertiary)
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.08))
                        Capsule()
                            .fill(LinearGradient(colors: [BS.link.opacity(0.55), BS.link],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(geo.size.width * CGFloat(watched) / CGFloat(max(total, 1)),
                                              watched > 0 ? 6 : 0))
                    }
                }
                .frame(height: 5)
                .animation(.easeOut(duration: 0.35), value: watched)
            }
        }
    }
}
