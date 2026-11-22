//
//  KeysDocument.swift
//  Grim · API Keys
//
//  The decrypted keys.json (ROADMAP.md §D.1):
//    { schemaVersion, updatedAt, keys: { providerId: { value, updatedAt, expiresAt?, env, disabled?, note? } } }
//
//  Forward-compat: unknown fields are ignored, a bad entry is dropped (not the whole file),
//  unknown provider ids are kept, and a schemaVersion newer than `supportedSchema` is refused.
//

import Foundation

nonisolated struct KeysDocument: Codable, Sendable, Equatable {
    static let supportedSchema = 1

    enum Env: String, Codable, Sendable, CaseIterable {
        case debug, release, all

        static var current: Env {
            #if DEBUG
            return .debug
            #else
            return .release
            #endif
        }
    }

    struct Entry: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        var value: String
        var updatedAt: Date?
        var expiresAt: Date?
        /// Raw string so an unknown env from a newer file never matches by accident.
        var env: String?
        var disabled: Bool?
        var note: String?

        init(value: String, updatedAt: Date? = Date(), expiresAt: Date? = nil,
             env: Env? = .all, disabled: Bool? = nil, note: String? = nil) {
            self.value = value
            self.updatedAt = updatedAt
            self.expiresAt = expiresAt
            self.env = env?.rawValue
            self.disabled = disabled
            self.note = note
        }

        var trimmedValue: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
        var isDisabled: Bool { disabled == true }

        func applies(to build: Env) -> Bool {
            guard let env else { return true }
            return env == Env.all.rawValue || env == build.rawValue
        }

        func isExpired(at now: Date) -> Bool { expiresAt.map { $0 <= now } ?? false }

        var description: String { "Entry(<redacted>, env: \(env ?? "all"), disabled: \(isDisabled))" }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
    }

    var schemaVersion: Int
    var updatedAt: Date
    var keys: [String: Entry]

    init(schemaVersion: Int = KeysDocument.supportedSchema, updatedAt: Date = Date(), keys: [String: Entry] = [:]) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.keys = keys
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, updatedAt, keys }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        let raw = (try? c.decode([String: KeysLossy<Entry>].self, forKey: .keys)) ?? [:]
        keys = raw.compactMapValues(\.value)
    }

    /// Entry for a provider, matching the id or any alias.
    func entry(for id: APIProviderID) -> Entry? {
        if let e = keys[id.rawValue] { return e }
        for (name, e) in keys where APIProviderRegistry.resolve(name: name) == id { return e }
        return nil
    }

    /// Entries that would actually be used on this build: known, enabled, right env, not expired, non-empty.
    func usable(env: Env, now: Date = Date()) -> [APIProviderID: Entry] {
        var out: [APIProviderID: Entry] = [:]
        for p in APIProviderRegistry.keyed {
            guard let e = entry(for: p.id), !e.isDisabled, e.applies(to: env), !e.isExpired(at: now),
                  !e.trimmedValue.isEmpty else { continue }
            out[p.id] = e
        }
        return out
    }

    /// Short description with counts only (never values).
    var redactedSummary: String { "\(keys.count) key\(keys.count == 1 ? "" : "s"), schema \(schemaVersion)" }
}

private nonisolated struct KeysLossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// Only the version, decoded first so a newer format is refused before anything else is read.
nonisolated struct KeysDocumentHeader: Decodable { let schemaVersion: Int }

nonisolated enum KeysCoding {
    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(s) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date"))
        }
        return d
    }

    static func encoder(pretty: Bool = false) -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted] : [.sortedKeys]
        return e
    }
}
