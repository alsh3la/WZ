//
//  StreamDriveSync.swift
//  Drive sync for stream add-ons and stream Continue Watching (+ favorites, collections, customizations).
//
//  Layout on Drive:  /Sync/Stream Continue Watching/<section>-<deviceID>.json
//    sections: continue, favorites, collections, customizations
//
//  A  StreamLossy decoding      one bad record is dropped instead of failing the whole sync
//  B  Schema version      files written by a newer format are refused, never half-read
//  C  Split sections      one file per section, unchanged sections are not re-uploaded
//  D  Per-device files    each device only writes its own files; other devices' files are
//                         merged locally only after the user approves (alert)
//

import Foundation
import CryptoKit
import SwiftUI
import UIKit

extension Notification.Name {
    /// Posted when stream data worth backing up changed (player closed, add-ons edited, favorites changed).
    static let streamSyncDirty = Notification.Name("StreamSyncDirty")
    /// Posted after Drive sync added add-ons, so an open Add-ons screen reloads its list.
    static let streamAddonsImported = Notification.Name("StreamAddonsImported")
}

// MARK: - A. StreamLossy decoding

struct StreamLossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension KeyedDecodingContainer {
    /// nil when the key is missing or not an array; otherwise only the records that decode.
    func lossyArray<T: Decodable>(_ key: Key) -> [T]? {
        guard contains(key), let raw = try? decode([StreamLossy<T>].self, forKey: key) else { return nil }
        return raw.compactMap(\.value)
    }

    func lossyDict<T: Decodable>(_ key: Key) -> [String: T]? {
        guard contains(key), let raw = try? decode([String: StreamLossy<T>].self, forKey: key) else { return nil }
        return raw.compactMapValues(\.value)
    }
}

// MARK: - B. Schema + device identity

enum StreamSync {
    /// Bump when the file format changes in a way old builds can't read.
    static let schema = 3
}

@MainActor
enum StreamDevice {
    private static let key = "StreamSync.deviceID"
    static var id: String {
        if let s = UserDefaults.standard.string(forKey: key) { return s }
        let s = UUID().uuidString.lowercased()
        UserDefaults.standard.set(s, forKey: key)
        return s
    }
    static var name: String { UIDevice.current.name }
}

// MARK: - C. Sections

enum StreamSection: String, CaseIterable {
    case continueWatching = "continue"
    case favorites, collections, customizations

    var label: String {
        switch self {
        case .continueWatching: return "Continue Watching"
        case .favorites: return "Favorites"
        case .collections: return "Collections"
        case .customizations: return "Customizations"
        }
    }
}

/// Every syncable field. Each is optional so any file (or the legacy single file) loads.
struct StreamBundle: Codable {
    var entries: [ContinueEntry]?
    var progress: [String: ProgressStore.Entry]?
    var favorites: [FavoriteEntry]?
    var collections: [LibraryCollection]?
    var posters: [PosterOverrideEntry]?
    var backdrops: [BackdropOverrideEntry]?
    var seasonLayouts: [SeasonLayoutEntry]?
    var thumbnailSources: [TMDBOverrideEntry]?
    var infoSources: [OMDBOverrideEntry]?
    var plugins: [PluginLink]?
    var tvmazeMatches: [TVMazeOverrideEntry]?
    var linkedSources: [LinkedSourceEntry]?

    enum CodingKeys: String, CodingKey {
        case entries, progress, favorites, collections, posters, backdrops
        case seasonLayouts, thumbnailSources, infoSources, plugins, tvmazeMatches, linkedSources
    }
}

