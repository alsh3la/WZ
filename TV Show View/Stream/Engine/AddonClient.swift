import Foundation

/// Generic Stremio addon client: works with any spec-compliant addon manifest.
public actor AddonClient {
    public nonisolated let manifestURL: URL
    public nonisolated let baseURL: URL

    private let session: URLSession
    private let requestTimeout: TimeInterval
    private let streamTimeout: TimeInterval
    private var cachedManifest: AddonManifest?
    /// True while `cachedManifest` came from disk and hasn't been revalidated against the network yet.
    private var staleFromDisk = false
    private var failure: (at: Date, error: Error)?   // short back-off so a dead add-on can't stall every call
    private var catalogCache = TTLCache<[CatalogItem]>(ttl: 600)
    private var detailCache = TTLCache<MediaDetail>(ttl: 900)
    private var streamCache = TTLCache<StreamFetch>(ttl: 600) // signed URLs usually live for hours
    private var subtitleCache = TTLCache<[Subtitle]>(ttl: 900)

    public init(manifestURL: URL, requestTimeout: TimeInterval = 20, streamTimeout: TimeInterval = 45) {
        self.manifestURL = manifestURL
        self.baseURL = manifestURL.deletingLastPathComponent()
        self.requestTimeout = requestTimeout
        self.streamTimeout = streamTimeout
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)
        // Last good manifest from the previous run: available instantly (revalidated in the background on first use).
        if let data = AddonDiskCache.read(manifestURL, "manifest.json"),
           let m = try? JSONDecoder().decode(AddonManifest.self, from: data) {
            self.cachedManifest = m
            self.staleFromDisk = true
        }
    }

    // MARK: Manifest

    public func manifest(refresh: Bool = false) async throws -> AddonManifest {
        if !refresh, let cachedManifest {
            if staleFromDisk {   // stale-while-revalidate: answer now, refresh quietly (fails keep the disk copy)
                staleFromDisk = false
                Task { _ = try? await self.manifest(refresh: true) }
            }
            return cachedManifest
        }
        if !refresh, let failure, Date().timeIntervalSince(failure.at) < 30 { throw failure.error }
        return try await coalesced("manifest") { try await self.loadManifest() }
    }

    private func loadManifest() async throws -> AddonManifest {
        do {
            let data = try await fetchData(manifestURL, timeout: requestTimeout, retries: 1)
            let m = try JSONDecoder().decode(AddonManifest.self, from: data)
            cachedManifest = m
            staleFromDisk = false
            failure = nil
            AddonDiskCache.write(manifestURL, "manifest.json", data)
            return m
        } catch is CancellationError {
            throw CancellationError()
        } catch let e as URLError where e.code == .cancelled {
            throw e   // cancelled by the caller, not the add-on's fault
        } catch is DecodingError {
            failure = (Date(), AddonError.notAnAddon)
            throw AddonError.notAnAddon
        } catch {
            failure = (Date(), error)
            throw error
        }
    }

    // MARK: In-flight sharing

    private struct Flight<T: Sendable> { let task: Task<T, Error> }
    private struct FlightEntry { let id: UUID; let flight: Any }
    private var flights: [String: FlightEntry] = [:]

    /// Identical concurrent requests (same key) share ONE network fetch instead of each hitting the network
    /// (actor reentrancy lets them all start before the first one has cached anything).
    /// A waiter that gets cancelled cancels the shared fetch, so it still stops promptly (deadlines, typing);
    /// a waiter that was NOT cancelled but sees the shared fetch cancelled by someone else starts a fresh one, once.
    private func coalesced<T: Sendable>(_ key: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        var retried = false
        while true {
            let flight: Flight<T>
            if let entry = flights[key], let existing = entry.flight as? Flight<T> {
                flight = existing
            } else {
                let id = UUID()
                let task = Task<T, Error> {
                    defer { self.endFlight(key, id) }
                    return try await work()
                }
                flight = Flight(task: task)
                flights[key] = FlightEntry(id: id, flight: flight)
            }
            do {
                return try await withTaskCancellationHandler {
                    try await flight.task.value
                } onCancel: {
                    flight.task.cancel()
                }
            } catch {
                if !retried, !Task.isCancelled, Self.isCancellation(error) { retried = true; continue }
                throw error
            }
        }
    }

    private func endFlight(_ key: String, _ id: UUID) {
        if flights[key]?.id == id { flights[key] = nil }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    // MARK: Catalog

    /// `skip` is an item offset; `search`/`genre` only work on catalogs that declare them.
    /// `bypassCache` skips the 10-minute memory cache (pull-to-refresh); the fresh result still refills it.
    public func catalog(type: String, id: String, skip: Int = 0, search: String? = nil, genre: String? = nil,
                        bypassCache: Bool = false) async throws -> [CatalogItem] {
        let m = try await manifest()
        let path = Self.catalogPath(type: type, id: id, skip: skip, search: search, genre: genre)
        if !bypassCache, let hit = catalogCache.get(path) { return hit }
        let firstPage = skip == 0 && (search?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) && (genre ?? "").isEmpty
        return try await coalesced("catalog/\(path)") {
            try await self.loadCatalog(path: path, type: type, id: id, manifest: m, persist: firstPage)
        }
    }

    /// The first page of this catalog as saved by the previous run (nil if none). Never fills the memory cache,
    /// so it can't make a later fresh request look "already cached".
    func cachedFirstPage(type: String, id: String) -> [CatalogItem]? {
        let path = Self.catalogPath(type: type, id: id, skip: 0, search: nil, genre: nil)
        guard let data = AddonDiskCache.read(manifestURL, Self.diskName(path)),
              let list = try? JSONDecoder().decode([CachedItem].self, from: data) else { return nil }
        let items = list.map(\.item)
        return items.isEmpty ? nil : items
    }

    private static func diskName(_ path: String) -> String { "catalog-\(AddonDiskCache.fnv(path)).json" }

    private func loadCatalog(path: String, type: String, id: String, manifest m: AddonManifest, persist: Bool) async throws -> [CatalogItem] {
        let dto: CatalogDTO = try await fetch(url(path), timeout: requestTimeout, retries: 1)
        let catalogName = m.catalogs?.first { $0.type == type && $0.id == id }?.name
        let items = (dto.metas ?? []).compactMap(\.value).compactMap { m2 -> CatalogItem? in
            guard let name = m2.name, !name.isEmpty else { return nil }
            return CatalogItem(itemID: m2.id, type: m2.type ?? type, name: name,
                               poster: .lenient(m2.poster), addonID: manifestURL.absoluteString, addonName: m.name,
                               catalogName: catalogName)
        }
        catalogCache.set(path, items)
        if persist, !items.isEmpty, let data = try? JSONEncoder().encode(items.map(CachedItem.init)) {
            AddonDiskCache.write(manifestURL, Self.diskName(path), data)
        }
        return items
    }

    // MARK: Detail

    public func detail(type: String, id: String) async throws -> MediaDetail {
        _ = try await manifest()
        let key = "\(type)/\(id)"
        if let hit = detailCache.get(key) { return hit }
        return try await coalesced("detail/\(key)") { try await self.loadDetail(type: type, id: id, key: key) }
    }

    private func loadDetail(type: String, id: String, key: String) async throws -> MediaDetail {
        let dto: MetaDTO = try await fetch(url("meta/\(Self.seg(type))/\(Self.seg(id)).json"), timeout: requestTimeout, retries: 1)
        guard let meta = dto.meta else { throw AddonError.notFound }
        let mediaType = meta.type ?? type

        let listed = (meta.videos ?? []).compactMap(\.value).enumerated().map { index, v -> Episode in
            let number = v.episode?.value ?? index + 1
            return Episode(
                id: v.id, mediaID: meta.id, type: mediaType,
                title: v.title ?? v.name ?? "Episode \(number)",
                season: v.season?.value ?? 1, number: number,
                thumbnail: .lenient(v.thumbnail), overview: v.overview
            )
        }
        // Some add-ons merge several seasons / sub-series into ONE season and restart `episode` for each
        // (e.g. 132 videos, numbers 1...39 repeated). Sorting by number would interleave them (E1, E1, E1, E1, E2, ...),
        // so when numbers collide the add-on's own order is kept and the episodes are numbered 1...N in that order.
        // Season Layout can then split them correctly.
        var seenKeys = Set<String>()
        let collides = listed.contains { $0.season != 0 && !seenKeys.insert("\($0.season)|\($0.number)").inserted }
        var episodes: [Episode]
        if collides {
            var counters: [Int: Int] = [:]
            let regular = listed.filter { $0.season != 0 }.map { e -> Episode in
                counters[e.season, default: 0] += 1
                return Episode(id: e.id, mediaID: e.mediaID, type: e.type, title: e.title, season: e.season,
                               number: counters[e.season] ?? 1, thumbnail: e.thumbnail, overview: e.overview)
            }
            let specials = listed.filter { $0.season == 0 }
            episodes = regular.enumerated().sorted { ($0.element.season, $0.offset) < ($1.element.season, $1.offset) }.map(\.element)
                + specials
        } else {
            episodes = listed.sorted { a, b in
                let sa = a.season == 0 ? Int.max : a.season   // specials last
                let sb = b.season == 0 ? Int.max : b.season
                return (sa, a.number) < (sb, b.number)
            }
        }
        if episodes.isEmpty { // movies, or addons without a video list
            episodes = [Episode(id: meta.id, mediaID: meta.id, type: mediaType, title: meta.name ?? "Play",
                                season: 1, number: 1, thumbnail: .lenient(meta.background ?? meta.poster), overview: nil)]
        }

        let detail = MediaDetail(
            itemID: meta.id, type: mediaType, name: meta.name ?? "",
            overview: meta.description ?? "", poster: .lenient(meta.poster), background: .lenient(meta.background),
            genres: meta.genres?.value ?? [], releaseInfo: meta.releaseInfo?.value, episodes: episodes, addonID: manifestURL.absoluteString
        )
        detailCache.set(key, detail)
        return detail
    }

    // MARK: Streams

    public struct StreamFetch: Sendable {
        public let sources: [StreamSource]
        /// Torrent / YouTube entries (`infoHash`, `ytId`) that need a streaming server.
        public let unsupported: Int
        /// Browser-only entries (`externalUrl`).
        public let external: Int
    }

    public func streams(type: String, id: String) async throws -> StreamFetch {
        let m = try await manifest()
        let key = "\(type)/\(id)"
        if let hit = streamCache.get(key) { return hit }
        return try await coalesced("stream/\(key)") { try await self.loadStreams(type: type, id: id, key: key, manifest: m) }
    }

    private func loadStreams(type: String, id: String, key: String, manifest m: AddonManifest) async throws -> StreamFetch {
        let dto: StreamsDTO = try await fetch(url("stream/\(Self.seg(type))/\(Self.seg(id)).json"), timeout: streamTimeout, retries: 0)
        var sources: [StreamSource] = []
        var unsupported = 0, external = 0
        for case let s? in (dto.streams ?? []).map(\.value) {
            if let source = StreamSource.make(from: s, addonID: manifestURL.absoluteString, addonName: m.name, base: baseURL) {
                sources.append(source)
            } else if s.infoHash != nil || s.ytId != nil {
                unsupported += 1
            } else if s.externalUrl != nil {
                external += 1
            }
        }
        let result = StreamFetch(sources: sources, unsupported: unsupported, external: external)
        if !sources.isEmpty { streamCache.set(key, result) }
        return result
    }

    public func invalidateStreams(type: String, id: String) { streamCache.remove("\(type)/\(id)") }

    // MARK: Subtitles

    /// Stremio `subtitles` resource: GET /subtitles/{type}/{videoId}.json -> { subtitles: [{ url, lang }] }.
    public func subtitles(type: String, id: String) async throws -> [Subtitle] {
        _ = try await manifest()
        let key = "\(type)/\(id)"
        if let hit = subtitleCache.get(key) { return hit }
        return try await coalesced("subs/\(key)") { try await self.loadSubtitles(type: type, id: id, key: key) }
    }

    private func loadSubtitles(type: String, id: String, key: String) async throws -> [Subtitle] {
        let dto: SubtitlesDTO = try await fetch(url("subtitles/\(Self.seg(type))/\(Self.seg(id)).json"), timeout: requestTimeout, retries: 0)
        var seen = Set<String>()
        let list = (dto.subtitles ?? []).compactMap(\.value).compactMap { s -> Subtitle? in
            guard let u = URL.lenient(s.url), ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
                  seen.insert(u.absoluteString).inserted else { return nil }
            return Subtitle(language: s.lang ?? "und", url: u)
        }
        if !list.isEmpty { subtitleCache.set(key, list) }
        return list
    }

    // MARK: Paths

    // `CharacterSet.alphanumerics` is NOT usable here: it contains every Unicode letter,
    // so Arabic (or any non-ASCII) text would pass through unencoded.
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// One path component, e.g. an id like "tt0944947:1:1" -> "tt0944947%3A1%3A1".
    static func seg(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
    }

    /// Stremio extras: `key=value&key=value` with values URL-encoded, as the last path segment.
    static func catalogPath(type: String, id: String, skip: Int, search: String?, genre: String?) -> String {
        var parts: [String] = []
        if let g = genre, !g.isEmpty { parts.append("genre=\(seg(g))") }
        if let q = search?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty { parts.append("search=\(seg(q))") }
        if skip > 0 { parts.append("skip=\(skip)") }
        let base = "catalog/\(seg(type))/\(seg(id))"
        return parts.isEmpty ? "\(base).json" : "\(base)/\(parts.joined(separator: "&")).json"
    }

    private func url(_ path: String) throws -> URL {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        guard let u = URL(string: base + "/" + path) else { throw AddonError.badURL }
        return u
    }

    // MARK: Transport

    private func fetch<T: Decodable>(_ url: URL, timeout: TimeInterval, retries: Int) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await fetchData(url, timeout: timeout, retries: retries))
    }

    private var lastLatency: TimeInterval?
    private var lastFetchFailed = false

    /// Based on the most recent request: failed -> unreachable, over 2.5s -> slow, else ok.
    public func status() -> AddonStatus {
        if lastFetchFailed { return .unreachable }
        guard let l = lastLatency else { return cachedManifest == nil ? .unknown : .ok }
        return l > 2.5 ? .slow : .ok
    }

    private func fetchData(_ url: URL, timeout: TimeInterval, retries: Int) async throws -> Data {
        let t0 = Date()
        do {
            let data = try await fetchDataRaw(url, timeout: timeout, retries: retries)
            lastLatency = Date().timeIntervalSince(t0)
            lastFetchFailed = false
            return data
        } catch {
            // Only transport failures and 5xx count against the add-on (a 404 for one title doesn't).
            if let e = error as? URLError, e.code != .cancelled { lastFetchFailed = true }
            else if case AddonError.http(let code) = error, code >= 500 { lastFetchFailed = true }
            throw error
        }
    }

    private func fetchDataRaw(_ url: URL, timeout: TimeInterval, retries: Int) async throws -> Data {
        var attempt = 0
        while true {
            do {
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
                req.setValue("application/json", forHTTPHeaderField: "Accept")
                let (data, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw AddonError.http(http.statusCode)
                }
                return data
            } catch let error as URLError where attempt < retries
                && [.timedOut, .networkConnectionLost, .notConnectedToInternet].contains(error.code) {
                attempt += 1
                try await Task.sleep(for: .milliseconds(400))
            }
        }
    }
}

