//
//  EngineSourceConfig.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  MediaEngineModels.swift
//  RS Infinity — Music Engine
//
//  Data models matching Boppa's media-source manifest + script contract
//  1:1, so genuine community source JSON/scripts work unmodified. Zero
//  dependencies on the rest of RS Infinity beyond `DS` (used only in the
//  UI file) — safe to drop in on its own.
//

import Foundation
import WebKit
import Yams

// MARK: - Manifest (matches Boppa's MediaSourceConfig exactly)

struct EngineSourceConfig: Codable, Equatable, Identifiable {
    let id: String
    let version: String
    let name: String
    let url: String
    let author: String?
    let iconSvg: String?
    let highlightColor: String?
    let allowedUrls: [String]?
    let context: [EngineContextConfig]?
    let data: EngineDataScripts
    let playback: EnginePlaybackConfig
    let popup: [String: EnginePopupConfig]?

    var effectiveAllowedUrls: [String] { self.allowedUrls ?? [self.url] }
}

struct EngineDataScripts: Codable, Equatable {
    let search: EngineSearchScripts?
    let list: EngineListScripts?
    let get: EngineGetScripts?
}

struct EngineContextConfig: Codable, Equatable {
    let title: String
    let url: String
    let intervalSeconds: Int
    let userScripts: [EngineScript]
    let customUserAgent: String?
}

struct EnginePopupConfig: Codable, Equatable {
    let title: String
    let url: String
    let userScripts: [EngineScript]
    let customUserAgent: String?
}

struct EnginePlaybackConfig: Codable, Equatable {
    let url: String?
    let html: String?
    let userScripts: [EngineScript]
    let customUserAgent: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.url = try c.decodeIfPresent(String.self, forKey: .url)
        self.html = try c.decodeIfPresent(String.self, forKey: .html)
        self.userScripts = try c.decode([EngineScript].self, forKey: .userScripts)
        self.customUserAgent = try c.decodeIfPresent(String.self, forKey: .customUserAgent)
        guard self.url != nil || self.html != nil else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "playback needs 'url' or 'html'"))
        }
    }

    init(url: String?, html: String?, userScripts: [EngineScript], customUserAgent: String? = nil) {
        self.url = url
        self.html = html
        self.userScripts = userScripts
        self.customUserAgent = customUserAgent
    }
}

struct EngineScript: Codable, Equatable {
    let title: String
    let content: String
    let injectionTime: EngineScriptInjectionTime
}

enum EngineScriptInjectionTime: String, Codable {
    case atDocumentStart
    case atDocumentEnd

    var wkTime: WKUserScriptInjectionTime {
        self == .atDocumentStart ? .atDocumentStart : .atDocumentEnd
    }
}

struct EngineSearchScripts: Codable, Equatable {
    let songs: String?
    let videos: String?
    let albums: String?
    let artists: String?
    let playlists: String?
}

struct EngineListScripts: Codable, Equatable {
    let album: String?
    let playlist: String?
    let artistSongs: String?
    let artistVideos: String?
    let artistAlbums: String?
    let artistPlaylists: String?
    let trackRadio: String?
}

struct EngineGetScripts: Codable, Equatable {
    let artist: String?
    let song: String?
    let video: String?
    let album: String?
    let playlist: String?
}

// MARK: - Domain track (what actually gets played)

/// Mirrors Boppa's `Track` — deliberately separate from any local-file track
/// type RS Infinity already has. `metadata` is a raw JSON blob (not decoded
/// here) that gets handed back to the source's own playback page verbatim.
struct EngineTrack: Equatable, Hashable {
    let mediaId: String
    let mediaSourceId: String
    let title: String
    let subtitle: String?
    let duration: Int?           // milliseconds, per Boppa convention
    let lowResArtworkUrl: String?
    let highResArtworkUrl: String?
    let url: String?
    let metadata: Data?

    static func == (l: EngineTrack, r: EngineTrack) -> Bool {
        l.mediaId == r.mediaId && l.mediaSourceId == r.mediaSourceId
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(self.mediaId)
        hasher.combine(self.mediaSourceId)
    }

