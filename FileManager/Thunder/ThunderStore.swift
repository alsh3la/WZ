//
//  ThunderStore.swift
//  Atomic, versioned JSON persistence for rules + settings (Application Support/Thunder/rules.json),
//  with migrations, and export / import of rules as .thunder files.
//
//  Schema history:
//   0 — a bare JSON array of rules (early builds)
//   1 — { schemaVersion, rules, settings }
//

import Foundation
import UniformTypeIdentifiers

nonisolated struct ThunderDocument: Codable, Hashable, Sendable {
    static let currentVersion = 1

    var schemaVersion: Int = ThunderDocument.currentVersion
    var rules: [ThunderRule] = []
    var settings: ThunderSettings = ThunderSettings()
    /// Last time each scheduled rule ran (rule id → date).
    var scheduleLog: [UUID: Date] = [:]

    init(rules: [ThunderRule] = [], settings: ThunderSettings = ThunderSettings()) {
        self.rules = rules
        self.settings = settings
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, rules, settings, scheduleLog }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        rules = try c.decodeIfPresent([ThunderRule].self, forKey: .rules) ?? []
        settings = try c.decodeIfPresent(ThunderSettings.self, forKey: .settings) ?? ThunderSettings()
        scheduleLog = try c.decodeIfPresent([UUID: Date].self, forKey: .scheduleLog) ?? [:]
    }
}

/// What a .thunder file contains.
nonisolated struct ThunderExport: Codable, Hashable, Sendable {
    var schemaVersion: Int = ThunderDocument.currentVersion
    var exported: Date = Date()
    var rules: [ThunderRule]
}

nonisolated enum ThunderMigrations {
    private nonisolated struct Header: Decodable { var schemaVersion: Int? }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    /// Decodes any known schema and upgrades it to the current one.
    static func document(from data: Data) throws -> ThunderDocument {
        let d = decoder()
        if let legacy = try? d.decode([ThunderRule].self, from: data) {
            ThunderLog.store.notice("Migrating rules from schema 0")
            return ThunderDocument(rules: legacy)
        }
        let version = (try? d.decode(Header.self, from: data))?.schemaVersion ?? 1
        guard version <= ThunderDocument.currentVersion else {
            throw ThunderError.decode("These rules were saved by a newer version of the app (schema \(version)).")
        }
        do {
            var doc = try d.decode(ThunderDocument.self, from: data)
            doc.schemaVersion = ThunderDocument.currentVersion
            return doc
        } catch {
            throw ThunderError.decode(error.localizedDescription)
        }
    }

    static func rules(fromExport data: Data) throws -> [ThunderRule] {
        let d = decoder()
        if let e = try? d.decode(ThunderExport.self, from: data) {
            guard e.schemaVersion <= ThunderDocument.currentVersion else {
                throw ThunderError.decode("This .thunder file needs a newer version of the app.")
            }
            return e.rules
        }
        return try document(from: data).rules
    }
}

nonisolated extension UTType {
    /// Declare in Info.plist (UTExportedTypeDeclarations) as conforming to public.json.
    static var thunderRules: UTType {
        UTType(exportedAs: "\(Bundle.main.bundleIdentifier ?? "com.rs.grim").thunder", conformingTo: .json)
    }
}

actor ThunderStore {
    nonisolated static let shared = ThunderStore()

    let fileURL: URL
    private var doc = ThunderDocument()
    private var loaded = false

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? ThunderPaths.support.appendingPathComponent("rules.json")
    }

    // MARK: Load / save

    func load() -> ThunderDocument {
        if loaded { return doc }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL) else { return doc }
        do {
            doc = try ThunderMigrations.document(from: data)
        } catch {
            let backup = fileURL.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: fileURL, to: backup)
            ThunderLog.store.error("rules.json unreadable, backed up: \(error.localizedDescription, privacy: .public)")
        }
        return doc
    }

    private func save() throws {
        do { try ThunderMigrations.encoder().encode(doc).write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        catch { throw ThunderError.journal(error.localizedDescription) }
    }

    // MARK: Rules

    func rules() -> [ThunderRule] { load().rules }

    func rule(_ id: UUID) -> ThunderRule? { load().rules.first { $0.id == id } }

    func settings() -> ThunderSettings { load().settings }

    func upsert(_ rule: ThunderRule) throws {
        _ = load()
        var r = rule
        r.modified = Date()
        if let i = doc.rules.firstIndex(where: { $0.id == r.id }) { doc.rules[i] = r }
        else { doc.rules.append(r) }
        try save()
    }

    func delete(_ ids: [UUID]) throws {
        _ = load()
        doc.rules.removeAll { ids.contains($0.id) }
        for id in ids { doc.scheduleLog[id] = nil }
        try save()
    }

    func reorder(_ ids: [UUID]) throws {
        _ = load()
        let byID = Dictionary(doc.rules.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var next = ids.compactMap { byID[$0] }
        next += doc.rules.filter { !ids.contains($0.id) }
        doc.rules = next
        try save()
    }

    func setSettings(_ s: ThunderSettings) throws {
        _ = load()
        doc.settings = s
        try save()
    }

    /// After a confirmed run: the rule may now be automated, and its last-run date is set.
    func markRan(_ ids: [UUID], at date: Date = Date()) throws {
        _ = load()
        for i in doc.rules.indices where ids.contains(doc.rules[i].id) {
            doc.rules[i].hasRunOnce = true
            doc.rules[i].lastRun = date
            doc.scheduleLog[doc.rules[i].id] = date
        }
        try save()
    }

    func lastScheduledRun(_ id: UUID) -> Date? { load().scheduleLog[id] }

    // MARK: Export / import

    /// Writes "<name>.thunder" to a temporary folder (for the share sheet).
    func export(_ ids: [UUID], name: String) throws -> URL {
        let chosen = load().rules.filter { ids.contains($0.id) }
        let data = try ThunderMigrations.encoder().encode(ThunderExport(rules: chosen))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ThunderExport", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(ThunderNaming.fileName(rendered: name, originalExt: "thunder",
                                                                     lowercaseExtension: true))
        try? FileManager.default.removeItem(at: file)
        try data.write(to: file, options: .atomic)
        return file
    }

    /// Imports rules from a picked or opened-in-place .thunder file. Imported rules get new ids,
    /// are disabled, and need a fresh first (preview) run.
    @discardableResult
    func importRules(from url: URL) throws -> [ThunderRule] {
        let data: Data = try ThunderScopes.withAccess(url) {
            var coordError: NSError?
            var read: Result<Data, Error> = .failure(ThunderError.notFound(url.path))
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordError) { r in
                read = Result { try Data(contentsOf: r) }
            }
            if let coordError { throw coordError }
            return try read.get()
        }
        let incoming = try ThunderMigrations.rules(fromExport: data)
        _ = load()
        var added: [ThunderRule] = []
        for var r in incoming {
            r.id = UUID()
            r.enabled = false
            r.hasRunOnce = false
            r.lastRun = nil
            r.created = Date()
            r.modified = Date()
            if doc.rules.contains(where: { $0.name == r.name }) { r.name += " (Imported)" }
            doc.rules.append(r)
            added.append(r)
        }
        try save()
        ThunderLog.store.info("Imported \(added.count) rule(s)")
        return added
    }
}
