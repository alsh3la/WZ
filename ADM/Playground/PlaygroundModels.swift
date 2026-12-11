//
//  PlaygroundModels.swift
//  Addon Playground — Stage 1 (recorder & draft recipe)
//
//  Plain Codable value types. Everything here is persisted as JSON by
//  `PlaygroundStore`; large bodies live in content-addressed files and are
//  referenced by `bodyRef`.
//

import Foundation

// MARK: - Step role

/// What a pinned request is for in the finished addon.
enum StepRole: String, Codable, CaseIterable, Identifiable {
    case search, catalog, meta, streams, helper

    var id: String { rawValue }
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var symbol: String {
        switch self {
        case .search:  return "magnifyingglass"
        case .catalog: return "square.grid.2x2"
        case .meta:    return "info.circle"
        case .streams: return "play.rectangle"
        case .helper:  return "wrench.and.screwdriver"
        }
    }
}

// MARK: - Cookie snapshot

struct CookieSnapshot: Codable, Hashable {
    var name: String
    var value: String
    var domain: String
    var path: String
    var expires: Date?
    var isSecure: Bool
    var isHTTPOnly: Bool

    init(_ c: HTTPCookie) {
        name = c.name
        value = c.value
        domain = c.domain
        path = c.path
        expires = c.expiresDate
        isSecure = c.isSecure
        isHTTPOnly = c.isHTTPOnly
    }
}

// MARK: - Recorded exchange

/// Where the stored response body came from.
enum BodySource: String, Codable {
    case page      // read by the injected JS hook (fetch / XHR)
    case refetch   // replayed with URLSession using the page's UA + cookies — what a scraper will actually receive
}

/// One request/response as the browser saw it, plus everything the injected
/// JS cannot see (User-Agent, Referer, Origin, Cookie incl. HttpOnly).
struct RecordedExchange: Codable, Identifiable, Hashable {
    var id: String
    var kind: String                       // "fetch" | "xhr" | "resource" | "document"
    var method: String
    var url: String
    var started: Date
    var pageURL: String?
    var initiator: String?

    /// Headers exactly as the page's JS set them.
    var requestHeaders: [String: String] = [:]
    /// Headers the browser added on its own (User-Agent, Referer, Origin, Cookie, Accept-Language).
    var inferredHeaders: [String: String] = [:]
    var requestBody: String?

    var status: Int?
    var statusText: String?
    var responseHeaders: [String: String] = [:]
    var mimeType: String?
    var size: Int?
    var duration: TimeInterval?
    var error: String?

    /// SHA-256 file name in `bodies/`.
    var bodyRef: String?
    var bodySource: BodySource?
    /// `document.documentElement.outerHTML` at load time (documents only) — the DOM the picker will see.
    var renderedBodyRef: String?

    var cookies: [CookieSnapshot] = []
    var notes: [String] = []
    var finished: Bool = false

    /// Inferred headers overlaid with the ones the page set explicitly.
    var effectiveHeaders: [String: String] {
        inferredHeaders.merging(requestHeaders) { _, page in page }
    }

    var host: String { URL(string: url)?.host ?? "" }

    var displayName: String {
        guard let u = URL(string: url) else { return url }
        let last = u.lastPathComponent
        if !last.isEmpty && last != "/" { return last }
        return u.host ?? url
    }
}

// MARK: - Recording session

struct RecordingSession: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var created: Date = Date()
    var ended: Date?
    var userAgent: String = ""
    var acceptLanguage: String = ""
    var exchanges: [RecordedExchange] = []

    var host: String? {
        exchanges.first(where: { $0.kind == "document" })?.host ?? exchanges.first?.host
    }
}

// MARK: - Draft recipe (Stage 1: steps only)

/// A pinned request. Embeds a full copy of the exchange so the draft keeps
/// working after its session is deleted.
struct PinnedStep: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var role: StepRole
    var title: String
    var exchange: RecordedExchange
}

struct RecipeDraft: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var created: Date = Date()
    var updated: Date = Date()
    /// Bumped when Stage 2 introduces the real recipe schema.
    var schemaVersion: Int = 0
    var steps: [PinnedStep] = []
}
