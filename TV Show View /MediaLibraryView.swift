//
//  MediaLibraryView.swift
//  Wz
//
//  Created by rs on 13/10/2026.
//


//
//  MediaLibraryView.swift
//  Wz
//
//  One "Library" tab with a Movies | TV Shows switcher.
//  Adding a folder first asks: Movie or TV Show? Then opens the folder picker for that kind.
//  Use `MediaLibraryView()` wherever you used `MoviesView()` / `TVShowsView()` as a tab.
//

import SwiftUI

struct MediaLibraryView: View {
    @AppStorage("library.selectedKind") private var kindRaw = MediaKind.movie.rawValue

    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @ObservedObject private var movieStore = MovieLibraryStore.shared
    @ObservedObject private var tvStore = TVLibraryStore.shared

    @State private var showKindChoice = false
    @State private var pickerKind: MediaKind?

    private var kind: MediaKind { MediaKind(rawValue: kindRaw) ?? .movie }

    var body: some View {
        VStack(spacing: 0) {
            switcher
                .padding(.horizontal, 20)
                .padding(.top, 56)

            ZStack {
                switch kind {
                case .movie:
                    MoviesView(requestAdd: { showKindChoice = true }, topPadding: 14)
                case .tvShow:
                    TVShowsView(requestAdd: { showKindChoice = true }, topPadding: 14)
                }
            }
        }
        .background { AppHeaderTheme.backgroundView(image: settingsStore.backgroundImage) }
        .ignoresSafeArea(edges: .top)
        // Step 1 – "What are you adding?"
        .confirmationDialog("What are you adding?", isPresented: $showKindChoice, titleVisibility: .visible) {
            Button("Movie") { startPicker(.movie) }
            Button("TV Show") { startPicker(.tvShow) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pick the type so the folder is added to the right library.")
        }
        // Step 2 – choose the library location (once), Step 3 – tick the folders inside it
        .sheet(item: $pickerKind) { k in
            LibraryAddFlow(kind: k,
                           existing: Set(k == .movie ? movieStore.folders : tvStore.folders)) { urls in
                if k == .movie { movieStore.add(urls) } else { tvStore.add(urls) }
            }
        }
    }

    private func startPicker(_ k: MediaKind) {
        // Show the library the folder is going into.
        kindRaw = k.rawValue
        // Presenting a sheet in the same instant the dialog dismisses makes SwiftUI drop it.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            pickerKind = k
        }
    }

    // MARK: Switcher

    private var switcher: some View {
        HStack(spacing: 4) {
            ForEach(MediaKind.allCases) { k in
                let selected = k == kind
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { kindRaw = k.rawValue }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: k.symbol).font(.system(size: 13, weight: .semibold))
                        Text(k.title).font(.system(size: 14, weight: .semibold, design: .rounded))
                    }
                    .foregroundColor(selected ? .white : .white.opacity(0.5))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        Capsule().fill(selected ? Color.white.opacity(0.18) : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }
}

// MARK: - Add flow: location (e.g. Documents/TV Show) -> list its folders -> pick

private struct LibraryAddFlow: View {
    let kind: MediaKind
    let existing: Set<String>
    let onAdd: ([URL]) -> Void

    @State private var root: String?

    init(kind: MediaKind, existing: Set<String>, onAdd: @escaping ([URL]) -> Void) {
        self.kind = kind
        self.existing = existing
        self.onAdd = onAdd
        // Only reuse the saved location if it still exists.
        let saved = kind.savedRoot
        let valid = saved.map { !$0.isEmpty && FileManager.default.fileExists(atPath: LibraryPaths.url(forRelative: $0).path) } ?? false
        _root = State(initialValue: valid ? saved : nil)
    }

    var body: some View {
        if let root {
            LibraryFolderPickerView(existing: existing,
                                    startFolder: LibraryPaths.url(forRelative: root),
                                    onChangeLocation: { self.root = nil },
                                    onAdd: onAdd)
        } else {
            LibraryRootPickerView(kind: kind) { url in
                let rel = LibraryPaths.relativePath(for: url)
                guard !rel.isEmpty else { return }   // Documents itself isn't a valid library folder
                kind.savedRoot = rel
                root = rel
            }
        }
    }
}