extension StreamBundle {
    // In an extension so the memberwise init survives.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = c.lossyArray(.entries)
        progress = c.lossyDict(.progress)
        favorites = c.lossyArray(.favorites)
        collections = c.lossyArray(.collections)
        posters = c.lossyArray(.posters)
        backdrops = c.lossyArray(.backdrops)
        seasonLayouts = c.lossyArray(.seasonLayouts)
        thumbnailSources = c.lossyArray(.thumbnailSources)
        infoSources = c.lossyArray(.infoSources)
        plugins = c.lossyArray(.plugins)
        tvmazeMatches = c.lossyArray(.tvmazeMatches)
        linkedSources = c.lossyArray(.linkedSources)
    }

    var isEmpty: Bool {
        (entries ?? []).isEmpty && (progress ?? [:]).isEmpty && (favorites ?? []).isEmpty
            && (collections ?? []).isEmpty && (posters ?? []).isEmpty && (backdrops ?? []).isEmpty
            && (seasonLayouts ?? []).isEmpty && (thumbnailSources ?? []).isEmpty
            && (infoSources ?? []).isEmpty && (plugins ?? []).isEmpty && (tvmazeMatches ?? []).isEmpty
            && (linkedSources ?? []).isEmpty
    }

    /// Only the fields that belong to one section.
    func slice(_ s: StreamSection) -> StreamBundle {
        var b = StreamBundle()
        switch s {
        case .continueWatching:
            b.entries = entries; b.progress = progress
        case .favorites:
            b.favorites = favorites
        case .collections:
            b.collections = collections
        case .customizations:
            b.posters = posters; b.backdrops = backdrops; b.seasonLayouts = seasonLayouts
            b.thumbnailSources = thumbnailSources; b.infoSources = infoSources
            b.plugins = plugins; b.tvmazeMatches = tvmazeMatches; b.linkedSources = linkedSources
        }
        return b
    }
}

struct StreamEnvelope: Codable {
    var schema: Int
    var deviceID: String
    var deviceName: String
    var updatedAt: Date
    var bundle: StreamBundle
}

/// Decoded first, so a newer schema is detected before touching the payload.
private struct StreamHeader: Decodable {
    var schema: Int
}

// MARK: - D. Approval of other devices' data

struct StreamPendingChange: Identifiable {
    struct Item {
        let section: StreamSection?      // nil = legacy single file
        let bundle: StreamBundle
        let fileName: String
        let modified: String
    }
    let id = UUID()
    let deviceID: String
    let deviceName: String
    var updatedAt: Date
    var items: [Item]

    var summary: String {
        items.map { $0.section?.label ?? "everything (older app version)" }.joined(separator: ", ")
    }
}

@MainActor
final class StreamSyncCoordinator: ObservableObject {
    static let shared = StreamSyncCoordinator()

    /// The change the alert is currently asking about.
    @Published private(set) var current: StreamPendingChange?

    private var queue: [StreamPendingChange] = []
    private let seenKey = "StreamSync.seen"          // fileName -> Drive modifiedTime already decided
    private let trustKey = "StreamSync.trustedDevices"

    private var trusted: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: trustKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: trustKey) }
    }

    func untrustAllDevices() { trusted = [] }

    func hasSeen(_ name: String, _ modified: String) -> Bool {
        (UserDefaults.standard.dictionary(forKey: seenKey) as? [String: String])?[name] == modified
    }

    private func markSeen(_ p: StreamPendingChange) {
        var d = (UserDefaults.standard.dictionary(forKey: seenKey) as? [String: String]) ?? [:]
        for i in p.items { d[i.fileName] = i.modified }
        UserDefaults.standard.set(d, forKey: seenKey)
    }

    func enqueue(_ p: StreamPendingChange) {
        if trusted.contains(p.deviceID) { apply(p); return }
        if current?.deviceID == p.deviceID { return }
        queue.removeAll { $0.deviceID == p.deviceID }
        queue.append(p)
        advance()
    }

    func approveCurrent(trustDevice: Bool = false) {
        guard let p = current else { return }
        if trustDevice { trusted.insert(p.deviceID) }
        apply(p)
        finish()
    }

    func skipCurrent() {
        guard let p = current else { return }
        markSeen(p)
        finish()
    }

    private func apply(_ p: StreamPendingChange) {
        for item in p.items { StreamDriveSync.apply(item.bundle) }
        StreamDriveSync.finishMerge()
        markSeen(p)
    }

    private func advance() {
        guard current == nil, !queue.isEmpty else { return }
        current = queue.removeFirst()
    }

    private func finish() {
        current = nil
        // Back-to-back alerts need a beat to re-present.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.advance() }
    }
}

struct StreamSyncApprovalModifier: ViewModifier {
    @ObservedObject private var coordinator = StreamSyncCoordinator.shared

