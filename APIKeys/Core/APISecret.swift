//
//  APISecret.swift
//  Grim · API Keys
//
//  A key value that never prints itself. `print`, `dump`, string interpolation, Mirror and
//  os.Logger all see "<redacted N chars>". Only `reveal()` returns the value.
//

import Foundation

nonisolated struct APISecret: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let storage: String

    /// nil for empty / whitespace-only input.
    init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        storage = trimmed
    }

    /// The real value. Use only to put it on a request or into the Keychain.
    func reveal() -> String { storage }

    var length: Int { storage.count }

    var description: String { "<redacted \(storage.count) chars>" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
