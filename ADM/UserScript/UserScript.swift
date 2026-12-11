//
//  UserScript.swift
//  Grim
//
//  Saved userscript record. Codable so UserScriptManager can persist it.
//  New fields are optional so scripts saved by older versions still decode.
//

import Foundation

struct UserScript: Identifiable, Codable, Equatable, Sendable {
    enum InjectionTime: String, Codable, Sendable {
        case atDocumentStart
        case atDocumentEnd
    }

    var id = UUID()
    var name: String
    var code: String
    var injectionTime: InjectionTime = .atDocumentEnd
    var enabled = true
    /// Where it was installed from (used for updates when the header has no @updateURL).
    var sourceURL: String? = nil
    /// `@require` libraries, downloaded at install / update and run before `code`.
    var requireCode: String? = nil
    var installedAt: Date? = nil
    var updatedAt: Date? = nil
}