// MARK: - Wire format

struct CatalogDTO: Decodable {
    struct Meta: Decodable {
        let id: String
        let type: String?
        let name: String?
        let poster: String?
    }
    let metas: [Lossy<Meta>]?
}

struct MetaDTO: Decodable {
    struct Video: Decodable {
        let id: String
        let title: String?
        let name: String?
        let season: FlexInt?
        let episode: FlexInt?
        let thumbnail: String?
        let overview: String?
    }
    struct Meta: Decodable {
        let id: String
        let type: String?
        let name: String?
        let poster: String?
        let background: String?
        let description: String?
        let genres: Lossy<[String]>?
        let releaseInfo: FlexString?
        let videos: [Lossy<Video>]?
    }
    let meta: Meta?
}

/// Decodes to nil instead of failing, so one odd entry can't discard the whole list.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// A whole number an add-on may send as 3, 3.0 or "3". Anything else is nil, not an error.
struct FlexInt: Decodable {
    let value: Int?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { value = i }
        else if let s = try? c.decode(String.self) { value = Int(s.trimmingCharacters(in: .whitespaces)) }
        else { value = (try? c.decode(Double.self)).flatMap { Int(exactly: $0.rounded()) } }
    }
}

/// Text an add-on may send as "2021" or 2021.
struct FlexString: Decodable {
    let value: String?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s } else { value = (try? c.decode(Int.self)).map(String.init) }
    }
}

