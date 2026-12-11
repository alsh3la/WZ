//
//  StreamingRootView.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  StreamingRootView.swift
//  Entry point for the streaming UI: Discover → catalog / detail / library → player,
//  plus the Add-ons manager sheet.
//

import SwiftUI

private struct StreamBottomInsetKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }

extension EnvironmentValues {
    /// Height of the host's floating tab bar, so pushed screens (which live inside this
    /// NavigationStack) can keep their last row clear of it.
    var streamBottomInset: CGFloat {
        get { self[StreamBottomInsetKey.self] }
        set { self[StreamBottomInsetKey.self] = newValue }
    }
}

struct StreamingRootView: View {
    /// Space to keep clear at the bottom (the host's floating tab bar).
    var bottomInset: CGFloat = 0

    @State private var hub = StreamingHub.shared
    @State private var path = NavigationPath()
    @State private var showAddons = false

    var body: some View {
        NavigationStack(path: $path) {
            DiscoverView(showAddons: $showAddons)
                .navigationDestination(for: CatalogItem.self) { MediaDetailView(item: $0) }
                .navigationDestination(for: CatalogRef.self) { CatalogGridView(ref: $0) }
                .navigationDestination(for: LibraryRoute.self) { _ in PrivateLibraryView() }
                // Discover's "Airing This Week" › See All. Remove the same line from PrivateLibraryView
                // (SwiftUI uses the one closest to the root and logs a warning for the duplicate).
                .navigationDestination(for: TVCalendarRoute.self) { _ in TVCalendarView() }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottomInset) }
        .environment(hub)
        .environment(\.streamBottomInset, bottomInset)
        .fullScreenCover(isPresented: $hub.showPlayer) {
            StreamPlayerView().environment(hub)
        }
        .sheet(isPresented: $showAddons) {
            AddonsManagerView().environment(hub)
        }
        .sheet(item: $hub.posterEditing) { item in
            PosterPickerSheet(item: item).environment(hub)
        }
        .preferredColorScheme(.dark)
        // Restores the Trakt session, starts sync and scrobbling (idempotent).
        .task { await TraktBootstrap.start() }
    }
}