    var formattedDuration: String? {
        guard let duration else { return nil }
        let total = Int(Double(duration) / 1000.0)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Domain tracklist (album/playlist — what `list`/`get` browse into)

/// Mirrors Boppa's `Tracklist` (album/playlist case only — RS Infinity has
/// no artist-detail screen yet, so `artistSongs`/`artistVideos` aren't
/// modeled here). Search results are often thin (title + id only); `get`
/// fills in the rest via `merging(fetched:)`, same as Boppa.
struct EngineTracklist: Equatable, Hashable, Identifiable, Codable {
    let id = UUID()
    let mediaId: String
    let mediaSourceId: String
    let title: String
    let subtitle: String?
    let year: Int?
    let trackCount: Int?
    let lowResArtworkUrl: String?
    let highResArtworkUrl: String?
    let url: String?
    let tracklistType: EngineTracklistType

    enum EngineTracklistType: String, Equatable, Hashable, Codable {
        case album
        case playlist
    }

    static func == (l: EngineTracklist, r: EngineTracklist) -> Bool {
        l.mediaId == r.mediaId && l.mediaSourceId == r.mediaSourceId && l.tracklistType == r.tracklistType
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(self.mediaId)
        hasher.combine(self.mediaSourceId)
        hasher.combine(self.tracklistType)
    }

    var formattedTrackCount: String? {
        guard let trackCount else { return nil }
        return "\(trackCount) track\(trackCount == 1 ? "" : "s")"
    }

    /// Merges in whatever `get.album`/`get.playlist` returned — same pattern
    /// as Boppa's `Tracklist.merging(fetched:)`.
    func merging(fetched: any EngineTracklistMetadata) -> EngineTracklist {
        EngineTracklist(
            mediaId: self.mediaId,
            mediaSourceId: self.mediaSourceId,
            title: fetched.title.isEmpty ? self.title : fetched.title,
            subtitle: fetched.subtitle ?? self.subtitle,
            year: fetched.year ?? self.year,
            trackCount: fetched.trackCount ?? self.trackCount,
            lowResArtworkUrl: fetched.lowResArtworkUrl ?? self.lowResArtworkUrl,
            highResArtworkUrl: fetched.highResArtworkUrl ?? self.highResArtworkUrl,
            url: fetched.url ?? self.url,
            tracklistType: self.tracklistType
        )
    }
}

/// Mirrors Boppa's `TracklistMetadata` — the shape `get.album`/`get.playlist`
/// responses conform to, decoupled from the concrete response struct so
/// `EngineTracklist.merging(fetched:)` doesn't care which one produced it.
protocol EngineTracklistMetadata {
    var title: String { get }
    var subtitle: String? { get }
    var year: Int? { get }
    var trackCount: Int? { get }
    var lowResArtworkUrl: String? { get }
    var highResArtworkUrl: String? { get }
    var url: String? { get }
}

/// A single row in a mixed search results list. Boppa's search UI keeps
/// songs/albums/playlists in separate tabs; scripted sources commonly only
/// implement `search.songs` though, so RS Infinity flattens whichever
/// categories a source *does* support into one list, tagged by kind.
enum EngineSearchResultItem: Equatable {
    case track(EngineTrack)
    case tracklist(EngineTracklist)
}

// MARK: - Raw script → domain mapping helpers (mirrors Boppa's ScriptOutput.swift)

func engineScriptString(_ value: Any?) -> String? {
    if let s = value as? String { return s }
    if let i = value as? Int { return String(i) }
    if let d = value as? Double { return String(Int(d)) }
    return nil
}

func engineScriptInt(_ value: Any?) -> Int? {
    if let i = value as? Int { return i }
    if let d = value as? Double { return Int(d) }
    if let s = value as? String { return Int(s) }
    return nil
}

func engineScriptMetadata(_ value: Any?) -> Data? {
    guard let dict = value as? [String: Any], JSONSerialization.isValidJSONObject(dict) else { return nil }
    return try? JSONSerialization.data(withJSONObject: dict)
}

private func engineExtractContinuation(_ dict: [String: Any]) -> [String: Any]? {
    var ctx = dict
    ctx.removeValue(forKey: "items")
    ctx.removeValue(forKey: "__keyOrder")
    return ctx.values.contains { !($0 is NSNull) } ? ctx : nil
}

struct EngineScriptTrack {
    let id: String
    let title: String
    let subtitle: String?
    let duration: Int?
    let lowResArtworkUrl: String?
    let highResArtworkUrl: String?
    let url: String?
    let metadata: Data?

    init?(_ dict: [String: Any]) {
        guard let id = engineScriptString(dict["id"]), let title = dict["title"] as? String else { return nil }
        self.id = id
        self.title = title
        self.subtitle = dict["subtitle"] as? String
        self.duration = engineScriptInt(dict["duration"])
        self.lowResArtworkUrl = dict["lowResArtworkUrl"] as? String
        self.highResArtworkUrl = dict["highResArtworkUrl"] as? String
        self.url = dict["url"] as? String
        self.metadata = engineScriptMetadata(dict["metadata"])
    }

    func toEngineTrack(mediaSourceId: String) -> EngineTrack {
        EngineTrack(
            mediaId: self.id,
            mediaSourceId: mediaSourceId,
            title: self.title,
            subtitle: self.subtitle,
            duration: self.duration,
            lowResArtworkUrl: self.lowResArtworkUrl,
            highResArtworkUrl: self.highResArtworkUrl,
            url: self.url,
            metadata: self.metadata
        )
    }
}

/// `postResult({ items: [...], ...continuation })` — same shape Boppa's
/// search.songs / search.videos scripts already return.
struct EngineSearchTrackResponse {
    let items: [EngineScriptTrack]
    let continuation: [String: Any]?
    init(_ dict: [String: Any]) {
        self.items = (dict["items"] as? [[String: Any]] ?? []).compactMap { EngineScriptTrack($0) }
        self.continuation = engineExtractContinuation(dict)
    }
}

/// `list.album` / `list.playlist` return page results shaped exactly like
/// search track pages — same `{ items: [track...], ...continuation }`
/// contract, just scoped to one album/playlist id instead of a query.
typealias EngineListTrackResponse = EngineSearchTrackResponse

/// Mirrors Boppa's `ScriptTracklist` — one album/playlist row as returned by
/// `search.albums`, `search.playlists`, or embedded in an artist response.
struct EngineScriptTracklist {
    let id: String
    let title: String
    let subtitle: String?
    let year: Int?
    let trackCount: Int?
    let lowResArtworkUrl: String?
    let highResArtworkUrl: String?
    let url: String?

    init?(_ dict: [String: Any]) {
        guard let id = engineScriptString(dict["id"]), let title = dict["title"] as? String else { return nil }
        self.id = id
        self.title = title
        self.subtitle = dict["subtitle"] as? String
        self.year = engineScriptInt(dict["year"])
        self.trackCount = engineScriptInt(dict["trackCount"])
        self.lowResArtworkUrl = dict["lowResArtworkUrl"] as? String
        self.highResArtworkUrl = dict["highResArtworkUrl"] as? String
        self.url = dict["url"] as? String
    }

    func toEngineTracklist(mediaSourceId: String, type: EngineTracklist.EngineTracklistType) -> EngineTracklist {
        EngineTracklist(
            mediaId: self.id,
            mediaSourceId: mediaSourceId,
            title: self.title,
            subtitle: self.subtitle,
            year: self.year,
            trackCount: self.trackCount,
            lowResArtworkUrl: self.lowResArtworkUrl,
            highResArtworkUrl: self.highResArtworkUrl,
            url: self.url,
            tracklistType: type
        )
    }
}

/// `search.albums` / `search.playlists` — `postResult({ items: [tracklist...], ...continuation })`.
struct EngineSearchTracklistResponse {
    let items: [EngineScriptTracklist]
    let continuation: [String: Any]?
    init(_ dict: [String: Any]) {
        self.items = (dict["items"] as? [[String: Any]] ?? []).compactMap { EngineScriptTracklist($0) }
        self.continuation = engineExtractContinuation(dict)
    }
}

/// `get.album` / `get.playlist` — a flat metadata dict, no `items` array.
struct EngineGetTracklistResponse: EngineTracklistMetadata {
    let title: String
    let subtitle: String?
    let year: Int?
    let trackCount: Int?
    let lowResArtworkUrl: String?
    let highResArtworkUrl: String?
    let url: String?

    init?(_ dict: [String: Any]) {
        guard let title = dict["title"] as? String else { return nil }
        self.title = title
        self.subtitle = dict["subtitle"] as? String
        self.year = engineScriptInt(dict["year"])
        self.trackCount = engineScriptInt(dict["trackCount"])
        self.lowResArtworkUrl = dict["lowResArtworkUrl"] as? String
        self.highResArtworkUrl = dict["highResArtworkUrl"] as? String
        self.url = dict["url"] as? String
    }
}

// MARK: - Errors

enum EngineSourceError: LocalizedError {
    case invalidURL
    case network(String)
    case decoding(String)
    case duplicateSource(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: "That doesn't look like a valid URL."
        case .network(let detail): "Couldn't reach that source: \(detail)"
        case .decoding(let detail): "That manifest isn't in a format I understand: \(detail)"
        case .duplicateSource(let name): "\"\(name)\" is already added."
        }
    }
}

// MARK: - Persistence

extension Notification.Name {
    static let engineSourceAdded = Notification.Name("EngineSourceAdded")
    static let engineSourceRemoved = Notification.Name("EngineSourceRemoved")
    static let engineSourceToggled = Notification.Name("EngineSourceToggled")
    static let enginePinnedTracklistsChanged = Notification.Name("EnginePinnedTracklistsChanged")
}

/// Stores installed source manifests + enabled state as one JSON file in
/// Application Support — same pattern as `MusicUploadManager`'s registry.
final class MediaEngineStore {
    static let shared = MediaEngineStore()

