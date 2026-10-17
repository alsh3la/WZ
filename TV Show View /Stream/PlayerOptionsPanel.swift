//
//  PlayerOptionsPanel.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  PlayerOptionsPanel.swift
//  One overlay for Sources, Audio and Subtitles. A plain view (not a Menu), so the
//  player's once-a-second updates can't dismiss or reset it; it only re-reads what it shows.
//

import SwiftUI

struct PlayerOptionsPanel: View {
    @Environment(StreamingHub.self) private var hub
    let onClose: () -> Void
    @State private var tab: Tab
    @State private var season: Int?

    enum Tab { case sources, audio, subtitles, episodes }

    init(initialTab: Tab = .sources, onClose: @escaping () -> Void) {
        self.onClose = onClose
        _tab = State(initialValue: initialTab)
    }

    private var engine: PlaybackEngine { hub.engine }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onClose)

                card
                    .frame(maxWidth: 460)
                    .frame(height: min(geo.size.height * 0.72, 480))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: Card

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    AppHeaderTheme.eyebrowText("PLAYBACK")
                    Text("Options")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                }
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(BS.secondary)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(BS.cardFill))
                        .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if engine.episodes.count > 1 {
                        ChipButton(title: chipTitle("Episodes", engine.episodes.count), isSelected: tab == .episodes) { tab = .episodes }
                    }
                    ChipButton(title: chipTitle("Sources", engine.sources.count), isSelected: tab == .sources) { tab = .sources }
                    ChipButton(title: chipTitle("Audio", engine.audioTracks.count), isSelected: tab == .audio) { tab = .audio }
                    ChipButton(title: chipTitle("Subtitles", engine.subtitleTracks.count), isSelected: tab == .subtitles) { tab = .subtitles }
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch tab {
                    case .sources: sourcesTab
                    case .audio: audioTab
                    case .subtitles: subtitlesTab
                    case .episodes: episodesTab
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.black.opacity(0.7)))
        )
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
    }

    private func chipTitle(_ name: String, _ count: Int) -> String {
        count > 0 ? "\(name) · \(count)" : name
    }

    // MARK: Tabs

    @ViewBuilder private var episodesTab: some View {
        let all = engine.episodes
        let seasons = Array(Set(all.map(\.season))).sorted { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) }
        let current = season ?? engine.episode?.season ?? seasons.first ?? 1
        if seasons.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(seasons, id: \.self) { s in
                        ChipButton(title: s == 0 ? "Specials" : "Season \(s)", isSelected: s == current) { season = s }
                    }
                }
            }
        }
        BSCard {
            let list = all.filter { $0.season == current }
            ForEach(Array(list.enumerated()), id: \.element.id) { index, ep in
                if index > 0 { BSDivider() }
                EpisodeRow(episode: ep) {
                    if ep.id != engine.episode?.id { engine.play(ep) }
                    onClose()
                }
                .overlay(alignment: .topTrailing) {
                    if ep.id == engine.episode?.id {
                        Text("PLAYING")
                            .font(.system(size: 9, weight: .heavy))
                            .tracking(1)
                            .foregroundColor(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(BS.link))
                            .padding(8)
                    }
                }
            }
        }
    }

    @ViewBuilder private var sourcesTab: some View {
        if engine.sources.isEmpty {
            note(engine.state == .resolving ? "Finding streams…" : "No sources for this title.")
        } else {
            BSCard {
                ForEach(Array(engine.sources.enumerated()), id: \.element.id) { index, s in
                    if index > 0 { BSDivider() }
                    row(title: s.server, detail: sourceDetail(s), selected: s.id == engine.source?.id) {
                        engine.switchSource(s)
                        onClose()
                    }
                }
            }
        }
    }

    @ViewBuilder private var audioTab: some View {
        if let server = engine.source?.server { caption(server) }
        if engine.audioTracks.isEmpty {
            note("No audio track info for this stream.")
        } else {
            BSCard {
                ForEach(Array(engine.audioTracks.enumerated()), id: \.element.id) { index, track in
                    if index > 0 { BSDivider() }
                    row(title: track.title, detail: nil, selected: track.id == engine.selectedAudioID) {
                        engine.selectAudio(track)
                    }
                }
            }
            if engine.audioTracks.count < 2 { note("No other audio tracks in this stream.") }
        }
        if let listed = engine.source?.audio { note("Source lists: \(listed)") }
    }

    @ViewBuilder private var subtitlesTab: some View {
        BSCard {
            row(title: "Off", detail: nil, selected: engine.selectedSubtitle == nil) { engine.selectSubtitle(nil) }
            ForEach(Array(engine.subtitleTracks.enumerated()), id: \.element.id) { index, track in
                BSDivider()
                row(title: trackName(at: index), detail: track.url.host, selected: track.id == engine.selectedSubtitle?.id) {
                    engine.selectSubtitle(track)
                }
            }
        }
        if engine.subtitlesLoading {
            HStack(spacing: 8) {
                ProgressView().tint(.white)
                Text(engine.subtitleTracks.isEmpty ? "Searching for subtitles…" : "Still searching…")
                    .font(.system(size: 13)).foregroundColor(BS.tertiary)
            }
            .padding(.horizontal, 4)
        } else if engine.subtitleTracks.isEmpty {
            note("No subtitles available. Install a subtitle add-on in Add-ons.")
        }
    }

    // MARK: Pieces

    private func row(title: String, detail: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundColor(BS.tertiary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundColor(BS.link)
                }
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(BSRowButtonStyle())
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundColor(BS.tertiary)
            .padding(.horizontal, 4)
    }

    private func caption(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.2)
            .foregroundColor(BS.tertiary)
            .padding(.horizontal, 4)
    }

    private func sourceDetail(_ s: StreamSource) -> String {
        var bits: [String] = []
        if let q = s.quality { bits.append("\(q)p") }
        switch s.kind {
        case .direct: break
        case .hls: bits.append("HLS")
        case .relayed: bits.append("Relay")
        }
        if let a = s.audio { bits.append(a) }
        return bits.joined(separator: " · ")
    }

    private func trackName(at index: Int) -> String {
        let tracks = engine.subtitleTracks
        let name = tracks[index].displayLanguage
        guard tracks.filter({ $0.displayLanguage == name }).count > 1 else { return name }
        return "\(name) \(tracks[...index].filter { $0.displayLanguage == name }.count)"
    }
}