struct StreamDTO: Decodable {
    struct Sub: Decodable { let url: String?; let lang: String? }
    struct Hints: Decodable {
        struct Proxy: Decodable { let request: [String: String]? }
        let proxyHeaders: Proxy?
    }
    let name: String?
    let title: String?
    let description: String?
    let url: String?
    let externalUrl: String?
    let ytId: String?
    let infoHash: String?
    let subtitles: [Sub]?
    let behaviorHints: Hints?
}

struct SubtitlesDTO: Decodable {
    let subtitles: [Lossy<StreamDTO.Sub>]?
}

struct StreamsDTO: Decodable {
    let streams: [Lossy<StreamDTO>]?
}

// MARK: - Stream parsing

extension StreamSource {
    private static let unplayable: Set<String> = ["mkv", "avi", "wmv", "flv", "webm", "ogv", "ogg", "m2ts"]
    private static let qualityRegex = try? NSRegularExpression(pattern: #"(?i)\b(2160|1440|1080|720|576|480|360)p\b|\b(4k)\b"#)

    private static let audioLanguages = [
        "English", "Arabic", "Hindi", "French", "Spanish", "German", "Italian", "Japanese", "Korean", "Russian",
        "Turkish", "Portuguese", "Chinese", "Tamil", "Telugu", "Malayalam", "Kannada", "Bengali", "Urdu",
        "Persian", "Dutch", "Polish", "Thai", "Indonesian",
    ]
    private static let audioTags: [(pattern: String, label: String)] = [
        ("dual[ ._-]?audio", "Dual Audio"), ("multi[ ._-]?(audio|lang\\w*)", "Multi Audio"),
        ("atmos", "Atmos"), ("truehd", "TrueHD"), ("dts", "DTS"), ("(ddp|dd\\+|e-?ac-?3)", "DD+"),
        ("(dd|ac-?3)", "DD"), ("aac", "AAC"), ("opus", "Opus"), ("[257]\\.[01]", "$0"),
    ]

    /// Audio hints the add-on put in the stream text: languages ("English subs" is ignored), tracks, codec, channels.
    static func parseAudio(_ text: String) -> String? {
        func has(_ pattern: String) -> String? {
            guard let r = text.range(of: "(?i)\\b" + pattern + "(?![A-Za-z0-9])", options: .regularExpression) else { return nil }
            return String(text[r])
        }
        var parts: [String] = []
        for lang in audioLanguages where has(lang + "(?![ ._-]*(sub|cc))") != nil { parts.append(lang) }
        for tag in audioTags {
            guard let hit = has(tag.pattern) else { continue }
            parts.append(tag.label == "$0" ? hit : tag.label)
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func parseQuality(_ text: String) -> Int? {
        guard let re = qualityRegex else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = re.firstMatch(in: text, range: range) else { return nil }
        if m.range(at: 2).location != NSNotFound { return 2160 }
        if let r = Range(m.range(at: 1), in: text) { return Int(text[r]) }
        return nil
    }

    /// nil for anything that isn't a plain http(s) URL (torrents, YouTube ids, browser-only links).
    static func make(from d: StreamDTO, addonID: String, addonName: String, base: URL) -> StreamSource? {
        guard let url = URL.lenient(d.url), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }

        func firstLine(_ s: String?) -> String? {
            s?.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) }
        }
        let server = [firstLine(d.title), firstLine(d.name), Optional(addonName)]
            .compactMap { $0 }.first { !$0.isEmpty }?
            .replacingOccurrences(of: " (proxy)", with: "") ?? addonName

        let ext = url.pathExtension.lowercased()
        let relayed = url.host == base.host && url.path.hasPrefix("/hls/")
        let kind: Kind = ext == "m3u8" || url.absoluteString.lowercased().contains(".m3u8") ? .hls : (relayed ? .relayed : .direct)

        let text = [d.title, d.description, d.name].compactMap { $0 }.joined(separator: " ")
        let subs = (d.subtitles ?? []).compactMap { s -> Subtitle? in
            guard let u = URL.lenient(s.url) else { return nil }
            return Subtitle(language: s.lang ?? "und", url: u)
        }

        return StreamSource(
            addonID: addonID, addonName: addonName, server: server,
            detail: d.description ?? d.title, kind: kind, url: url,
            headers: d.behaviorHints?.proxyHeaders?.request ?? [:],
            subtitles: subs, quality: parseQuality(text),
            avFriendly: !unplayable.contains(ext),
            audio: parseAudio(text)
        )
    }
}

