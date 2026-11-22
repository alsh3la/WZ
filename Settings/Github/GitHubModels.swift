//
//  GitHubModels.swift
//  Grim
//
//  GitHub tool: value types shared by the uploader screen, the Gist editor and the clone service.
//
//  • GitHubUploadPhase / GitHubGistPhase / GitHubClonePhase / GitHubReleasesPhase: UI state machines
//  • GitHubCloneRecord: what's on disk per "owner/repo" (branch, last commit SHA, pull date)
//  • GitHubUploadRecord: upload history entry (UserDefaults "github_upload_history")
//  • GitHubReleaseInfo / GitHubReleaseAsset: parsed GitHub Releases API responses
//  • GitHubUploaderSettings: primary + secondary repo, tags, active slot (per GitHub account)
//  • UpdateGistTarget: the Gist the update editor writes and AppUpdateChecker reads
//  • GitHubGistSummary: one Gist in the picker
//  • GitHubAPIError: errors with readable messages
//

import SwiftUI

// MARK: - Upload Progress State
enum GitHubUploadPhase: Equatable {
    case idle
    case creatingRelease
    case fetchingRelease
    case uploading(fileName: String)
    case success(fileName: String, tagName: String, downloadURL: String)
    case failure(message: String)

    var isActive: Bool {
        switch self {
        case .creatingRelease, .fetchingRelease, .uploading: return true
        default: return false
        }
    }

    var statusText: String {
        switch self {
        case .idle:                          return "Ready to upload."
        case .creatingRelease:               return "Creating release…"
        case .fetchingRelease:               return "Checking existing release…"
        case .uploading(let name):           return "Uploading \(name)…"
        case .success(let name, let tag, _): return "✅ \(name) uploaded to \(tag)."
        case .failure(let msg):              return "❌ \(msg)"
        }
    }

    var statusColor: Color {
        switch self {
        case .success: return .green
        case .failure: return .red
        default:       return .secondary
        }
    }
}

// MARK: - Gist Phase
enum GitHubGistPhase: Equatable {
    case idle
    case loading
    case saving
    case success(message: String)
    case failure(message: String)

    var isActive: Bool {
        self == .loading || self == .saving
    }
}

// MARK: - Clone Phase
/// Shared by the Clone card and Clone Automation (GitHubCloneService).
enum GitHubClonePhase: Equatable {
    case idle
    case checking
    case downloading
    case extracting
    case upToDate
    case success(message: String)
    case failure(message: String)

    var isActive: Bool {
        switch self {
        case .checking, .downloading, .extracting: return true
        default: return false
        }
    }

    var buttonText: String {
        switch self {
        case .checking:    return "Checking for Updates…"
        case .downloading: return "Downloading…"
        case .extracting:  return "Extracting…"
        default:           return ""
        }
    }

    /// One-line result for the automation summary.
    var summary: String {
        switch self {
        case .idle:                return "Not run"
        case .checking:            return "Checking…"
        case .downloading:         return "Downloading…"
        case .extracting:          return "Extracting…"
        case .upToDate:            return "Up to date"
        case .success:             return "Updated"
        case .failure(let message): return message
        }
    }
}

// MARK: - Clone Record
/// Persisted so the Clone card can show what's already on disk (branch, last
/// commit, when it was pulled) and so "Pull New Updates" can skip the
/// download entirely when nothing has changed upstream.
struct GitHubCloneRecord: Codable {
    var owner:        String
    var repo:         String
    var branch:       String
    var lastSHA:      String
    var lastPulledAt: Date
}

// MARK: - Upload History Record
struct GitHubUploadRecord: Codable, Identifiable {
    let id:          UUID
    let fileName:    String
    let downloadURL: String
    let tagName:     String
    let date:        Date

    init(fileName: String, downloadURL: String, tagName: String) {
        self.id          = UUID()
        self.fileName    = fileName
        self.downloadURL = downloadURL
        self.tagName     = tagName
        self.date        = Date()
    }
}

// MARK: - Release Models
struct GitHubReleaseAsset: Identifiable {
    let id:          Int
    let name:        String
    let downloadURL: String
    let size:        Int       // bytes