    private struct Entry: Codable {
        var config: EngineSourceConfig
        var isEnabled: Bool
        var addedAt: Date
        // Gathered from `context` webpages (auth tokens, session ids, etc — see
        // MediaEngineContextProvider). Optional so entries persisted before this
        // field existed still decode fine.
        var contextValues: [String: String]? = nil
        var contextLastGatheredTimestamp: Double? = nil
        // Original manifest text as imported (YAML). Optional so entries added
        // before this existed still decode fine — the file editor falls back to
        // re-serializing `config` for those. See EngineSourceFileViewController.
        var rawManifest: String? = nil
    }

    private static let storeURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent("engine_sources.json")
    }()

    private let ioQueue = DispatchQueue(label: "com.rsinfinity.mediaEngineStore")
    private lazy var entries: [Entry] = Self.load()

    private init() {}

    private static func load() -> [Entry] {
        guard let data = try? Data(contentsOf: storeURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Entry].self, from: data)) ?? []
    }

    private func persist() {
        let snapshot = self.entries
        self.ioQueue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = .prettyPrinted
            guard let data = try? encoder.encode(snapshot) else { return }
            try? data.write(to: Self.storeURL, options: .atomic)
        }
    }

    var allSources: [EngineSourceConfig] { self.entries.map(\.config) }
    var enabledSources: [EngineSourceConfig] { self.entries.filter(\.isEnabled).map(\.config) }
    func isEnabled(id: String) -> Bool { self.entries.first { $0.config.id == id }?.isEnabled ?? false }
    func source(id: String) -> EngineSourceConfig? { self.entries.first { $0.config.id == id }?.config }

    @discardableResult
    func add(_ config: EngineSourceConfig, rawManifest: String? = nil) throws -> EngineSourceConfig {
        guard !self.entries.contains(where: { $0.config.id == config.id }) else {
            throw EngineSourceError.duplicateSource(config.name)
        }
        self.entries.append(Entry(config: config, isEnabled: true, addedAt: Date(), rawManifest: rawManifest))
        self.persist()
        NotificationCenter.default.post(name: .engineSourceAdded, object: nil, userInfo: ["id": config.id])
        return config
    }

    /// The manifest text as originally imported. Falls back to re-serializing
    /// `config` (comments/formatting lost, but structurally equivalent) for
    /// sources added before this was tracked.
    func rawManifest(id: String) -> String? {
        guard let entry = self.entries.first(where: { $0.config.id == id }) else { return nil }
        if let raw = entry.rawManifest { return raw }
        let encoder = YAMLEncoder()
        return try? encoder.encode(entry.config)
    }

    /// Re-decodes `text` and replaces both the stored config and raw text for
    /// `id`, used by the source-file editor's Save action. The manifest's own
    /// `id` must match — editing a source into a different id would silently
    /// orphan it from playback state elsewhere (enabled flag, context values),
    /// so that's rejected rather than allowed to happen by accident.
    @discardableResult
    func updateManifest(id: String, rawManifest text: String) throws -> EngineSourceConfig {
        guard let idx = self.entries.firstIndex(where: { $0.config.id == id }) else {
            throw EngineSourceError.decoding("This source is no longer installed.")
        }
        let newConfig: EngineSourceConfig
        do {
            newConfig = try YAMLDecoder().decode(EngineSourceConfig.self, from: text)
        } catch {
            throw EngineSourceError.decoding(error.localizedDescription)
        }
        guard newConfig.id == id else {
            throw EngineSourceError.decoding("Editing a source's id isn't supported — remove and re-add it instead.")
        }
        self.entries[idx].config = newConfig
        self.entries[idx].rawManifest = text
        self.persist()
        NotificationCenter.default.post(name: .engineSourceToggled, object: nil, userInfo: ["id": id])
        return newConfig
    }

    func remove(id: String) {
        self.entries.removeAll { $0.config.id == id }
        self.persist()
        NotificationCenter.default.post(name: .engineSourceRemoved, object: nil, userInfo: ["id": id])
    }

    func setEnabled(id: String, enabled: Bool) {
        guard let idx = self.entries.firstIndex(where: { $0.config.id == id }) else { return }
        self.entries[idx].isEnabled = enabled
        self.persist()
        NotificationCenter.default.post(name: .engineSourceToggled, object: nil, userInfo: ["id": id])
    }

    // MARK: Context values (see MediaEngineContextProvider)

    /// Values most recently scraped from this source's `context` page(s),
    /// merged into `params.context` for every script call — mirrors Boppa's
    /// `StoredMediaSource.contextValues`.
    func contextValues(id: String) -> [String: String] {
        self.entries.first { $0.config.id == id }?.contextValues ?? [:]
    }

    /// True once every configured context entry has been gathered at least
    /// once, or the source declares no context (nothing to wait for).
    func isContextGathered(id: String) -> Bool {
        guard let entry = self.entries.first(where: { $0.config.id == id }) else { return true }
        guard let contexts = entry.config.context, !contexts.isEmpty else { return true }
        return entry.contextLastGatheredTimestamp != nil
    }

    func mergeContextValues(id: String, newValues: [String: Any]) {
        guard let idx = self.entries.firstIndex(where: { $0.config.id == id }) else { return }
        var merged = self.entries[idx].contextValues ?? [:]
        for (key, value) in newValues {
            if let s = engineScriptString(value) {
                merged[key] = s
            } else if let b = value as? Bool {
                merged[key] = b ? "true" : "false"
            }
        }
        self.entries[idx].contextValues = merged
        self.persist()
    }

    /// Marks a context gather as complete for this run. Returns `true` if
    /// this was the *first* successful gather (used to unblock a caller
    /// awaiting `MediaEngineContextProvider.waitForFirstContextGather`).
    @discardableResult
    func markContextGathered(id: String) -> Bool {
        guard let idx = self.entries.firstIndex(where: { $0.config.id == id }) else { return false }
        let isFirst = self.entries[idx].contextLastGatheredTimestamp == nil
        self.entries[idx].contextLastGatheredTimestamp = Date().timeIntervalSince1970
        self.persist()
        return isFirst
    }
}

