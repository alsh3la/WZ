//
//  AlbumPickerView.swift
//  Grim
//
//  Photo Export: album picker as a grid of cover cards, with search,
//  item counts, and your albums before the system ones.
//

import SwiftUI

struct AlbumPickerView: View {
    let albums: [PhotoExportAlbum]
    let selected: PhotoExportAlbum
    let onSelect: (PhotoExportAlbum) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var tapped: String?

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    private var filtered: [PhotoExportAlbum] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return albums }
        return albums.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GrimBackground()
                ScrollView {
                    VStack(spacing: 26) {
                        if let all = filtered.first(where: { $0.kind == .allPhotos }) {
                            featuredCard(all)
                        }
                        section("My Albums", kind: .user)
                        section("Library", kind: .smart)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 30)
                }
                .scrollIndicators(.hidden)
                .overlay {
                    if filtered.isEmpty {
                        ContentUnavailableView.search(text: searchText)
                    }
                }
            }
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search albums")
            .navigationTitle("Choose Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .sensoryFeedback(.selection, trigger: tapped)
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Featured "All Photos"

    private func featuredCard(_ album: PhotoExportAlbum) -> some View {
        let isSelected = album.id == selected.id
        return Button {
            choose(album)
        } label: {
            ZStack(alignment: .bottomLeading) {
                GeometryReader { geo in
                    AlbumCover(album: album, side: geo.size.width)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(album.title)
                            .font(.system(.title2, design: .rounded).weight(.bold))
                            .foregroundStyle(.white)
                        if let count = album.itemCount {
                            Text("\(count.formatted()) items · your whole library")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    Spacer()
                    selectionMark(isSelected)
                }
                .padding(18)
            }
            .frame(height: 190)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(selectionBorder(isSelected, radius: 26))
            .shadow(color: .black.opacity(0.4), radius: 18, y: 10)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(album.title), \(album.itemCount?.formatted() ?? "") items")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Grid sections

    @ViewBuilder
    private func section(_ title: String, kind: PhotoExportAlbum.Kind) -> some View {
        let rows = filtered.filter { $0.kind == kind }
        if !rows.isEmpty {
            VStack(spacing: 12) {
                ExportSectionHeader(title: title, trailing: "\(rows.count)")
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(rows) { album in
                        albumCard(album)
                    }
                }
            }
        }
    }

    private func albumCard(_ album: PhotoExportAlbum) -> some View {
        let isSelected = album.id == selected.id
        return Button {
            choose(album)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    AlbumCover(album: album, side: geo.size.width)
                        .overlay(alignment: .topTrailing) {
                            selectionMark(isSelected).padding(8)
                        }
                        .overlay(selectionBorder(isSelected, radius: 20))
                }
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(0.35), radius: 10, y: 6)
                .scaleEffect(tapped == album.id ? 0.95 : 1)

                VStack(alignment: .leading, spacing: 1) {
                    Text(album.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let count = album.itemCount {
                        Text(count.formatted())
                            .font(.caption)
                            .foregroundStyle(PhotoExportTheme.secondaryText)
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(album.title), \(album.itemCount?.formatted() ?? "") items")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func selectionMark(_ isSelected: Bool) -> some View {
        if isSelected {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(PhotoExportTheme.onAccent, PhotoExportTheme.accent)
                .transition(.scale.combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func selectionBorder(_ isSelected: Bool, radius: CGFloat) -> some View {
        if isSelected {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(PhotoExportTheme.brandGradient, lineWidth: 3)
                .glow(PhotoExportTheme.azure, radius: 6, opacity: 0.45)
        }
    }

    private func choose(_ album: PhotoExportAlbum) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { tapped = album.id }
        Task {
            try? await Task.sleep(for: .milliseconds(160))
            onSelect(album)
        }
    }
}