// MARK: - Tiny TTL cache (actor-confined)

/// Expired entries are dropped when read, and swept in one pass whenever the cache grows past
/// `sweepThreshold`, so keys that are never read again (old searches, skipped pages) don't pile up.
struct TTLCache<Value> {
    let ttl: TimeInterval
    private var store: [String: (stamp: Date, value: Value)] = [:]
    private static var sweepThreshold: Int { 200 }

    init(ttl: TimeInterval) { self.ttl = ttl }

    mutating func get(_ key: String) -> Value? {
        guard let entry = store[key] else { return nil }
        if Date().timeIntervalSince(entry.stamp) < ttl { return entry.value }
        store[key] = nil
        return nil
    }

    mutating func set(_ key: String, _ value: Value) {
        let now = Date()
        if store.count >= Self.sweepThreshold {
            store = store.filter { now.timeIntervalSince($0.value.stamp) < ttl }
        }
        store[key] = (now, value)
    }

    mutating func remove(_ key: String) { store[key] = nil }
}

// MARK: - Disk cache (last good manifests and first catalog pages)

/// Lives in Caches/ (the system may purge it, which only costs one slow launch). Files are keyed by a stable hash
/// of the manifest URL; removing an add-on deletes its folder.
enum AddonDiskCache {
    private static let root: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("AddonCache.v1", isDirectory: true)
    }()

    private static func dir(_ manifestURL: URL) -> URL {
        root.appendingPathComponent(fnv(manifestURL.absoluteString), isDirectory: true)
    }

    /// FNV-1a 64-bit. `String.hashValue` is randomised per launch, so it can't name files.
    static func fnv(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    static func read(_ manifestURL: URL, _ name: String) -> Data? {
        try? Data(contentsOf: dir(manifestURL).appendingPathComponent(name))
    }

    /// Written off the caller's thread; a failed write just means no cache next launch.
    static func write(_ manifestURL: URL, _ name: String, _ data: Data) {
        let d = dir(manifestURL)
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try? data.write(to: d.appendingPathComponent(name), options: .atomic)
        }
    }

    static func remove(_ manifestURL: URL) {
        let d = dir(manifestURL)
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: d) }
    }
}

/// On-disk form of `CatalogItem` (which isn't Codable).
fileprivate struct CachedItem: Codable {
    var itemID: String
    var type: String
    var name: String
    var poster: String?
    var addonID: String
    var addonName: String
    var catalogName: String?
}

fileprivate extension CachedItem {
    init(_ i: CatalogItem) {
        self.init(itemID: i.itemID, type: i.type, name: i.name, poster: i.poster?.absoluteString,
                  addonID: i.addonID, addonName: i.addonName, catalogName: i.catalogName)
    }

    var item: CatalogItem {
        CatalogItem(itemID: itemID, type: type, name: name, poster: .lenient(poster),
                    addonID: addonID, addonName: addonName, catalogName: catalogName)
    }
}
