//
//  PlaygroundStore.swift
//  Addon Playground — Stage 1
//
//  Disk persistence under Application Support/Playground:
//      sessions/<uuid>.json   recording sessions (metadata + exchanges, bodies by reference)
//      drafts/<uuid>.json     recipe drafts (pinned steps)
//      recipes/<uuid>.json    recipes being built / finished (Stage 2+)
//      bodies/<sha256>.txt    response / snapshot bodies, content-addressed (deduplicated)
//
//  Recordings contain cookies and tokens, so the folder is excluded from
//  iCloud / iTunes backups.
//

import Foundation
import CryptoKit

final class PlaygroundStore: @unchecked Sendable {

    static let shared = PlaygroundStore()

    let root: URL
    private var sessionsDir: URL { root.appendingPathComponent("sessions", isDirectory: true) }
    private var draftsDir: URL   { root.appendingPathComponent("drafts", isDirectory: true) }
    private var bodiesDir: URL   { root.appendingPathComponent("bodies", isDirectory: true) }
    private var recipesDir: URL  { root.appendingPathComponent("recipes", isDirectory: true) }

    /// All writes are serialized here, off the main thread.
    private let io = DispatchQueue(label: "playground.store.io", qos: .utility)

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var root = base.appendingPathComponent("Playground", isDirectory: true)
        let fm = FileManager.default
        for dir in [root,
                    root.appendingPathComponent("sessions", isDirectory: true),
                    root.appendingPathComponent("drafts", isDirectory: true),
                    root.appendingPathComponent("recipes", isDirectory: true),
                    root.appendingPathComponent("bodies", isDirectory: true)] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
        self.root = root
    }

    // MARK: Bodies

    /// Stores `text` and returns its file name immediately; the write happens in the background.
    func storeBody(_ text: String) -> String {
        let name = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() + ".txt"
        let url = bodiesDir.appendingPathComponent(name)
        io.async {
            guard !FileManager.default.fileExists(atPath: url.path) else { return }
            try? text.data(using: .utf8)?.write(to: url, options: .atomic)
        }
        return name
    }

    func loadBody(_ ref: String) -> String? {
        // Make sure a just-queued write has landed before reading.
        io.sync {}
        guard !ref.contains("/") else { return nil }
        return try? String(contentsOf: bodiesDir.appendingPathComponent(ref), encoding: .utf8)
    }

    // MARK: Sessions

    func save(_ session: RecordingSession) {
        guard let data = try? encoder.encode(session) else { return }
        let url = sessionsDir.appendingPathComponent("\(session.id.uuidString).json")
        io.async { try? data.write(to: url, options: .atomic) }
    }

    func loadSessions() -> [RecordingSession] {
        io.sync {}
        return load(RecordingSession.self, from: sessionsDir).sorted { $0.created > $1.created }
    }

    func deleteSession(_ id: UUID) {
        let url = sessionsDir.appendingPathComponent("\(id.uuidString).json")
        io.async { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Drafts

    func save(_ draft: RecipeDraft) {
        guard let data = try? encoder.encode(draft) else { return }
        let url = draftsDir.appendingPathComponent("\(draft.id.uuidString).json")
        io.async { try? data.write(to: url, options: .atomic) }
    }

    func loadDrafts() -> [RecipeDraft] {
        io.sync {}
        return load(RecipeDraft.self, from: draftsDir).sorted { $0.updated > $1.updated }
    }

    func deleteDraft(_ id: UUID) {
        let url = draftsDir.appendingPathComponent("\(id.uuidString).json")
        io.async { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Recipes

    func save(_ recipe: Recipe) {
        guard let data = try? encoder.encode(recipe) else { return }
        let url = recipesDir.appendingPathComponent("\(recipe.id.uuidString).json")
        io.async { try? data.write(to: url, options: .atomic) }
    }

    func loadRecipes() -> [Recipe] {
        io.sync {}
        return load(Recipe.self, from: recipesDir).sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    func loadRecipe(_ id: UUID) -> Recipe? {
        io.sync {}
        let url = recipesDir.appendingPathComponent("\(id.uuidString).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(Recipe.self, from: data)
    }

    func deleteRecipe(_ id: UUID) {
        let url = recipesDir.appendingPathComponent("\(id.uuidString).json")
        io.async { try? FileManager.default.removeItem(at: url) }
    }

    /// Blocks until queued writes are on disk (call when backgrounding).
    func flush() { io.sync {} }

    // MARK: Private

    private func load<T: Decodable>(_ type: T.Type, from dir: URL) -> [T] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(T.self, from: data)
        }
    }
}