// MARK: - Pinned tracklists (fast-access favorites)

/// Persists a small, ordered list of pinned albums/playlists for quick
/// access — same JSON-file-in-Application-Support pattern as
/// `MediaEngineStore`. Newest pin is first, so the fast-access screen reads
/// top-to-bottom in "most recently pinned" order.
final class EnginePinnedTracklistsStore {
    static let shared = EnginePinnedTracklistsStore()

    private static let storeURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent("pinned_tracklists.json")
    }()

    private let ioQueue = DispatchQueue(label: "com.rsinfinity.enginePinnedTracklistsStore")
    private lazy var pinned: [EngineTracklist] = Self.load()

    private init() {
        // A removed source's pins would otherwise dangle forever, pointing at
        // a mediaSourceId nothing can resolve or play anymore.
        NotificationCenter.default.addObserver(forName: .engineSourceRemoved, object: nil, queue: .main) { [weak self] note in
            guard let self, let id = note.userInfo?["id"] as? String else { return }
            self.pinned.removeAll { $0.mediaSourceId == id }
            self.persist()
            NotificationCenter.default.post(name: .enginePinnedTracklistsChanged, object: nil)
        }
    }

    private static func load() -> [EngineTracklist] {
        guard let data = try? Data(contentsOf: storeURL) else { return [] }
        return (try? JSONDecoder().decode([EngineTracklist].self, from: data)) ?? []
    }

    private func persist() {
        let snapshot = self.pinned
        self.ioQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: Self.storeURL, options: .atomic)
        }
    }

    var pinnedTracklists: [EngineTracklist] { self.pinned }

    func isPinned(mediaId: String, mediaSourceId: String, tracklistType: EngineTracklist.EngineTracklistType) -> Bool {
        self.pinned.contains { $0.mediaId == mediaId && $0.mediaSourceId == mediaSourceId && $0.tracklistType == tracklistType }
    }

    func isPinned(_ tracklist: EngineTracklist) -> Bool {
        self.isPinned(mediaId: tracklist.mediaId, mediaSourceId: tracklist.mediaSourceId, tracklistType: tracklist.tracklistType)
    }

    func pin(_ tracklist: EngineTracklist) {
        guard !self.isPinned(tracklist) else { return }
        self.pinned.insert(tracklist, at: 0)
        self.persist()
        NotificationCenter.default.post(name: .enginePinnedTracklistsChanged, object: nil)
    }

    func unpin(_ tracklist: EngineTracklist) {
        let before = self.pinned.count
        self.pinned.removeAll { $0.mediaId == tracklist.mediaId && $0.mediaSourceId == tracklist.mediaSourceId && $0.tracklistType == tracklist.tracklistType }
        guard self.pinned.count != before else { return }
        self.persist()
        NotificationCenter.default.post(name: .enginePinnedTracklistsChanged, object: nil)
    }

    func togglePin(_ tracklist: EngineTracklist) {
        self.isPinned(tracklist) ? self.unpin(tracklist) : self.pin(tracklist)
    }

    func refreshIfPinned(_ tracklist: EngineTracklist) {
        guard let idx = self.pinned.firstIndex(where: {
            $0.mediaId == tracklist.mediaId && $0.mediaSourceId == tracklist.mediaSourceId && $0.tracklistType == tracklist.tracklistType
        }) else { return }
        self.pinned[idx] = tracklist
        self.persist()
        NotificationCenter.default.post(name: .enginePinnedTracklistsChanged, object: nil)
    }

    func remove(at offsets: IndexSet) {
        self.pinned.remove(atOffsets: offsets)
        self.persist()
        NotificationCenter.default.post(name: .enginePinnedTracklistsChanged, object: nil)
    }
}

