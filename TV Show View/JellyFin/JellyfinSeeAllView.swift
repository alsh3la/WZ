//
//  JellyfinSeeAllKind.swift
//  RS Infinity
//
//  Created by rs on 22/08/2026.
//


//
//  JellyfinSeeAllView.swift
//  RS Infinity

import SwiftUI

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinSeeAllKind
// MARK: - ═════════════════════════════════════════════════════════════════════

enum JellyfinSeeAllKind: String, Identifiable {
    case movies
    case series
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .movies: return "Movies"
        case .series: return "TV Shows"
        case .all:    return "Everything"
        }
    }

    var accent: UIColor {
        switch self {
        case .movies: return JF.brandPurple
        case .series: return JF.brandPink
        case .all:    return JF.brand
        }
    }

    var icon: String {
        switch self {
        case .movies: return "film"
        case .series: return "tv"
        case .all:    return "square.stack"
        }
    }

    var itemTypes: [String] {
        switch self {
        case .movies: return ["Movie"]
        case .series: return ["Series"]
        case .all:    return ["Movie", "Series"]
        }
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinSeeAllView
// MARK: - ═════════════════════════════════════════════════════════════════════

struct JellyfinSeeAllView: View {
    let kind: JellyfinSeeAllKind
    @ObservedObject var viewModel: JellyfinMainViewModel
    @Environment(\.dismiss) private var dismiss

    private enum SortMode: String, CaseIterable, Identifiable {
        case az = "A–Z"
        case recent = "Recently Added"
        var id: String { rawValue }
    }

    @State private var items: [JellyfinDisplayItem] = []
    @State private var searchText = ""
    @State private var sortMode: SortMode = .recent
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var canLoadMore = true
    @State private var loadFailed = false
    @State private var startIndex = 0

    private let pageSize = 60
    private let columns = [GridItem(.adaptive(minimum: 108, maximum: 150), spacing: JF.Spacing.md)]

    private var filteredItems: [JellyfinDisplayItem] {
        guard !searchText.isEmpty else { return items }
        return items.filter { $0.jellyfinItem.name.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        NavigationView {
            ZStack {
                Color(uiColor: JF.surface).ignoresSafeArea()

                if isLoading && items.isEmpty {
                    skeletonGrid
                } else if loadFailed && items.isEmpty {
                    errorState
                } else if filteredItems.isEmpty {
                    emptyState
                } else {
                    grid
                }
            }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Color.white, Color(uiColor: JF.elevated2))
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Picker("Sort", selection: $sortMode) {
                            ForEach(SortMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color(uiColor: kind.accent), Color(uiColor: JF.elevated2))
                    }
                }
            }
        }
        .task { if items.isEmpty { await loadPage(reset: true) } }
        .onChange(of: sortMode) { _ in Task { await loadPage(reset: true) } }
    }

    // ── Grid ──────────────────────────────────────────────────────────────────

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: JF.Spacing.md) {
                UIKitSearchBar(text: $searchText, placeholder: "Search \(kind.title.lowercased())")
                    .padding(.horizontal, JF.Spacing.lg)
                    .padding(.top, JF.Spacing.sm)

                HStack(spacing: JF.Spacing.xs) {
                    Image(systemName: kind.icon)
                        .font(.system(size: 11, weight: .semibold))
                    Text("\(filteredItems.count) \(filteredItems.count == 1 ? "item" : "items")")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundColor(Color(uiColor: JF.text3))
                .padding(.horizontal, JF.Spacing.lg)

                LazyVGrid(columns: columns, spacing: JF.Spacing.lg) {
                    ForEach(Array(filteredItems.enumerated()), id: \.offset) { idx, item in
                        JellyfinPosterCard(
                            item: item,
                            accent: kind.accent,
                            onPlay: { viewModel.openFolder(item) },
                            onDownload: { viewModel.download(item) },
                            onDeleteDownload: { viewModel.deleteDownload(item) },
                            downloadState: viewModel.downloadState(for: item)
                        )
                        .onTapGesture { viewModel.openFolder(item) }
                        .onAppear {
                            // Trigger the next page a few rows before the end.
                            if searchText.isEmpty, idx == filteredItems.count - 12 {
                                Task { await loadPage(reset: false) }
                            }
                        }
                        .modifier(JFStaggeredAppear(index: idx % 12, baseDelay: 0))
                    }

                    if isLoadingMore {
                        ForEach(0..<4, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: JF.cornerMd)
                                .fill(Color(uiColor: JF.elevated))
                                .frame(height: 195)
                                .shimmer()
                        }
                    }
                }
                .padding(.horizontal, JF.Spacing.lg)
                .padding(.bottom, JF.Spacing.xxl)
            }
            .padding(.top, JF.Spacing.xs)
        }
        .scrollIndicators(.hidden)
        .refreshable { await loadPage(reset: true) }
    }

    // ── Skeleton ──────────────────────────────────────────────────────────────

    private var skeletonGrid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: JF.Spacing.lg) {
                ForEach(0..<12, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: JF.cornerMd)
                        .fill(Color(uiColor: JF.elevated))
                        .frame(height: 195)
                        .shimmer()
                }
            }
            .padding(JF.Spacing.lg)
            .padding(.top, JF.Spacing.sm)
        }
    }

    // ── Empty / error states ─────────────────────────────────────────────────

    private var emptyState: some View {
        VStack(spacing: JF.Spacing.md) {
            ZStack {
                Circle()
                    .fill(Color(uiColor: JF.elevated))
                    .frame(width: 84, height: 84)
                Image(systemName: searchText.isEmpty ? kind.icon : "magnifyingglass")
                    .font(.system(size: 32, weight: .light))
                    .foregroundColor(Color(uiColor: JF.text3))
            }
            Text(searchText.isEmpty
                 ? "No \(kind.title.lowercased()) found"
                 : "No matches for \"\(searchText)\"")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Color(uiColor: JF.text2))
        }
    }

    private var errorState: some View {
        VStack(spacing: JF.Spacing.md) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 32, weight: .light))
                .foregroundColor(Color(uiColor: JF.text3))
            Text("Couldn't load \(kind.title.lowercased())")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Color(uiColor: JF.text2))
            Button {
                Task { await loadPage(reset: true) }
            } label: {
                Text("Retry")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(JF.brandGradient(kind.accent, kind.accent.withAlphaComponent(0.7)))
                    .clipShape(Capsule())
            }
        }
    }

    // ── Fetch ─────────────────────────────────────────────────────────────────

    @MainActor
    private func loadPage(reset: Bool) async {
        guard let creds = JellyfinClient.shared.credentials else { return }
        if reset {
            startIndex = 0
            canLoadMore = true
            loadFailed = false
            isLoading = true
        } else {
            guard canLoadMore, !isLoadingMore, !isLoading else { return }
            isLoadingMore = true
        }

        do {
            let fetched = try await JellyfinClient.shared.items(
                parentId: nil,
                types: kind.itemTypes,
                limit: pageSize,
                startIndex: startIndex,
                sortBy: sortMode == .az ? "SortName" : "DateCreated",
                sortOrder: sortMode == .az ? "Ascending" : "Descending"
            )
            let mapped = fetched.map { item -> JellyfinDisplayItem in
                let imgURL = item.imageURL(credentials: creds, tag: item.primaryImageTag, width: 400)
                return JellyfinDisplayItem(jellyfinItem: item, imageURL: imgURL)
            }

            if reset {
                items = mapped
            } else {
                var seen = Set(items.map(\.id))
                items += mapped.filter { seen.insert($0.id).inserted }
            }

            canLoadMore = fetched.count == pageSize
            startIndex += fetched.count
        } catch {
            if reset { loadFailed = true }
        }

        isLoading = false
        isLoadingMore = false
    }
}
