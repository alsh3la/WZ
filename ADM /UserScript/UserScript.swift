//
//  UserScript.swift
//  Grim
//
//  Saved userscript record. Codable so UserScriptManager can persist it.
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
}
