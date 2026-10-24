//
//  ManifestStore.swift
//  Grim
//
//  Created by rs on 23/10/2026.
//


//
//  ManifestStore.swift
//  Photo Export: loads, atomically saves, and updates export manifests that
//  live next to the ZIP parts in Documents/Exports.
//
//  One manifest per backup "set" (an initial export plus its incremental
//  runs), stored as "<setName>.manifest.json". A manifest is only applied to
//  fetches with the same scope (album + media type).
//
import Foundation

/// Persists export_manifest.json in Application Support (not in Exports, so
/// clearing or moving ZIPs never affects it). One manifest per scope.
actor ManifestStore {

    static let fileName = "export_manifest.json"

    private let fileManager = FileManager.default
    private var cache: ExportManifestFile?

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private var directory: URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PhotoExport", isDirectory: true)
    }
    private var fileURL: URL { directory.appendingPathComponent(Self.fileName) }

    // MARK: Public

    func manifest(for scope: ExportManifest.Scope) -> ExportManifest? {
        load().manifests.first { $0.scope == scope }
    }

    func save(_ manifest: ExportManifest) throws {
        var file = load()
        if let index = file.manifests.firstIndex(where: { $0.scope == manifest.scope }) {
            file.manifests[index] = manifest
        } else {
            file.manifests.append(manifest)
        }
        try write(file)
    }

    /// Forgets what was backed up for `scope`; the next incremental run is a full export.
    func reset(scope: ExportManifest.Scope) throws {
        var file = load()
        file.manifests.removeAll { $0.scope == scope }
        try write(file)
    }

    // MARK: Private

    private func load() -> ExportManifestFile {
        if let cache { return cache }
        let file = readFromDisk()
        cache = file
        return file
    }

    private func readFromDisk() -> ExportManifestFile {
        guard let data = try? Data(contentsOf: fileURL) else { return ExportManifestFile() }
        do {
            return try decoder.decode(ExportManifestFile.self, from: data)
        } catch {
            // Don't silently overwrite an unreadable manifest: set it aside.
            let quarantine = directory.appendingPathComponent(
                "export_manifest.corrupt-\(Int(Date().timeIntervalSince1970)).json"
            )
            try? fileManager.moveItem(at: fileURL, to: quarantine)
            return ExportManifestFile()
        }
    }

    private func write(_ file: ExportManifestFile) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encoder.encode(file)
        // Atomic: a crash mid-save leaves the previous manifest intact.
        try data.write(to: fileURL, options: [.atomic])
        cache = file
    }
}
