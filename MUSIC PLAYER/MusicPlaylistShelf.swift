//
//  MusicPlaylistShelf.swift
//  Grim
//
//  Created by rs on 05/11/2026.
//


//
//  MusicPlaylistShelf.swift
//  Grim
//
//  One shelf that merges your own playlists (MusicPlaylistStore) with albums /
//  playlists pinned from Sources (EnginePinnedTracklistsStore).
//  Used by MusicView: a horizontal row on For You, a 2-column grid on the Playlists tab.
//
//  - "New" card        create a playlist
//  - playlist cards    cover mosaic + song count -> opens the playlist page
//  - pinned cards      source artwork, pin badge + source name -> opens the tracklist sheet
//

import SwiftUI

struct MusicPlaylistShelf: View {
    enum Layout: Equatable {
        case row
        case grid(columns: Int)
    }

    let playlists: [MusicPlaylist]
    let pinned: [EngineTracklist]
    let allTracks: [MusicTrack]
    var showsNew: Bool = true
    let onNew: () -> Void
    let onOpenPlaylist: (UUID) -> Void
    let onOpenPinned: (EngineTracklist) -> Void
    var layout: Layout = .row
    var side: CGFloat = 140

    @ObservedObject private var store = MusicPlaylistStore.shared

    private let corner: CGFloat = 18

    var body: some View {
        switch layout {
        case .row:
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) { cards }
                    .padding(.horizontal, 20)
            }
            .scrollClipDisabled()
        case .grid(let columns):
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 14, alignment: .top),
                                     count: max(columns, 1)),
                      alignment: .leading, spacing: 20) { cards }
                .padding(.horizontal, 20)
        }
    }

    @ViewBuilder
    private var cards: some View {
        if showsNew { newCard }
        ForEach(playlists) { playlistCard($0) }
        ForEach(pinned, id: \.self) { pinnedCard($0) }
    }

    // MARK: Cards

    private var newCard: some View {
        Button(action: onNew) {
            VStack(alignment: .leading, spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    Image(systemName: "plus")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 54, height: 54)
                        .background(Circle().fill(LibraryTheme.accent.opacity(0.85)))
                        .shadow(color: LibraryTheme.accent.opacity(0.45), radius: 12, y: 4)
                }
                .frame(width: side, height: side)

                labels(title: "New Playlist", subtitle: "Create", highlight: true)
            }
            .frame(width: side, alignment: .leading)
        }
        .buttonStyle(MusicPressStyle())
        .accessibilityLabel("New Playlist")
    }

    private func playlistCard(_ p: MusicPlaylist) -> some View {
        let tracks = store.rows(for: p, in: allTracks).map(\.track)
        return Button { onOpenPlaylist(p.id) } label: {
            VStack(alignment: .leading, spacing: 9) {
                MusicPlaylistCover(tracks: Array(tracks.prefix(4)), side: side, corner: corner)
                    .overlay(
                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 6)

                labels(title: p.name,
                       subtitle: "\(tracks.count) song\(tracks.count == 1 ? "" : "s")")
            }
            .frame(width: side, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MusicPressStyle())
        .contextMenu {
            Button {
                guard let f = tracks.first else { return }
                MusicPlayerEngine.shared.setShuffle(false)
                MusicPlayerEngine.shared.play(f, in: tracks)
            } label: { Label("Play", systemImage: "play.fill") }
            .disabled(tracks.isEmpty)

            Button { MusicPlayerEngine.shared.playShuffled(tracks) } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            .disabled(tracks.isEmpty)

            Button(role: .destructive) { store.delete(p.id) } label: {
                Label("Delete Playlist", systemImage: "trash")
            }
        }
    }

    private func pinnedCard(_ t: EngineTracklist) -> some View {
        let isAlbum = t.tracklistType == .album
        let sourceName = MediaEngineStore.shared.source(id: t.mediaSourceId)?.name
        let detail = [isAlbum ? "Album" : "Playlist", sourceName]
            .compactMap { $0 }.joined(separator: " · ")
        let art = (t.highResArtworkUrl ?? t.lowResArtworkUrl).flatMap(URL.init(string:))

        return Button { onOpenPinned(t) } label: {
            VStack(alignment: .leading, spacing: 9) {
                AsyncImage(url: art) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    LibraryIconTile(symbol: isAlbum ? "square.stack" : "music.note.list", side: side)
                }
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
                .overlay(alignment: .topLeading) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.black.opacity(0.55)))
                        .padding(8)
                }
                .shadow(color: .black.opacity(0.4), radius: 10, y: 6)

                labels(title: t.title, subtitle: detail)
            }
            .frame(width: side, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MusicPressStyle())
        .contextMenu {
            Button(role: .destructive) {
                EnginePinnedTracklistsStore.shared.unpin(t)
            } label: { Label("Unpin", systemImage: "pin.slash") }
        }
    }

    private func labels(title: String, subtitle: String, highlight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(highlight ? LibraryTheme.accentSoft : .white)
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundColor(LibraryTheme.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
