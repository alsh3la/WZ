//
//  CobaltInstance.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  CobaltDirectory.swift
//  cobalt.directory: instance model, JSON feed, rendered-page-text parser,
//  and the live "find best instance" probe.
//
//  cobalt.directory sits behind Cloudflare. The plain JSON request sometimes
//  gets through; when it doesn't, CobaltDirectoryChallengeRequiredError is
//  thrown and the UI shows a real, visible WKWebView (DirectoryChallengeSheet)
//  that clears the check and hands back the page's rendered text, which
//  `parseDirectoryPageText` turns into rows.
//

import Foundation
import Combine

// MARK: - Instance model

struct CobaltInstance: Decodable, Identifiable {
    var id: String { api }
    let api: String
    let frontend: String?
    let version: String?
    let turnstile: Bool
    let online: Bool
    let score: Double?

    enum CodingKeys: String, CodingKey { case api, frontend, version, turnstile, online, score }

    // turnstile/online default to false rather than failing the whole entry
    // if the directory omits a key or sends null.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(String.self, forKey: .api)
        frontend = try c.decodeIfPresent(String.self, forKey: .frontend)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        turnstile = try c.decodeIfPresent(Bool.self, forKey: .turnstile) ?? false
        online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
        score = try c.decodeIfPresent(Double.self, forKey: .score)
    }
}

extension CobaltInstance {
    /// Builds an instance by round-tripping through the real decoder (the
    /// custom `init(from:)` suppresses the memberwise init).
    init?(api: String, frontend: String?, version: String?, turnstile: Bool, online: Bool, score: Double?) {
        struct Seed: Encodable {
            let api: String, frontend: String?, version: String?
            let turnstile: Bool, online: Bool, score: Double?
        }
        let seed = Seed(api: api, frontend: frontend, version: version,
                        turnstile: turnstile, online: online, score: score)
        guard let data = try? JSONEncoder().encode(seed),
              let decoded = try? JSONDecoder().decode(CobaltInstance.self, from: data) else { return nil }
        self = decoded
    }
}

/// A directory entry plus the columns that only exist in the rendered page.
struct CobaltDirectoryRow: Identifiable, Equatable {
    var id: String { instance.api }
    let instance: CobaltInstance
    var uptime: String?
    var codebase: String?
    var servicesWorking: Int?
    var servicesTotal: Int?

    init(instance: CobaltInstance, uptime: String? = nil, codebase: String? = nil,
         servicesWorking: Int? = nil, servicesTotal: Int? = nil) {
        self.instance = instance
        self.uptime = uptime
        self.codebase = codebase
        self.servicesWorking = servicesWorking
        self.servicesTotal = servicesTotal
    }

    /// 0…1 — the directory's score, else the services ratio.
    var scoreFraction: Double? {
        if let score = instance.score { return score > 1 ? score / 100 : score }
        if let w = servicesWorking, let t = servicesTotal, t > 0 { return Double(w) / Double(t) }
        return nil
    }

    var servicesLabel: String? {
        guard let w = servicesWorking, let t = servicesTotal else { return nil }
        return "\(w)/\(t) services"
    }

    static func == (lhs: CobaltDirectoryRow, rhs: CobaltDirectoryRow) -> Bool {
        lhs.id == rhs.id && lhs.instance.online == rhs.instance.online
    }
}

// MARK: - JSON feed

private struct CobaltDirectoryResponse: Decodable {
    let data: [CobaltInstance]

    private enum CodingKeys: String, CodingKey { case data }

    // Element-by-element, so one malformed entry drops only itself.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var instances: [CobaltInstance] = []
        var entries = try c.nestedUnkeyedContainer(forKey: .data)
        var guardCount = 0
        while !entries.isAtEnd, guardCount < 2000 {
            guardCount += 1
            if let instance = try? entries.decode(CobaltInstance.self) {
                instances.append(instance)
            } else {
                _ = try? entries.decode(AnyDecodable.self) // advance past the bad element
            }
        }
        data = instances
    }
}

private struct AnyDecodable: Decodable {
    init(from decoder: Decoder) throws { _ = try decoder.singleValueContainer() }
}

extension CobaltAPI {

    /// Loads the directory once and splits it into Official / Community rows.
    /// Throws `CobaltDirectoryChallengeRequiredError` if Cloudflare intervenes.
    static func loadDirectory() async throws -> (official: [CobaltDirectoryRow], community: [CobaltDirectoryRow]) {
        guard let apiURL = URL(string: "https://cobalt.directory/api/tests"),
              let pageURL = URL(string: "https://cobalt.directory/") else {
            throw CobaltError.message("cobalt.directory URL is invalid.")
        }
        guard let data = try? await fetchDirectoryJSONPlain(url: apiURL) else {
            throw CobaltDirectoryChallengeRequiredError(pageURL: pageURL, apiURL: apiURL)
        }
        let instances = try parseDirectoryFeed(data)
        return (filterOfficial(instances).map { CobaltDirectoryRow(instance: $0) },
                filterCommunity(instances).map { CobaltDirectoryRow(instance: $0) })
    }