    func body(content: Content) -> some View {
        content.alert(
            "Data from \(coordinator.current?.deviceName ?? "another device")",
            isPresented: Binding(get: { coordinator.current != nil }, set: { _ in }),   // buttons only
            presenting: coordinator.current
        ) { _ in
            Button("Merge") { coordinator.approveCurrent() }
            Button("Always Allow This Device") { coordinator.approveCurrent(trustDevice: true) }
            Button("Skip", role: .cancel) { coordinator.skipCurrent() }
        } message: { p in
            Text("\(p.deviceName) uploaded newer \(p.summary) (\(p.updatedAt.formatted(date: .abbreviated, time: .shortened))). Merge it into this device? Nothing here is deleted, but items you removed on this device may reappear.")
        }
    }
}

extension View {
    /// Attach once near the app root (and/or on DriveSyncView) so background syncs can ask.
    func streamSyncApprovalAlert() -> some View { modifier(StreamSyncApprovalModifier()) }
}

// MARK: - Drive helper

extension GoogleDriveAPI {
    static func fileData(id: String) async throws -> Data {
        var c = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(id)")!
        c.queryItems = [.init(name: "alt", value: "media"),
                        .init(name: "supportsAllDrives", value: "true")]
        let (data, resp) = try await URLSession.shared.data(for: try await request(c.url!))
        try check(resp, data: data)
        return data
    }
}

// MARK: - Sync

