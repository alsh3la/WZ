//
//  StreamContinueBundle.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  StreamDriveSync.swift
//  Drive sync payloads for the streaming add-ons and stream Continue Watching.
//  Wired into DriveSyncTarget (.streamAddons / .streamContinue) in DriveSyncTarget.swift.
//

import Foundation

extension Notification.Name {
    /// Posted when stream data worth backing up changed (player closed, add-ons edited).
    static let streamSyncDirty = Notification.Name("StreamSyncDirty")
}

/// Continue Watching entries plus the watch progress they point at, so the progress bar
/// and resume position follow the entries to another device.
struct StreamContinueBundle: Codable {
    var entries: [ContinueEntry]
    var progress: [String: ProgressStore.Entry]
}

@MainActor
enum StreamDriveSync {

    // MARK: Continue Watching

    static func exportContinue() throws -> Data {
        let hub = StreamingHub.shared
        let bundle = StreamContinueBundle(entries: hub.history.entries, progress: hub.engine.progress.snapshot())
        guard !bundle.entries.isEmpty || !bundle.progress.isEmpty else {
            throw DriveSyncError.nothingToUpload(DriveSyncTarget.streamContinue.title)
        }
        return try JSONEncoder().encode(bundle)
    }

    static func mergeContinue(_ data: Data) throws {
        let bundle = try JSONDecoder().decode(StreamContinueBundle.self, from: data)
        let hub = StreamingHub.shared
        hub.engine.progress.merge(bundle.progress)
        hub.history.merge(bundle.entries)
        hub.didSync(addons: false)
    }

    // MARK: Add-ons

    static func exportAddons() async throws -> Data {
        try await QrmziClient.shared.exportAddons()
    }

    static func mergeAddons(_ data: Data) async throws {
        let changed = try await QrmziClient.shared.mergeAddons(from: data)
        if changed { StreamingHub.shared.didSync(addons: true) }
    }
}