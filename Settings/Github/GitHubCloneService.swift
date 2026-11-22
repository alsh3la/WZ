//
//  GitHubCloneService.swift
//  Grim
//
//  GitHub tool: Clone / Pull and Clone Automation.
//
//  • GitHubCloneService (@MainActor, shared): per-repo progress + records, clone-or-pull
//    (default branch → latest SHA → skip if unchanged → zipball → extract into My Files →
//    "GitHub Clones" via GitHubCloneBridge), and the automation runner.
//  • GitHubCloneAutomation / GitHubCloneInterval: which repos (Primary / Secondary) and how often
//    (UserDefaults "github_clone_automation").
//  • GitHubRedirectDelegate: re-attaches Authorization on the api → codeload redirect so private
//    repos download.
//
//  Triggers: launch / foreground and a 15-minute check while the app is open. Start once at launch
//  with GitHubCloneService.shared.start() (opening the GitHub screen also starts it).
//

import SwiftUI
import UIKit

// MARK: - Clone Automation Settings

enum GitHubCloneInterval: String, Codable, CaseIterable, Identifiable {
    case everyOpen, sixHours, twelveHours, daily, weekly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .everyOpen:   return "Every Open"
        case .sixHours:    return "Every 6 Hours"
        case .twelveHours: return "Every 12 Hours"
        case .daily:       return "Daily"
        case .weekly:      return "Weekly"
        }
    }

    var seconds: TimeInterval {
        switch self {
        case .everyOpen:   return 0
        case .sixHours:    return 6 * 3_600
        case .twelveHours: return 12 * 3_600
        case .daily:       return 24 * 3_600
        case .weekly:      return 7 * 24 * 3_600
        }
    }
}

struct GitHubCloneAutomation: Codable, Equatable {
    var enabled = false
    var includePrimary = true
    var includeSecondary = false
    var interval: GitHubCloneInterval = .daily
    var lastRun: Date?

    static let storageKey = "github_clone_automation"

    init() {}

    private enum CodingKeys: String, CodingKey { case enabled, includePrimary, includeSecondary, interval, lastRun }

    /// Tolerant: missing keys keep their defaults, so adding options later never resets the setup.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled          = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        includePrimary   = try c.decodeIfPresent(Bool.self, forKey: .includePrimary) ?? true
        includeSecondary = try c.decodeIfPresent(Bool.self, forKey: .includeSecondary) ?? false
        interval         = try c.decodeIfPresent(GitHubCloneInterval.self, forKey: .interval) ?? .daily
        lastRun          = try c.decodeIfPresent(Date.self, forKey: .lastRun)
    }

    func targets(_ s: GitHubUploaderSettings) -> [(owner: String, repo: String)] {
        var out: [(owner: String, repo: String)] = []
        if includePrimary, s.isConfigured(slot: 0) { out.append((s.owner, s.repo)) }
        if includeSecondary, s.hasSecondary,
           !out.contains(where: { $0.owner == s.secondaryOwner && $0.repo == s.secondaryRepo }) {
            out.append((s.secondaryOwner, s.secondaryRepo))
        }
        return out
    }

    func hasTargets(_ s: GitHubUploaderSettings) -> Bool { !targets(s).isEmpty }

    var nextRunLabel: String {
        guard enabled else { return "off" }
        if interval == .everyOpen { return "on next open" }
        guard let lastRun else { return "on next open" }
        let next = lastRun.addingTimeInterval(interval.seconds)
        if next <= Date() { return "on next open" }
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .abbreviated
        return rel.localizedString(for: next, relativeTo: Date())
    }
}

// MARK: - Clone Service (manual clones + automation)

/// Owns clone records and per-repo progress, performs clone / pull, and runs Clone Automation.
///
/// Automation triggers: app launch / return to foreground, plus a 15-minute check while the app
/// is open. Call `GitHubCloneService.shared.start()` once at launch (e.g. in the App's `.task`);
/// opening the GitHub screen also starts it. No background mode or extra entitlement is needed.
@MainActor
final class GitHubCloneService: ObservableObject {
    static let shared = GitHubCloneService()

    enum Trigger { case open, timer, manual }

