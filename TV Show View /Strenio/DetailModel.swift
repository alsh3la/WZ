//
//  DetailModel.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  MediaDetailView.swift
//  Title page: backdrop, meta, Play / Resume, overview, season picker, episodes.
//

import SwiftUI

@MainActor
@Observable
final class DetailModel {
    enum Phase {
        case loading
        case loaded(MediaDetail)
        case failed(String)
    }

    private(set) var phase: Phase = .loading

    func load(_ item: CatalogItem, client: QrmziClient) async {
        phase = .loading
        do { phase = .loaded(try await client.detail(for: item)) }
        catch { phase = .failed(error.localizedDescription) }
    }
}

struct MediaDetailView: View {
    let item: CatalogItem
    @Environment(\.dismiss) private var dismiss
    @Environment(StreamingHub.self) private var hub
    @Environment(\.streamBottomInset) private var bottomInset   // floating tab bar height
    @State private var model = DetailModel()
    @State private var selectedSeason: Int?

    private var detail: MediaDetail? {
        if case .loaded(let d) = model.phase { return d }
        return nil
    }

    var body: some View {
        ZStack(alignment: .top) {
            AppHeaderTheme.backgroundView()
            backdrop
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Color.clear.frame(height: 190)
                    titleBlock
                    switch model.phase {
                    case .loading: ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 30)
                    case .failed(let message): failure(message)
                    case .loaded(let d): loaded(d)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40 + bottomInset)   // last episode must scroll clear of the tab bar
            }
            .scrollIndicators(.hidden)
            backButton
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .task {
            await model.load(item, client: hub.client)
            if let d = detail, selectedSeason == nil { selectedSeason = hub.target(for: d).episode.season }
        }
    }

    // MARK: Pieces

    private var backdrop: some View {
        PosterImage(url: detail?.background ?? detail?.poster ?? item.poster, title: item.name)
            .frame(height: 360)
            .opacity(0.85)
            .overlay(LinearGradient(colors: [.clear, AppHeaderTheme.backgroundGradient[1]],
                                    startPoint: .center, endPoint: .bottom))
            .ignoresSafeArea(edges: .top)
    }

    private var backButton: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(detail?.name ?? item.name)
                .font(.system(size: 32, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
            let bits = [item.type.capitalized, detail?.releaseInfo] + (detail?.genres.prefix(3).map { Optional($0) } ?? [])
            Text(bits.compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(BS.secondary)
        }
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 12) {
            Text(message).font(.system(size: 14)).foregroundColor(BS.red).multilineTextAlignment(.center)
            Button("Try Again") { Task { await model.load(item, client: hub.client) } }
                .foregroundColor(BS.link)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 20)
    }

    @ViewBuilder
    private func loaded(_ d: MediaDetail) -> some View {
        let _ = hub.progressVersion   // refresh Play / Resume after the player closes
        if d.itemID != item.itemID {   // the add-on answered for a different id than we asked for
            Text("The add-on returned “\(d.itemID)” for the requested “\(item.itemID)”.")
                .font(.system(size: 12))
                .foregroundColor(.orange)
        }
        playButton(d)
        if !d.overview.isEmpty {
            Text(d.overview)
                .font(.system(size: 15))
                .foregroundColor(BS.secondary)
                .lineSpacing(3)
        }
        if d.episodes.count > 1 { episodes(d) }
    }

    private func playButton(_ d: MediaDetail) -> some View {
        let target = hub.target(for: d)
        let single = d.episodes.count == 1
        let tag = single ? "" : " S\(target.episode.season) · E\(target.episode.number)"
        return Button { hub.play(target.episode, in: d) } label: {
            HStack(spacing: 8) {
                Image(systemName: "play.fill")
                Text((target.resuming ? "Resume" : "Play") + tag)
            }
            .font(.system(size: 17, weight: .bold, design: .rounded))
            .foregroundColor(.black)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(LinearGradient(colors: AppHeaderTheme.eyebrowGradient, startPoint: .leading, endPoint: .trailing))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func episodes(_ d: MediaDetail) -> some View {
        let seasons = Array(Set(d.episodes.map(\.season))).sorted { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) }
        let current = selectedSeason ?? seasons.first ?? 1
        return VStack(alignment: .leading, spacing: 12) {
            if seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasons, id: \.self) { s in
                            ChipButton(title: s == 0 ? "Specials" : "Season \(s)", isSelected: s == current) { selectedSeason = s }
                        }
                    }
                }
            }
            BSCard {
                let list = d.episodes.filter { $0.season == current }
                ForEach(Array(list.enumerated()), id: \.element.id) { index, ep in
                    if index > 0 { BSDivider() }
                    EpisodeRow(episode: ep) { hub.play(ep, in: d) }
                }
            }
        }
    }
}
