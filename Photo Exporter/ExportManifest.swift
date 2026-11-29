//
//  ExportManifest.swift
//  Grim
//
//  Photo Export: what has been backed up for one scope (album + media type).
//

import Foundation

struct ExportManifest: Codable, Identifiable {

    enum ItemStatus: String, Codable {
        case current
        case superseded
        case deletedFromLibrary
    }

    /// What a manifest covers. Only compared against fetches with the same
    /// album and media-type filter, otherwise assets outside the filter
    /// would look "deleted".
    struct Scope: Codable, Hashable {
        var albumID: String
        var mediaType: String
    }

    struct Run: Codable, Identifiable {
        var id: String
        var date: Date
        /// Informational only. Nothing checks these files exist.
        var partFileNames: [String]
        var itemCount: Int
        /// nil in manifests written before this field existed.
        var completed: Bool?
    }

    /// One exported asset, keyed by PHAsset.localIdentifier in `items`.
    struct Item: Codable {
        var assetID: String
        var modDate: Date?
        /// Size of the primary file (the edited render for edited assets).
        var size: Int64
        var entryName: String
        var runID: String
        /// Informational only (which part held it when exported).
        var partFileName: String
        var status: ItemStatus
        /// Extra entries for the same asset, e.g. the unedited original.
        var extraEntryNames: [String]?
        /// Whether the exported primary file was an edited render.
        /// nil for items written by older versions (they exported originals).
        var hasEdits: Bool?
    }

    var schemaVersion: Int = 3
    let scope: Scope
    let createdAt: Date
    var runs: [Run] = []
    var items: [String: Item] = [:]
    /// Older versions of assets that were re-exported after being edited.
    var superseded: [Item] = []

    var id: String { "\(scope.albumID)|\(scope.mediaType)" }
    var lastBackupDate: Date? { runs.map(\.date).max() }
    var backedUpCount: Int { items.values.filter { $0.status == .current }.count }

    init(scope: Scope, createdAt: Date) {
        self.scope = scope
        self.createdAt = createdAt
    }

    // Tolerant decoding: a missing key falls back to its default instead of
    // failing the whole file (which would quarantine the user's history).
    enum CodingKeys: String, CodingKey {
        case schemaVersion, scope, createdAt, runs, items, superseded
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        scope = try c.decode(Scope.self, forKey: .scope)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        runs = try c.decodeIfPresent([Run].self, forKey: .runs) ?? []
        items = try c.decodeIfPresent([String: Item].self, forKey: .items) ?? [:]
        superseded = try c.decodeIfPresent([Item].self, forKey: .superseded) ?? []
    }

    // MARK: Mutation

    mutating func record(_ item: Item) {
        if var previous = items[item.assetID] {
            previous.status = .superseded
            superseded.append(previous)
        }
        items[item.assetID] = item
    }

    mutating func upsertRun(_ run: Run) {
        if let index = runs.firstIndex(where: { $0.id == run.id }) {
            runs[index] = run
        } else {
            runs.append(run)
        }
    }

    /// Keeps the manifest record; only flags that the library no longer has it.
    mutating func markDeleted(assetIDs: [String]) {
        for id in assetIDs where items[id]?.status == .current {
            items[id]?.status = .deletedFromLibrary
        }
    }

    /// Asset came back to the library unchanged: it's current again.
    mutating func markRestored(assetIDs: [String]) {
        for id in assetIDs where items[id]?.status == .deletedFromLibrary {
            items[id]?.status = .current
        }
    }

    /// The asset's modification date moved but its content didn't (favorited,
    /// added to an album, iCloud sync...). Store the new date so it isn't
    /// checked again next time.
    mutating func touch(_ updates: [String: Date]) {
        for (id, date) in updates {
            items[id]?.modDate = date
        }
    }

    /// Takes this run's records for `assetIDs` back out (their part failed
    /// verification or was deleted unshared), restoring any older version.
    /// Returns how many were reverted. A retried export may reuse the same
    /// entry name, which is fine: the retry replaces a damaged or deleted copy.
    @discardableResult
    mutating func revert(assetIDs: Set<String>, runID: String) -> Int {
        var count = 0
        for id in assetIDs {
            guard let item = items[id], item.runID == runID else { continue }
            if let index = superseded.lastIndex(where: { $0.assetID == id }) {
                var previous = superseded.remove(at: index)
                previous.status = .current
                items[id] = previous
            } else {
                items[id] = nil
            }
            count += 1
        }
        return count
    }

    // MARK: Queries

    /// Every entry name ever used, so entry names stay unique across patches
    /// (an edited photo never overwrites its older version when patches are
    /// extracted into one folder).
    func allEntryNames() -> Set<String> {
        var names = Set<String>()
        for item in items.values {
            names.insert(item.entryName)
            names.formUnion(item.extraEntryNames ?? [])
        }
        for item in superseded {
            names.insert(item.entryName)
            names.formUnion(item.extraEntryNames ?? [])
        }
        return names
    }
}

/// On-disk shape of export_manifest.json.
struct ExportManifestFile: Codable {
    var schemaVersion: Int = 1
    var manifests: [ExportManifest] = []
}
