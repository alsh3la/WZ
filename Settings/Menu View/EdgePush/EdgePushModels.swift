//
//  EdgePushModels.swift
//  Grim
//
//  Edge Push (Cloudflare Worker + KV): API models, the Keychain store for the worker's
//  UPLOAD_TOKEN, the fetch-preview result and the JSON document used by Admin → Export.
//
//  Worker endpoints: GET /ping · POST /upload · GET /list?limit&cursor · GET /<key>?raw=1 ·
//  DELETE /<key>. Authenticated calls send the token in "X-Auth-Token".
//

import SwiftUI
import Security
import UniformTypeIdentifiers

// MARK: - API

nonisolated struct EdgePingResponse: Codable, Sendable {
    let ok: Bool
    let pop: String?
    let ts: Int?
    let region: String?
}

nonisolated struct EdgeUploadResponse: Codable, Sendable {
    let ok: Bool?
    let key: String?
    let url: String?
    let size: Int?
    let error: String?
}

nonisolated struct EdgeListKey: Codable, Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let metadata: EdgeKeyMeta?
}

nonisolated struct EdgeKeyMeta: Codable, Hashable, Sendable {
    let size: Int?
    let createdAt: String?
    let contentType: String?
}

nonisolated struct EdgeListResponse: Codable, Sendable {
    let keys: [EdgeListKey]?
    let list_complete: Bool?
    let cursor: String?
    let error: String?
}

// MARK: - Fetch preview

/// Result of GET /<key>?raw=1, shown in the preview sheet.
nonisolated struct EdgePreview: Identifiable, Sendable {
    let id = UUID()
    let key: String
    let content: String
    let milliseconds: Int
    let bytes: Int
    let truncated: Bool
    let failed: Bool
}

// MARK: - Token (Keychain)

/// The worker's UPLOAD_TOKEN. Kept in the Keychain, not UserDefaults.
nonisolated enum EdgeTokenStore {
    private static let service = "com.grim.edgepush"
    private static let account = "upload_token"

    static func load() -> String {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String:  true,
            kSecMatchLimit as String:  kSecMatchLimitOne
        ]
        var result: AnyObject?
        SecItemCopyMatching(query as CFDictionary, &result)
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else { return "" }
        return value
    }

    static func save(_ value: String) {
        delete()
        let item: [String: Any] = [
            kSecClass as String:          kSecClassGenericPassword,
            kSecAttrService as String:    service,
            kSecAttrAccount as String:    account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String:      Data(value.utf8)
        ]
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Export document

/// Admin → Export: the key list as kv-keys.json.
nonisolated struct EdgeJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
