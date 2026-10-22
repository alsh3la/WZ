//
//  StreamDriveSync.swift
//  Drive sync payloads for the streaming add-ons and stream Continue Watching
//  (which also carries the Private Library favorites, collections, custom posters, season layouts, thumbnail IMDb pins and OMDB sources).
//  Wired into DriveSyncTarget (.streamAddons / .streamContinue) in DriveSyncTarget.swift.
//

import Foundation

extension Notification.Name {
    /// Posted when stream data worth backing up changed (player closed, add-ons edited, favorites changed).
    static let streamSyncDirty = Notification.Name("StreamSyncDirty")
    /// Posted after Drive sync added add-ons, so an open Add-ons screen reloads its list.
    static let streamAddonsImported = Notification.Name("StreamAddonsImported")
}

/// Continue Watching entries plus the watch progress they point at, so the progress bar
/// and resume position follow the entries to another device. Also carries the Private
/// Library favorites; `favorites` is optional so files uploaded before it existed still load.
struct StreamContinueBundle: Codable {
    var entries: [ContinueEntry]
    var progress: [String: ProgressStore.Entry]
    var favorites: [FavoriteEntry]?
    /// Custom Library collections; optional so files uploaded before it existed still load.
    var collections: [LibraryCollection]?
    /// Custom posters; optional so files uploaded before it existed still load.
    var posters: [PosterOverrideEntry]?
    /// Season layouts (e.g. 29, 31); optional so files uploaded before it existed still load.
    var seasonLayouts: [SeasonLayoutEntry]?
    /// Thumbnail IMDb ID pins (Thumbnails → From IMDb ID…); optional so older files still load.
    var thumbnailSources: [TMDBOverrideEntry]?
    /// Manual OMDB sources (Edit Source → IMDb ID); optional so older files still load.
    var infoSources: [OMDBOverrideEntry]?
    /// Plugins (Add-ons → Plugins); optional so older files still load.
    var plugins: [PluginLink]?
}

@MainActor
enum StreamDriveSync {

    // MARK: Continue Watching + Favorites

    static func exportContinue() throws -> Data {
        let hub = StreamingHub.shared
        let plugins = UserDefaults.standard.data(forKey: QrmziClient.pluginKey)
            .flatMap { try? JSONDecoder().decode([PluginLink].self, from: $0) } ?? []
        let bundle = StreamContinueBundle(
            entries: hub.history.entries,
            progress: hub.engine.progress.snapshot(),
            favorites: hub.favorites.snapshot(),
            collections: hub.collections.snapshot(),
            posters: hub.posters.snapshot(),
            seasonLayouts: SeasonLayoutStore.shared.snapshot(),
            thumbnailSources: TMDBStore.shared.snapshotOverrides(),
            infoSources: OMDBStore.shared.snapshotOverrides(),
            plugins: plugins
        )
        guard !bundle.entries.isEmpty || !bundle.progress.isEmpty || !(bundle.favorites ?? []).isEmpty || !(bundle.collections ?? []).isEmpty || !(bundle.posters ?? []).isEmpty || !(bundle.seasonLayouts ?? []).isEmpty || !(bundle.thumbnailSources ?? []).isEmpty || !(bundle.infoSources ?? []).isEmpty || !plugins.isEmpty else {
            throw DriveSyncError.nothingToUpload(DriveSyncTarget.streamContinue.title)
        }
        return try JSONEncoder().encode(bundle)
    }

    static func mergeContinue(_ data: Data) throws {
        let bundle = try JSONDecoder().decode(StreamContinueBundle.self, from: data)
        let hub = StreamingHub.shared
        hub.engine.progress.merge(bundle.progress)
        hub.history.merge(bundle.entries)
        if let favorites = bundle.favorites { hub.favorites.merge(favorites) }
        if let collections = bundle.collections { hub.collections.merge(collections) }
        if let posters = bundle.posters { hub.posters.merge(posters) }
        if let layouts = bundle.seasonLayouts { SeasonLayoutStore.shared.merge(layouts) }
        if let sources = bundle.thumbnailSources { TMDBStore.shared.mergeOverrides(sources) }
        if let sources = bundle.infoSources { OMDBStore.shared.mergeOverrides(sources) }
        if let plugins = bundle.plugins, !plugins.isEmpty {
            Task {
                if await QrmziClient.shared.mergePlugins(plugins) > 0 {
                    NotificationCenter.default.post(name: .streamAddonsImported, object: nil)   // open Add-ons screen reloads
                }
            }
        }
        hub.didSync(addons: false)
    }

    // MARK: Add-ons

    static func exportAddons() async throws -> Data {
        try await QrmziClient.shared.exportAddons()
    }

    static func mergeAddons(_ data: Data) async throws {
        let added = try await QrmziClient.shared.mergeAddons(from: data)
        notes[.streamAddons] = added == 0 ? "Already up to date" : "Imported \(added) add-on\(added == 1 ? "" : "s")"
        if added > 0 {
            StreamingHub.shared.didSync(addons: true)
            NotificationCenter.default.post(name: .streamAddonsImported, object: nil)
        }
    }

    // MARK: Result notes (shown in the Drive Sync list)

    private static var notes: [DriveSyncTarget: String] = [:]

    static func takeNote(_ target: DriveSyncTarget) -> String? {
        defer { notes[target] = nil }
        return notes[target]
    }
}