    @Published private(set) var records: [String: GitHubCloneRecord] = [:]
    @Published private(set) var phases: [String: GitHubClonePhase] = [:]
    @Published var automation = GitHubCloneAutomation() {
        didSet { if automation != oldValue { saveAutomation() } }
    }
    @Published private(set) var autoRunning = false
    @Published private(set) var lastAutoSummary: String?
    @Published private(set) var lastAutoFailed = false

    private static let recordsKey = "github_clone_records"
    private static let tick: Duration = .seconds(15 * 60)

    private var started = false
    private var activeObserver: NSObjectProtocol?
    private var ticker: Task<Void, Never>?

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.recordsKey),
           let saved = try? JSONDecoder().decode([String: GitHubCloneRecord].self, from: data) {
            records = saved
        }
        if let data = UserDefaults.standard.data(forKey: GitHubCloneAutomation.storageKey),
           let saved = try? JSONDecoder().decode(GitHubCloneAutomation.self, from: data) {
            automation = saved
        }
    }

    func phase(for key: String) -> GitHubClonePhase { phases[key] ?? .idle }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await GitHubCloneService.shared.runAutomationIfDue(.open) }
        }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tick)
                guard !Task.isCancelled else { return }
                if UIApplication.shared.applicationState == .active {
                    await self?.runAutomationIfDue(.timer)
                }
            }
        }
        Task { await runAutomationIfDue(.open) }
    }

    // MARK: Automation

    func runAutomationIfDue(_ trigger: Trigger) async {
        guard trigger == .manual || automation.enabled, !autoRunning else { return }
        if trigger != .manual {
            if automation.interval == .everyOpen {
                guard trigger == .open else { return }
            } else if let last = automation.lastRun,
                      Date().timeIntervalSince(last) < automation.interval.seconds {
                return
            }
        }

        let token = GitHubTokenStore.load()
        guard !token.isEmpty else {
            lastAutoSummary = "Save a GitHub token to use Clone Automation."
            lastAutoFailed = true
            return
        }
        let targets = automation.targets(GitHubUploaderSettings.load())
        guard !targets.isEmpty else {
            lastAutoSummary = "Turn on Primary or Secondary to choose what to pull."
            lastAutoFailed = true
            return
        }

        autoRunning = true
        defer { autoRunning = false }
        var lines: [String] = []
        var failed = false
        for t in targets {
            let result = await cloneOrPull(owner: t.owner, repo: t.repo, token: token)
            if case .failure = result { failed = true }
            lines.append("\(t.owner)/\(t.repo): \(result.summary)")
        }
        automation.lastRun = Date()
        lastAutoSummary = lines.joined(separator: "\n")
        lastAutoFailed = failed
    }

    // MARK: Clone / Pull

    /// Clones (or, if already cloned, pulls updates for) `owner/repo`:
    /// 1. Resolves the default branch and its latest commit SHA.
    /// 2. If that SHA matches what's already on disk, stops early (`.upToDate`).
    /// 3. Otherwise downloads the repo's zipball and extracts it over the
    ///    previous copy in My Files → "GitHub Clones", then records the new SHA.
    @discardableResult
    func cloneOrPull(owner: String, repo: String, token: String) async -> GitHubClonePhase {
        guard !owner.isEmpty, !repo.isEmpty, !token.isEmpty else { return .idle }
        let key = "\(owner)/\(repo)"
        if let current = phases[key], current.isActive { return current }

        let headers: [String: String] = [
            "Authorization":        "Bearer \(token)",
            "Accept":               "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28"
        ]

        phases[key] = .checking
        let result: GitHubClonePhase
        do {
            let branch    = try await fetchDefaultBranch(owner: owner, repo: repo, headers: headers)
            let latestSHA = try await fetchLatestCommitSHA(owner: owner, repo: repo, branch: branch, headers: headers)

            let destination = GitHubCloneBridge.folder(owner: owner, repo: repo)
            let alreadyOnDisk = FileManager.default.fileExists(atPath: destination.path)

            if let existing = records[key], existing.lastSHA == latestSHA, alreadyOnDisk {
                phases[key] = .upToDate
                return .upToDate
            }

            phases[key] = .downloading
            let zipURL = try await downloadZipball(owner: owner, repo: repo, ref: branch, token: token)

            phases[key] = .extracting
            try await Task.detached(priority: .userInitiated) {
                try GitHubCloneBridge.installZipball(at: zipURL, into: destination)
            }.value
            try? FileManager.default.removeItem(at: zipURL)

            records[key] = GitHubCloneRecord(owner: owner, repo: repo, branch: branch,
                                             lastSHA: latestSHA, lastPulledAt: Date())
            saveRecords()
            GitHubCloneBridge.postDownloaded()

            result = .success(message: alreadyOnDisk
                ? "Pulled the latest \(branch) of \(key) into My Files → GitHub Clones."
                : "Cloned \(key)@\(branch) into My Files → GitHub Clones.")
        } catch let e as GitHubAPIError {
            result = .failure(message: e.localizedDescription)
        } catch {
            result = .failure(message: error.localizedDescription)
        }
        phases[key] = result
        return result
    }

    private func saveRecords() {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: Self.recordsKey)
        }
    }

    private func saveAutomation() {
        if let data = try? JSONEncoder().encode(automation) {
            UserDefaults.standard.set(data, forKey: GitHubCloneAutomation.storageKey)
        }
    }

    // MARK: GitHub API

    private func fetchDefaultBranch(
        owner: String, repo: String, headers: [String: String]
    ) async throws -> String {
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)") else {
            throw GitHubAPIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.allHTTPHeaderFields = headers
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.invalidResponse }
        guard http.statusCode == 200 else {
            throw GitHubAPIError.httpError(http.statusCode, "fetching repository info")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let branch = json["default_branch"] as? String else {
            throw GitHubAPIError.missingField("default_branch")
        }
        return branch
    }

    private func fetchLatestCommitSHA(
        owner: String, repo: String, branch: String, headers: [String: String]
    ) async throws -> String {
        let encodedBranch = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? branch
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/commits/\(encodedBranch)") else {
            throw GitHubAPIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.allHTTPHeaderFields = headers
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.invalidResponse }
        guard http.statusCode == 200 else {
            throw GitHubAPIError.httpError(http.statusCode, "fetching latest commit")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sha = json["sha"] as? String else {
            throw GitHubAPIError.missingField("sha")
        }
        return sha
    }

    /// Downloads the repo's zipball for `ref` to a temp file and returns its URL.
    /// api.github.com responds to this endpoint with a redirect to
    /// codeload.github.com; URLSession strips custom headers like
    /// Authorization on cross-host redirects by default, which would silently
    /// break this for private repos, so a small delegate re-attaches it.
    private func downloadZipball(owner: String, repo: String, ref: String, token: String) async throws -> URL {
        let encodedRef = ref.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ref
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/zipball/\(encodedRef)") else {
            throw GitHubAPIError.invalidURL
        }
        var req = URLRequest(url: url)
        let authHeader = "Bearer \(token)"
        req.setValue(authHeader,                     forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json",  forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28",                   forHTTPHeaderField: "X-GitHub-Api-Version")

        let delegate = GitHubRedirectDelegate(authHeader: authHeader)
        let session  = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (tempURL, response) = try await session.download(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw GitHubAPIError.httpError(code, "downloading repository archive")
        }

        // session.download's temp file is deleted once this function returns,
        // so move it somewhere that survives until we've extracted it.
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(owner)-\(repo)-\(UUID().uuidString).zip")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tempURL, to: dest)
        return dest
    }
}

// MARK: - Redirect-Preserving Session Delegate

/// GitHub's zipball endpoint (api.github.com) responds with an HTTP redirect
/// to codeload.github.com. Because that's a different host, URLSession's
/// default redirect handling drops sensitive headers such as Authorization
/// before following it — which silently breaks archive downloads for private
/// repositories. Re-attaching the header here fixes that.
final class GitHubRedirectDelegate: NSObject, URLSessionTaskDelegate {
    private let authHeader: String

    init(authHeader: String) {
        self.authHeader = authHeader
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                     willPerformHTTPRedirection response: HTTPURLResponse,
                     newRequest request: URLRequest) async -> URLRequest? {
        var redirected = request
        redirected.setValue(authHeader, forHTTPHeaderField: "Authorization")
        return redirected
    }
}
