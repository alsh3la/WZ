//
//  MediaLibraryView.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  MediaLibraryView.swift
//  Grim
//
//  One "Library" tab for Movies and TV Shows (switched by long-pressing the Watch tab icon).
//  Adding a folder first asks: Movie or TV Show? Then opens the folder picker for that kind.
//  Use `MediaLibraryView()` wherever you used `MoviesView()` / `TVShowsView()` as a tab.
//

import SwiftUI
import UIKit

struct MediaLibraryView: View {
    /// Height of the floating tab bar, forwarded to screens that are pushed
    /// inside a nested NavigationStack (the TV show / episode list).
    var bottomInset: CGFloat = 0

    /// Shared with the Watch tab's long-press menu in MainAppView.
    @AppStorage("library.selectedKind") private var kindRaw = MediaKind.movie.rawValue

    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @ObservedObject private var movieStore = MovieLibraryStore.shared
    @ObservedObject private var tvStore = TVLibraryStore.shared

    @State private var showKindChoice = false
    @State private var pickerKind: MediaKind?

    private var kind: MediaKind { MediaKind(rawValue: kindRaw) ?? .movie }

    var body: some View {
        // Movies vs TV Shows is chosen by long-pressing the Watch tab icon
        // (MainAppView) — it writes `library.selectedKind`, read here.
        ZStack {
            switch kind {
            case .movie:
                MoviesView(requestAdd: { showKindChoice = true }, bottomInset: bottomInset)
                    .transition(.opacity)
            case .tvShow:
                TVShowsView(requestAdd: { showKindChoice = true }, bottomInset: bottomInset)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: kindRaw)
        .background { AppHeaderTheme.backgroundView(image: settingsStore.backgroundImage) }
        .ignoresSafeArea(edges: .top)
        // Step 1 – "What are you adding?"
        .sheet(isPresented: $showKindChoice) {
            LibraryKindChooser { startPicker($0) }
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
}

// MARK: - "What are you adding?" sheet

private struct LibraryKindChooser: View {
    let onChoose: (MediaKind) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                AppHeaderTheme.eyebrowText("LIBRARY · ADD")
                Text("What are you adding?")
                    .font(.system(size: 26, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
            }

            HStack(spacing: 12) {
                ForEach(MediaKind.allCases) { kind in
                    card(kind)
                }
            }

            Button { dismiss() } label: {
                Text("Cancel")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.6))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { AppHeaderTheme.backgroundView() }
        .presentationDetents([.height(320)])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    private func card(_ kind: MediaKind) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            dismiss()
            onChoose(kind)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(MediaStyle.tile)
                    .frame(width: 48, height: 48)
                    .overlay(
                        Image(systemName: kind.symbol)
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(LinearGradient(colors: MediaStyle.gradient,
                                                            startPoint: .top, endPoint: .bottom))
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(kind.singular)
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                    Text(kind == .movie ? "One folder per movie" : "One folder per show")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(MediaStyle.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(MediaStyle.stroke, lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(MediaPressStyle())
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