    private static func fetchDirectoryJSONPlain(url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 8
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw CobaltError.message("Directory request failed.")
        }
        let trimmed = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{") || trimmed.hasPrefix("[") else {
            throw CobaltError.message("Cloudflare interstitial.") // HTML, not JSON
        }
        return data
    }

    static func parseDirectoryFeed(_ data: Data) throws -> [CobaltInstance] {
        do {
            return try JSONDecoder().decode(CobaltDirectoryResponse.self, from: data).data
        } catch is DecodingError {
            let excerpt = String(String(data: data, encoding: .utf8)?.prefix(160) ?? "")
            throw CobaltError.message("cobalt.directory sent JSON in an unexpected format: \(excerpt)")
        }
    }

    /// Official instances share the "cobalt.tools" frontend.
    static func filterOfficial(_ instances: [CobaltInstance]) -> [CobaltInstance] {
        instances
            .filter { $0.frontend == "cobalt.tools" }
            .sorted { ($0.score ?? 0) > ($1.score ?? 0) }
    }

    /// Community instances: everything else that's online, best 15. Their
    /// owners generally intend third-party use, so they skip the extra
    /// anti-automation protection official hosts apply.
    static func filterCommunity(_ instances: [CobaltInstance]) -> [CobaltInstance] {
        Array(
            instances
                .filter { $0.frontend != "cobalt.tools" && $0.online }
                .sorted { ($0.score ?? 0) > ($1.score ?? 0) }
                .prefix(15)
        )
    }
}

// MARK: - Page-text parser

extension CobaltAPI {

    /// Parses `document.body.innerText` from https://cobalt.directory/.
    /// Tables are `Frontend · API · Version · Uptime · Turnstile · Codebase ·
    /// Services · Score`, flattened to whitespace-separated cells with no
    /// reliable line layout — so this tokenizes the blob, anchors on the one
    /// unmistakable cell (a semver version) and reads the rest relative to it.
    static func parseDirectoryPageText(_ text: String) -> (official: [CobaltDirectoryRow], community: [CobaltDirectoryRow]) {
        let normalized = text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
        let tokens = normalized.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return ([], []) }

        var communityStart = Int.max
        for i in tokens.indices.dropLast() where tokens[i] == "Community" && tokens[i + 1] == "Instances" {
            communityStart = i
            break
        }

        var official: [CobaltDirectoryRow] = []
        var community: [CobaltDirectoryRow] = []
        var seen = Set<String>()

        var i = 0
        while i < tokens.count {
            guard isVersion(tokens[i]) else { i += 1; continue }

            var api: String?
            var frontend: String?
            if i >= 1, isHost(tokens[i - 1]) { api = tokens[i - 1] }
            if i >= 2, isHost(tokens[i - 2]) { frontend = tokens[i - 2] }
            guard let apiHost = api, !seen.contains(apiHost) else { i += 1; continue }

            var j = i + 1

            var uptimeParts: [String] = []
            while j < tokens.count, isUptimePiece(tokens[j]) {
                uptimeParts.append(tokens[j])
                j += 1
            }

            var turnstile = false
            if j < tokens.count, let flag = boolMark(tokens[j]) {
                turnstile = flag
                j += 1
            }

            var codebase: String?
            if j < tokens.count, tokens[j].contains("/"), !isServicesRatio(tokens[j]) {
                codebase = tokens[j]
                j += 1
            }

            var working: Int?
            var total: Int?
            if j < tokens.count, isServicesRatio(tokens[j]) {
                let parts = tokens[j].split(separator: "/")
                working = Int(parts[0]); total = Int(parts[1])
                j += 1
            }
            var score: Double?
            if j < tokens.count, tokens[j].hasSuffix("%"), let pct = Double(tokens[j].dropLast()) {
                score = pct
                j += 1
            }

            // A 0-service / 0% row is effectively dead — mark it offline so it dims.
            let online = (total.map { _ in (working ?? 0) > 0 } ?? true) && (score.map { $0 > 0 } ?? true)

            guard let instance = CobaltInstance(api: apiHost, frontend: frontend, version: tokens[i],
                                                turnstile: turnstile, online: online, score: score) else {
                i = max(j, i + 1); continue
            }
            let row = CobaltDirectoryRow(instance: instance,
                                         uptime: uptimeParts.isEmpty ? nil : uptimeParts.joined(separator: " "),
                                         codebase: codebase,
                                         servicesWorking: working,
                                         servicesTotal: total)
            seen.insert(apiHost)
            if i >= communityStart { community.append(row) } else { official.append(row) }
            i = max(j, i + 1)
        }

