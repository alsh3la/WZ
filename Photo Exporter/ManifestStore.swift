//
//  ManifestStore.swift
//  Grim
//
//  Photo Export: persists export_manifest.json in Application Support
//  (not in Exports, so clearing or moving ZIPs never affects it).
//  One manifest per scope (album + media type), saved atomically.
//

import Foundation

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
        guard isReadable else { throw CocoaError(.fileReadNoPermission) }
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
        guard isReadable else { throw CocoaError(.fileReadNoPermission) }
        var file = load()
        file.manifests.removeAll { $0.scope == scope }
        try write(file)
    }

    // MARK: Private

    /// False while the file exists but can't be read; saving then would
    /// replace the real history with a partial one.
    private var isReadable: Bool {
        if cache != nil { return true }
        _ = load()
        return cache != nil
    }

    private func load() -> ExportManifestFile {
        if let cache { return cache }
        let (file, cacheable) = readFromDisk()
        if cacheable { cache = file }
        return file
    }

    private func readFromDisk() -> (ExportManifestFile, cacheable: Bool) {
        guard fileManager.fileExists(atPath: fileURL.path) else { return (ExportManifestFile(), true) }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            // Exists but unreadable right now (e.g. device locked). Don't
            // cache an empty file, or the next save would erase history.
            return (ExportManifestFile(), false)
        }
        do {
            return (try decoder.decode(ExportManifestFile.self, from: data), true)
        } catch {
            // Don't silently overwrite an unreadable manifest: set it aside.
            let quarantine = directory.appendingPathComponent(
                "export_manifest.corrupt-\(Int(Date().timeIntervalSince1970)).json"
            )
            try? fileManager.moveItem(at: fileURL, to: quarantine)
            return (ExportManifestFile(), true)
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