@MainActor
enum StreamDriveSync {

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }
    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private static let legacyFileName = "stream-continue.json"

    // MARK: Local snapshot / merge

    static func currentBundle() -> StreamBundle {
        let hub = StreamingHub.shared
        // Plugins live in GrimStore now (the old UserDefaults copy is no longer updated).
        let plugins = GrimStore.shared.load([PluginLink].self, .plugins) ?? []
        return StreamBundle(
            // Cards synthesized from Trakt stay local: each device builds them from its own Trakt account.
            entries: hub.history.entries.filter { $0.addonID != TraktSyncManager.syntheticAddonID },
            progress: hub.engine.progress.snapshot(),
            favorites: hub.favorites.snapshot(),
            collections: hub.collections.snapshot(),
            posters: hub.posters.snapshot(),
            backdrops: hub.backdrops.snapshot(),
            seasonLayouts: SeasonLayoutStore.shared.snapshot(),
            thumbnailSources: TMDBStore.shared.snapshotOverrides(),
            infoSources: OMDBStore.shared.snapshotOverrides(),
            plugins: plugins,
            tvmazeMatches: TVMazeStore.shared.snapshotPins(),
            linkedSources: hub.links.snapshot()
        )
    }

    /// Merges one bundle into local stores. Call `finishMerge()` after the last one.
    static func apply(_ b: StreamBundle) {
        let hub = StreamingHub.shared
        if let p = b.progress { hub.engine.progress.merge(p) }
        if let e = b.entries {
            hub.history.merge(e.filter { $0.addonID != TraktSyncManager.syntheticAddonID })
        }
        if let v = b.favorites { hub.favorites.merge(v) }
        if let v = b.collections { hub.collections.merge(v) }
        if let v = b.posters { hub.posters.merge(v) }
        if let v = b.backdrops { hub.backdrops.merge(v) }
        if let v = b.seasonLayouts { SeasonLayoutStore.shared.merge(v) }
        if let v = b.thumbnailSources { TMDBStore.shared.mergeOverrides(v) }
        if let v = b.infoSources { OMDBStore.shared.mergeOverrides(v) }
        if let v = b.tvmazeMatches { TVMazeStore.shared.mergePins(v) }
        if let v = b.linkedSources { hub.links.merge(v) }
        if let plugins = b.plugins, !plugins.isEmpty {
            Task {
                if await QrmziClient.shared.mergePlugins(plugins) > 0 {
                    NotificationCenter.default.post(name: .streamAddonsImported, object: nil)
                }
            }
        }
    }

    static func finishMerge() {
        StreamingHub.shared.didSync(addons: false)
        Task { await StreamingHub.shared.reapplyAddonMoves() }   // the other device may still use an add-on's old link
    }

    // MARK: Push (own files only)

    static func pushContinue(folder: String) async throws {
        let full = currentBundle()
        var nonEmpty = 0

        for s in StreamSection.allCases {
            let slice = full.slice(s)
            guard !slice.isEmpty else { continue }
            nonEmpty += 1

            // Skip sections that haven't changed since the last upload from this device.
            let digest = SHA256.hash(data: try encoder.encode(slice)).map { String(format: "%02x", $0) }.joined()
            let hashKey = "StreamSync.pushed.\(s.rawValue)"
            if UserDefaults.standard.string(forKey: hashKey) == digest { continue }

            let env = StreamEnvelope(schema: StreamSync.schema,
                                     deviceID: StreamDevice.id,
                                     deviceName: StreamDevice.name,
                                     updatedAt: Date(),
                                     bundle: slice)
            try await GoogleDriveAPI.putFile(name: "\(s.rawValue)-\(StreamDevice.id).json",
                                             data: try encoder.encode(env),
                                             mime: "application/json",
                                             parent: folder)
            UserDefaults.standard.set(digest, forKey: hashKey)
        }

        if nonEmpty == 0 { throw DriveSyncError.nothingToUpload(DriveSyncTarget.streamContinue.title) }
    }

    /// Forgets what was last uploaded, so the next push re-uploads every section.
    static func resetPushState() {
        for s in StreamSection.allCases {
            UserDefaults.standard.removeObject(forKey: "StreamSync.pushed.\(s.rawValue)")
        }
    }

    // MARK: Pull (other devices' files -> approval queue)

    /// `force` ignores "already decided" state (manual Download).
    static func pullContinue(folder: String, force: Bool) async throws {
        let me = StreamDevice.id
        let files = try await GoogleDriveAPI.list(parent: folder).filter { !$0.isFolder }
        let coordinator = StreamSyncCoordinator.shared

        var byDevice: [String: StreamPendingChange] = [:]
        var foundOther = false
        var tooNew = false

        for f in files {
            let modified = f.modifiedTime ?? ""
            let isLegacy = f.name == legacyFileName
            let parsed = isLegacy ? nil : parseName(f.name)
            guard isLegacy || (parsed != nil && parsed!.device != me) else { continue }
            foundOther = true
            if !force && coordinator.hasSeen(f.name, modified) { continue }

            let data = try await GoogleDriveAPI.fileData(id: f.id)

            let bundle: StreamBundle
            let deviceID: String, deviceName: String, updatedAt: Date
            if isLegacy {
                guard let b = try? decoder.decode(StreamBundle.self, from: data) else { continue }
                bundle = b; deviceID = "legacy"; deviceName = "Older app version"
                updatedAt = Date()
            } else {
                guard let header = try? decoder.decode(StreamHeader.self, from: data) else { continue }
                if header.schema > StreamSync.schema { tooNew = true; continue }   // B
                guard let env = try? decoder.decode(StreamEnvelope.self, from: data) else { continue }
                bundle = env.bundle; deviceID = env.deviceID; deviceName = env.deviceName
                updatedAt = env.updatedAt
            }
            if bundle.isEmpty { continue }

            let item = StreamPendingChange.Item(section: parsed?.section, bundle: bundle,
                                                fileName: f.name, modified: modified)
            if var existing = byDevice[deviceID] {
                existing.items.append(item)
                existing.updatedAt = max(existing.updatedAt, updatedAt)
                byDevice[deviceID] = existing
            } else {
                byDevice[deviceID] = StreamPendingChange(deviceID: deviceID, deviceName: deviceName,
                                                         updatedAt: updatedAt, items: [item])
            }
        }

        for p in byDevice.values.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            coordinator.enqueue(p)
        }

        if !foundOther {
            throw DriveSyncError.nothingOnDrive(DriveSyncTarget.streamContinue.title)
        }
        if tooNew && byDevice.isEmpty {
            throw GoogleAuthError.server("Another device uses a newer sync format. Update the app on this device.")
        }
    }

    /// "favorites-<deviceID>.json" -> (.favorites, deviceID)
    private static func parseName(_ name: String) -> (section: StreamSection, device: String)? {
        guard name.hasSuffix(".json"), let dash = name.firstIndex(of: "-") else { return nil }
        guard let section = StreamSection(rawValue: String(name[..<dash])) else { return nil }
        let device = String(name[name.index(after: dash)...].dropLast(".json".count))
        return device.isEmpty ? nil : (section, device)
    }

    // MARK: Add-ons (unchanged)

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