        let byScore: (CobaltDirectoryRow, CobaltDirectoryRow) -> Bool = {
            ($0.scoreFraction ?? 0, $0.instance.api) > ($1.scoreFraction ?? 0, $1.instance.api)
        }
        return (official.sorted(by: byScore), community.sorted(by: byScore))
    }

    private static func isVersion(_ t: String) -> Bool {
        let parts = t.split(separator: ".")
        guard parts.count >= 2, parts.count <= 4 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    private static func isHost(_ t: String) -> Bool {
        guard t.contains("."), !t.hasSuffix("%"), t.count > 3 else { return false }
        guard !t.contains("/"), !t.contains(":"), !t.contains(",") else { return false }
        return t.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }
            && !isVersion(t)
    }

    private static func isUptimePiece(_ t: String) -> Bool {
        let body = t.hasSuffix(",") ? String(t.dropLast()) : t
        guard let unit = body.last, "dhms".contains(unit) else { return false }
        let number = body.dropLast()
        return !number.isEmpty && number.allSatisfy(\.isNumber)
    }

    private static func isServicesRatio(_ t: String) -> Bool {
        let parts = t.split(separator: "/")
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    private static func boolMark(_ t: String) -> Bool? {
        if t.contains("✅") || t.contains("✔") { return true }
        if t.contains("❌") || t.contains("✖") || t.contains("❎") { return false }
        return nil
    }
}

// MARK: - Find Best probe

/// Walks candidates live (CobaltAPI.testInstance) until one answers, so the
/// list can show which instance is being tested and ✓/✗ results as they land.
/// No-Turnstile instances go before Turnstile ones of equal health.
@MainActor
final class CobaltInstanceProbe: ObservableObject {

    /// api → whether it answered. Absent = never probed.
    @Published private(set) var results: [String: Bool] = [:]
    @Published private(set) var probing: String?
    @Published private(set) var isRunning = false
    @Published private(set) var progress: (index: Int, total: Int)?
    @Published private(set) var status: Status?

    enum Status: Equatable {
        case found(api: String)
        case exhausted(tried: Int)
        case stopped(tried: Int)

        var isSuccess: Bool { if case .found = self { return true }; return false }

        var message: String {
            switch self {
            case .found(let api):
                return "Found a working instance: \(api) — review and tap Save."
            case .exhausted(let tried):
                return "None of the \(tried) best-rated instances responded just now — try again shortly, or pick one manually."
            case .stopped(let tried):
                return "Stopped after \(tried) \(tried == 1 ? "instance" : "instances")."
            }
        }
    }

    private var task: Task<Void, Never>?

    func run(_ rows: [CobaltDirectoryRow], limit: Int = 8, onFound: @escaping (CobaltDirectoryRow) -> Void) {
        guard !isRunning else { return }
        let candidates = Array(Self.probeOrder(rows).prefix(limit))
        guard !candidates.isEmpty else { return }

        status = nil
        isRunning = true
        task = Task { [weak self] in
            var tried = 0
            for (offset, row) in candidates.enumerated() {
                if Task.isCancelled { break }
                guard let self else { return }
                self.probing = row.instance.api
                self.progress = (offset + 1, candidates.count)

                let works = await CobaltAPI.testInstance(baseURL: "https://\(row.instance.api)/")
                if Task.isCancelled { break }
                tried += 1
                self.results[row.instance.api] = works

                if works {
                    self.finish(.found(api: row.instance.api))
                    onFound(row)
                    return
                }
            }
            self?.finish(Task.isCancelled ? .stopped(tried: tried) : .exhausted(tried: tried))
        }
    }

    func cancel() {
        task?.cancel()
        if isRunning { finish(.stopped(tried: results.count)) }
    }

    /// Clear results when the list reloads, so stale ✓/✗ don't outlive it.
    func reset() {
        cancel()
        results = [:]
        status = nil
    }

    private func finish(_ status: Status) {
        self.status = status
        isRunning = false
        probing = nil
        progress = nil
        task = nil
    }

    /// Directory-online first, then no-Turnstile, then healthiest.
    static func probeOrder(_ rows: [CobaltDirectoryRow]) -> [CobaltDirectoryRow] {
        rows.sorted { a, b in
            if a.instance.online != b.instance.online { return a.instance.online }
            if a.instance.turnstile != b.instance.turnstile { return !a.instance.turnstile }
            return (a.scoreFraction ?? 0) > (b.scoreFraction ?? 0)
        }
    }
}