    var sizeLabel: String {
        let mb = Double(size) / 1_048_576
        return mb >= 1 ? String(format: "%.1f MB", mb)
                       : String(format: "%.0f KB", Double(size) / 1024)
    }
}

struct GitHubReleaseInfo: Identifiable {
    let id:         Int
    let tagName:    String
    let name:       String
    let body:       String
    let prerelease: Bool
    let draft:      Bool
    let publishedAt: String   // raw ISO string — formatted on display
    let htmlURL:    String
    let assets:     [GitHubReleaseAsset]

    var publishedLabel: String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fmt.date(from: publishedAt) {
            let rel = RelativeDateTimeFormatter()
            rel.unitsStyle = .abbreviated
            return rel.localizedString(for: date, relativeTo: Date())
        }
        return publishedAt
    }
}

enum GitHubReleasesPhase: Equatable {
    case idle, loading, loaded, failure(String)
}

// MARK: - Settings Model
struct GitHubUploaderSettings: Codable {
    // Primary repo
    var owner:   String = ""
    var repo:    String = ""
    var tagName: String = "v1.0.0"
    // Secondary repo (optional)
    var secondaryOwner:   String = ""
    var secondaryRepo:    String = ""
    var secondaryTagName: String = "v1.0.0"
    // Active slot: 0 = primary, 1 = secondary
    var activeSlot: Int = 0

    var activeOwner:    String { activeSlot == 0 ? owner   : secondaryOwner }
    var activeRepoName: String { activeSlot == 0 ? repo    : secondaryRepo }
    var activeTagName:  String { activeSlot == 0 ? tagName : secondaryTagName }
    var hasSecondary:   Bool   { !secondaryOwner.isEmpty && !secondaryRepo.isEmpty }

    // Per-slot access (Clone card + Clone Automation work on either repo, independent of activeSlot)
    func owner(for slot: Int) -> String    { slot == 0 ? owner : secondaryOwner }
    func repoName(for slot: Int) -> String { slot == 0 ? repo  : secondaryRepo }
    func isConfigured(slot: Int) -> Bool   { !owner(for: slot).isEmpty && !repoName(for: slot).isEmpty }

    /// Per account: "github_uploader_settings.<account id>" (GitHubAccounts.swift).
    static var storageKey: String { GitHubTokenStore.settingsKey(for: GitHubTokenStore.activeID) }

    /// Settings of the active account.
    static func load() -> GitHubUploaderSettings {
        GitHubTokenStore.migrateIfNeeded()
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode(GitHubUploaderSettings.self, from: data) else { return GitHubUploaderSettings() }
        return saved
    }

    /// Saves for the active account.
    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

// MARK: - Selected Gist (shared with AppUpdateChecker)
/// The Gist the "Update Info" editor pushes to and the in-app update checker reads from.
/// Persisted so picking a new Gist in the GitHub tool also repoints update checks.
struct UpdateGistTarget: Codable, Equatable {
    var id:       String
    var fileName: String
    var owner:    String

    static let storageKey = "github_gist_target"
    static let fallback = UpdateGistTarget(id: "d6274028b4d0b4f248c53092e432cb28",
                                           fileName: "Grim_update.Json",
                                           owner: "alsh3la")

    /// Always-latest raw URL (no commit hash in the path).
    var rawURL: String {
        let user = owner.isEmpty ? "" : "\(owner)/"
        return "https://gist.githubusercontent.com/\(user)\(id)/raw/\(fileName)"
    }

    static func load() -> UpdateGistTarget {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode(UpdateGistTarget.self, from: data),
           !saved.id.isEmpty, !saved.fileName.isEmpty {
            return saved
        }
        return fallback
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

struct GitHubGistSummary: Identifiable, Equatable {
    let id:          String
    let description: String
    let owner:       String
    let files:       [String]
    let isPublic:    Bool
    let updatedAt:   String
}

// MARK: - Error Type
enum GitHubAPIError: LocalizedError {
    case invalidURL
    case invalidResponse
    case httpError(Int, String)
    case missingField(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:              return "Constructed an invalid URL."
        case .invalidResponse:         return "Unexpected response from GitHub."
        case .httpError(let c, let s): return "GitHub returned HTTP \(c) while \(s)."
        case .missingField(let f):     return "Missing '\(f)' in GitHub response."
        }
    }
}