// MARK: - Importing a manifest

enum MediaSourceImporter {
    struct Resolved {
        let config: EngineSourceConfig
        let rawManifest: String
    }

    /// Accepts either a manifest URL or raw pasted YAML and resolves it to a
    /// decoded `EngineSourceConfig` plus the original manifest text. Real
    /// Boppa-format source manifests (.yaml, parsed via Yams — same as
    /// Boppa's own StoredMediaSource) decode here without modification.
    static func resolve(input: String) async throws -> Resolved {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw EngineSourceError.invalidURL }

        let text: String
        if let url = URL(string: trimmed), let scheme = url.scheme, scheme.hasPrefix("http") {
            do {
                let (responseData, _) = try await URLSession.shared.data(from: url)
                guard let decoded = String(data: responseData, encoding: .utf8) else {
                    throw EngineSourceError.decoding("Manifest wasn't valid UTF-8 text.")
                }
                text = decoded
            } catch let error as EngineSourceError {
                throw error
            } catch {
                throw EngineSourceError.network(error.localizedDescription)
            }
        } else {
            // Not a URL — treat as raw pasted YAML.
            text = trimmed
        }

        do {
            let config = try YAMLDecoder().decode(EngineSourceConfig.self, from: text)
            return Resolved(config: config, rawManifest: text)
        } catch {
            throw EngineSourceError.decoding(error.localizedDescription)
        }
    }
}
