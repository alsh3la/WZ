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
    }

    /// One exported resource, keyed by PHAsset.localIdentifier in `items`.
    struct Item: Codable {
        var assetID: String
        var modDate: Date?
        var size: Int64
        var entryName: String
        var runID: String
        /// Informational only (which patch ZIP held it when exported).
        var partFileName: String
        var status: ItemStatus
    }

    var schemaVersion: Int = 2
    let scope: Scope
    let createdAt: Date
    var runs: [Run] = []
    var items: [String: Item] = [:]
    /// Older versions of assets that were re-exported after being edited.
    var superseded: [Item] = []

    var id: String { "\(scope.albumID)|\(scope.mediaType)" }
    var lastBackupDate: Date? { runs.map(\.date).max() }

    init(scope: Scope, createdAt: Date) {
        self.scope = scope
        self.createdAt = createdAt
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

    // MARK: Queries

    /// Every entry name ever used, so entry names stay unique across patches
    /// (an edited photo never overwrites its older version when patches are
    /// extracted into one folder).
    func allEntryNames() -> Set<String> {
        var names = Set(items.values.map(\.entryName))
        names.formUnion(superseded.map(\.entryName))
        return names
    }
}

/// On-disk shape of export_manifest.json.
struct ExportManifestFile: Codable {
    var schemaVersion: Int = 1
    var manifests: [ExportManifest] = []
}
