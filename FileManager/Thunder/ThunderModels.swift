//
//  ThunderModels.swift
//  Thunder: file organizing + automation engine for the Library.
//
//  Codable, versioned model: rules (condition tree + ordered actions), plans, settings,
//  file facts, errors and logging. Everything here is value-typed, Sendable and nonisolated
//  (the project defaults to MainActor isolation).
//

import Foundation
import UniformTypeIdentifiers
import CryptoKit
import os

// MARK: - Logging

nonisolated enum ThunderLog {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "Grim"
    static let engine     = Logger(subsystem: subsystem, category: "Thunder.Engine")
    static let planner    = Logger(subsystem: subsystem, category: "Thunder.Planner")
    static let ops        = Logger(subsystem: subsystem, category: "Thunder.FileOps")
    static let journal    = Logger(subsystem: subsystem, category: "Thunder.Journal")
    static let index      = Logger(subsystem: subsystem, category: "Thunder.Index")
    static let automation = Logger(subsystem: subsystem, category: "Thunder.Automation")
    static let store      = Logger(subsystem: subsystem, category: "Thunder.Store")
    static let scopes     = Logger(subsystem: subsystem, category: "Thunder.Scopes")
    static let duplicates = Logger(subsystem: subsystem, category: "Thunder.Duplicates")
}

// MARK: - Paths

nonisolated enum ThunderPaths {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Application Support/Thunder (created on demand).
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Thunder", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Shared with LibraryTrash: Documents/.Trash/<uuid>/<item>.
    static var trash: URL { documents.appendingPathComponent(".Trash", isDirectory: true) }

    /// Hidden temp-hop prefix. Hidden names are never enumerated.
    static let tempPrefix = ".thunder-tmp-"
}

// MARK: - Errors

nonisolated enum ThunderError: LocalizedError, Sendable, Hashable {
    case outsideScope(String)
    case scopeUnavailable(String)
    case notFound(String)
    case collision(String)
    case verifyFailed(String)
    case invalidName(String)
    case invalidTemplate(String)
    case unsupportedArchive(String)
    case permission(String)
    case cancelled
    case io(String, String)
    case decode(String)
    case journal(String)
    case ruleNotFound(String)
    case needsFirstRun(String)

    var errorDescription: String? {
        switch self {
        case .outsideScope(let p):       return "“\(Self.name(p))” is outside the folders Thunder may change."
        case .scopeUnavailable(let p):   return "The folder “\(Self.name(p))” isn't available right now."
        case .notFound(let p):           return "“\(Self.name(p))” no longer exists."
        case .collision(let p):          return "An item named “\(Self.name(p))” already exists."
        case .verifyFailed(let p):       return "The copy of “\(Self.name(p))” didn't match the original."
        case .invalidName(let n):        return "“\(n)” isn't a valid file name."
        case .invalidTemplate(let t):    return "The name template “\(t)” can't be used."
        case .unsupportedArchive(let p): return "“\(Self.name(p))” isn't an archive Thunder can extract."
        case .permission(let p):         return "Thunder isn't allowed to change “\(Self.name(p))”."
        case .cancelled:                 return "The run was cancelled."
        case .io(let p, let m):          return "“\(Self.name(p))”: \(m)"
        case .decode(let m):             return "Couldn't read Thunder data: \(m)"
        case .journal(let m):            return "The Thunder history couldn't be saved: \(m)"
        case .ruleNotFound(let n):       return "The rule “\(n)” doesn't exist anymore."
        case .needsFirstRun(let n):      return "“\(n)” hasn't been previewed and run in Thunder yet."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .outsideScope:
            return "Pick a destination inside the Library or inside a mounted folder."
        case .scopeUnavailable:
            return "Reconnect the drive or open the folder in the Files app, then mount it again if needed."
        case .notFound:
            return "Refresh the folder and run the rule again; Thunder plans from what is on disk now."
        case .collision:
            return "Choose “Keep Both” or “Replace” in the rule's conflict setting, or rename the existing item."
        case .verifyFailed:
            return "The original was kept. Check free space on the destination and try again."
        case .invalidName:
            return "Remove “/” and “:” and keep the name under 255 bytes."
        case .invalidTemplate:
            return "Check that every “{” has a matching “}” and that each token is listed in the editor."
        case .unsupportedArchive:
            return "Only standard .zip files can be extracted. Encrypted and zip64 archives aren't supported."
        case .permission:
            return "Unmount and mount the folder again from Import ▸ Mount Folder to renew access."
        case .cancelled:
            return "Completed steps are in History and can be undone."
        case .io:
            return "Make sure the item isn't open elsewhere and that there is free space, then try again."
        case .decode:
            return "Export your rules if you can, then delete and re-import them."
        case .journal:
            return "Free some space on the device. Runs are paused until history can be written."
        case .ruleNotFound:
            return "Open Thunder and pick the rule again."
        case .needsFirstRun:
            return "Open Thunder, preview the rule and run it once. Rules that move files to Trash only run from the app while “Confirm destructive actions” is on."
        }
    }

    private static func name(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.isEmpty ? path : last
    }

    /// Maps Foundation / POSIX errors to actionable Thunder errors.
    static func wrap(_ error: Error, path: URL) -> ThunderError {
        if let t = error as? ThunderError { return t }
        if error is CancellationError { return .cancelled }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return .notFound(path.path)
            case NSFileWriteFileExistsError:                       return .collision(path.path)
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return .permission(path.path)
            default: break
            }
        }
        if ns.domain == NSPOSIXErrorDomain {
            switch Int32(ns.code) {
            case ENOENT:          return .notFound(path.path)
            case EEXIST:          return .collision(path.path)
            case EACCES, EPERM:   return .permission(path.path)
            default: break
            }
        }
        return .io(path.path, ns.localizedDescription)
    }
}

// MARK: - Matching primitives

nonisolated struct ThunderTextMatch: Codable, Hashable, Sendable {
    nonisolated enum Mode: String, Codable, CaseIterable, Sendable {
        case contains, equals, prefix, suffix, regex, glob

        var title: String {
            switch self {
            case .contains: return "contains"
            case .equals:   return "is"
            case .prefix:   return "starts with"
            case .suffix:   return "ends with"
            case .regex:    return "matches regex"
            case .glob:     return "matches pattern"
            }
        }
    }

    var mode: Mode
    var pattern: String
    var caseSensitive: Bool

    init(_ mode: Mode, _ pattern: String, caseSensitive: Bool = false) {
        self.mode = mode
        self.pattern = pattern
        self.caseSensitive = caseSensitive
    }
}

nonisolated enum ThunderCompare: String, Codable, CaseIterable, Sendable {
    case lt, le, eq, ne, ge, gt

    var symbol: String {
        switch self {
        case .lt: return "<"
        case .le: return "≤"
        case .eq: return "="
        case .ne: return "≠"
        case .ge: return "≥"
        case .gt: return ">"
        }
    }

    func test<T: Comparable>(_ a: T, _ b: T) -> Bool {
        switch self {
        case .lt: return a < b
        case .le: return a <= b
        case .eq: return a == b
        case .ne: return a != b
        case .ge: return a >= b
        case .gt: return a > b
        }
    }
}

nonisolated enum ThunderDateField: String, Codable, CaseIterable, Sendable {
    case created, modified, added

    var title: String {
        switch self {
        case .created:  return "Created"
        case .modified: return "Modified"
        case .added:    return "Added"
        }
    }
}

nonisolated enum ThunderAudioField: String, Codable, CaseIterable, Sendable {
    case artist, album, year
}

/// Broad file category, used for {kind}, the "Kind" condition and rule packs.
nonisolated enum ThunderKind: String, Codable, CaseIterable, Sendable {
    case images, videos, audio, documents, archives, code, subtitles, text, other

    var folderName: String {
        switch self {
        case .images:    return "Images"
        case .videos:    return "Videos"
        case .audio:     return "Audio"
        case .documents: return "Documents"
        case .archives:  return "Archives"
        case .code:      return "Code"
        case .subtitles: return "Subtitles"
        case .text:      return "Text"
        case .other:     return "Other"
        }
    }

    static let subtitleExts: Set<String> = ["srt", "vtt", "ass", "ssa", "sub", "lrc"]
    static let codeExts: Set<String> = [
        "swift", "js", "ts", "jsx", "tsx", "css", "html", "htm", "py", "sh", "c", "h", "m", "mm", "cpp", "hpp",
        "java", "kt", "go", "rs", "rb", "php", "sql", "gpc", "json", "yml", "yaml", "toml", "xml", "plist"
    ]
    static let textExts: Set<String> = ["txt", "md", "log", "csv", "ini", "conf", "rtf"]
    static let documentExts: Set<String> = ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers",
                                            "key", "epub", "odt", "ods"]
    static let archiveExts: Set<String> = ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz"]

    static func of(typeIdentifier: String?, ext rawExt: String) -> ThunderKind {
        let ext = rawExt.lowercased()
        if subtitleExts.contains(ext) { return .subtitles }
        if codeExts.contains(ext) { return .code }
        if archiveExts.contains(ext) { return .archives }
        if documentExts.contains(ext) { return .documents }
        if textExts.contains(ext) { return .text }
        let type = typeIdentifier.flatMap { UTType($0) } ?? UTType(filenameExtension: ext)
        guard let type else { return .other }
        if type.conforms(to: .image) { return .images }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .videos }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) { return .archives }
        if type.conforms(to: .sourceCode) { return .code }
        if type.conforms(to: .pdf) || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet) {
            return .documents
        }
        if type.conforms(to: .text) { return .text }
        return .other
    }
}

// MARK: - Condition tree

nonisolated indirect enum ThunderCondition: Codable, Hashable, Sendable {
    case always
    case all([ThunderCondition])
    case any([ThunderCondition])
    case not(ThunderCondition)
    /// UTType conformance, e.g. "public.image".
    case conformsTo(String)
    case category(ThunderKind)
    case ext([String])
    case name(ThunderTextMatch)
    case size(ThunderCompare, Int64)
    case date(ThunderDateField, ThunderCompare, Date)
    /// Age in days: `.age(.modified, .gt, 30)` = modified more than 30 days ago.
    case age(ThunderDateField, ThunderCompare, Int)
    /// Path relative to the scope root (e.g. "Downloads/Old/file.zip").
    case path(ThunderTextMatch)
    case parent(ThunderTextMatch)
    case hasTag(String)
    case exifDate(ThunderCompare, Date)
    case exifCamera(ThunderTextMatch)
    case exifHasGPS(Bool)
    case audio(ThunderAudioField, ThunderTextMatch)
    /// Seconds.
    case videoDuration(ThunderCompare, Double)
    /// Pixel height (720, 1080, 2160…).
    case videoHeight(ThunderCompare, Int)
    case isDuplicate

    /// Metadata the condition needs loaded before it can be evaluated.
    var needs: ThunderMetadataNeeds {
        switch self {
        case .all(let c), .any(let c): return c.reduce(into: []) { $0.formUnion($1.needs) }
        case .not(let c):              return c.needs
        case .exifDate, .exifCamera, .exifHasGPS: return .exif
        case .audio:                   return .audio
        case .videoDuration, .videoHeight: return .video
        default:                       return []
        }
    }

    var usesDuplicates: Bool {
        switch self {
        case .all(let c), .any(let c): return c.contains { $0.usesDuplicates }
        case .not(let c):              return c.usesDuplicates
        case .isDuplicate:             return true
        default:                       return false
        }
    }
}

nonisolated struct ThunderMetadataNeeds: OptionSet, Codable, Hashable, Sendable {
    let rawValue: Int
    init(rawValue: Int) { self.rawValue = rawValue }
    static let exif  = ThunderMetadataNeeds(rawValue: 1 << 0)
    static let audio = ThunderMetadataNeeds(rawValue: 1 << 1)
    static let video = ThunderMetadataNeeds(rawValue: 1 << 2)
}

// MARK: - Actions

nonisolated enum ThunderDateSource: String, Codable, CaseIterable, Sendable {
    case exifToBoth, exifToModified, createdToModified, modifiedToCreated

    var title: String {
        switch self {
        case .exifToBoth:        return "Photo date → created & modified"
        case .exifToModified:    return "Photo date → modified"
        case .createdToModified: return "Created → modified"
        case .modifiedToCreated: return "Modified → created"
        }
    }
}

nonisolated enum ThunderAction: Codable, Hashable, Sendable {
    /// Folder template. "~/…" = from the Library root, otherwise relative to the rule's scope root.
    case move(to: String)
    case copy(to: String)
    /// Name template; the original extension is always kept.
    case rename(String)
    /// Moves the file next to a file with the same base name and one of these extensions.
    case moveBesideMatch(extensions: [String])
    case tag(add: [String], remove: [String])
    case trash
    /// Destination folder template (nil = next to the archive).
    case extract(to: String?, trashArchive: Bool)
    case createFolder(String)
    case setDates(ThunderDateSource)

    var title: String {
        switch self {
        case .move:            return "Move"
        case .copy:            return "Copy"
        case .rename:          return "Rename"
        case .moveBesideMatch: return "Move Next to Match"
        case .tag:             return "Tag"
        case .trash:           return "Move to Trash"
        case .extract:         return "Extract"
        case .createFolder:    return "Create Folder"
        case .setDates:        return "Set Dates"
        }
    }

    var symbol: String {
        switch self {
        case .move:            return "folder"
        case .copy:            return "doc.on.doc"
        case .rename:          return "pencil"
        case .moveBesideMatch: return "link"
        case .tag:             return "tag"
        case .trash:           return "trash"
        case .extract:         return "archivebox"
        case .createFolder:    return "folder.badge.plus"
        case .setDates:        return "calendar"
        }
    }

    var isDestructive: Bool {
        switch self {
        case .trash: return true
        case .extract(_, let trashArchive): return trashArchive
        default: return false
        }
    }

    var templates: [String] {
        switch self {
        case .move(let t), .copy(let t), .rename(let t), .createFolder(let t): return [t]
        case .extract(let t, _): return t.map { [$0] } ?? []
        default: return []
        }
    }
}

nonisolated enum ThunderConflictPolicy: String, Codable, CaseIterable, Sendable {
    case skip, keepBoth, replace, ask

    var title: String {
        switch self {
        case .skip:     return "Skip"
        case .keepBoth: return "Keep Both"
        case .replace:  return "Replace"
        case .ask:      return "Ask"
        }
    }
}

nonisolated enum ThunderTrigger: Codable, Hashable, Sendable {
    case manual
    case onImport
    case folderWatch
    /// Best effort (BGTaskScheduler); `hours` is the minimum interval.
    case scheduled(hours: Int)

    var title: String {
        switch self {
        case .manual:      return "Manual"
        case .onImport:    return "On Import"
        case .folderWatch: return "When Folder Changes"
        case .scheduled(let h): return h % 24 == 0 ? "Every \(h / 24) day\(h == 24 ? "" : "s")" : "Every \(h) h"
        }
    }

    var isAutomatic: Bool { self != .manual }
}

nonisolated enum ThunderScopeRef: Codable, Hashable, Sendable {
    /// Path relative to Documents ("" = Library root).
    case library(String)
    /// A mounted folder: last known absolute root path + sub path inside it.
    case mounted(root: String, sub: String)
    /// The folder Thunder was opened from.
    case context

    var title: String {
        switch self {
        case .library(let rel): return rel.isEmpty ? "Library" : "Library/\(rel)"
        case .mounted(let root, let sub):
            let name = (root as NSString).lastPathComponent
            return sub.isEmpty ? "Mount/\(name)" : "Mount/\(name)/\(sub)"
        case .context: return "Current Folder"
        }
    }
}

// MARK: - Rule

nonisolated struct ThunderRule: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var symbol: String
    var enabled: Bool
    var scopes: [ThunderScopeRef]
    var recursive: Bool
    var trigger: ThunderTrigger
    var condition: ThunderCondition
    var actions: [ThunderAction]
    var conflict: ThunderConflictPolicy
    var lowercaseExtensions: Bool
    /// False until the first confirmed (non-dry) run. Automations never run a rule that is still false.
    var hasRunOnce: Bool
    var lastRun: Date?
    var created: Date
    var modified: Date

    init(id: UUID = UUID(), name: String, symbol: String = "bolt.fill", enabled: Bool = true,
         scopes: [ThunderScopeRef] = [.context], recursive: Bool = true, trigger: ThunderTrigger = .manual,
         condition: ThunderCondition = .always, actions: [ThunderAction] = [],
         conflict: ThunderConflictPolicy = .keepBoth, lowercaseExtensions: Bool = false,
         hasRunOnce: Bool = false, lastRun: Date? = nil, created: Date = Date(), modified: Date = Date()) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.enabled = enabled
        self.scopes = scopes
        self.recursive = recursive
        self.trigger = trigger
        self.condition = condition
        self.actions = actions
        self.conflict = conflict
        self.lowercaseExtensions = lowercaseExtensions
        self.hasRunOnce = hasRunOnce
        self.lastRun = lastRun
        self.created = created
        self.modified = modified
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, symbol, enabled, scopes, recursive, trigger, condition, actions, conflict,
             lowercaseExtensions, hasRunOnce, lastRun, created, modified
    }

    /// Tolerant decoding: missing keys get defaults, so older files keep loading.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled Rule"
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? "bolt.fill"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        scopes = try c.decodeIfPresent([ThunderScopeRef].self, forKey: .scopes) ?? [.context]
        recursive = try c.decodeIfPresent(Bool.self, forKey: .recursive) ?? true
        trigger = try c.decodeIfPresent(ThunderTrigger.self, forKey: .trigger) ?? .manual
        condition = try c.decodeIfPresent(ThunderCondition.self, forKey: .condition) ?? .always
        actions = try c.decodeIfPresent([ThunderAction].self, forKey: .actions) ?? []
        conflict = try c.decodeIfPresent(ThunderConflictPolicy.self, forKey: .conflict) ?? .keepBoth
        lowercaseExtensions = try c.decodeIfPresent(Bool.self, forKey: .lowercaseExtensions) ?? false
        hasRunOnce = try c.decodeIfPresent(Bool.self, forKey: .hasRunOnce) ?? false
        lastRun = try c.decodeIfPresent(Date.self, forKey: .lastRun)
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        modified = try c.decodeIfPresent(Date.self, forKey: .modified) ?? Date()
    }

    /// Stable hash of what the rule does (condition + actions + naming options).
    /// Stamped on results so a second run skips them (idempotency).
    var fingerprint: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        enc.dateEncodingStrategy = .secondsSince1970
        let data = (try? enc.encode(ThunderRuleShape(condition: condition, actions: actions,
                                                     lowercaseExtensions: lowercaseExtensions))) ?? Data()
        let digest = SHA256.hash(data: data)
        return "\(id.uuidString.prefix(8)):" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    var needs: ThunderMetadataNeeds {
        var n = condition.needs
        for a in actions { for t in a.templates { n.formUnion(ThunderTemplate(t).needs) } }
        if actions.contains(where: { if case .setDates(let s) = $0 { return s == .exifToBoth || s == .exifToModified }; return false }) {
            n.insert(.exif)
        }
        return n
    }

    var hasDestructiveAction: Bool { actions.contains { $0.isDestructive } }
}

/// What a rule does, for its fingerprint.
nonisolated private struct ThunderRuleShape: Encodable {
    let condition: ThunderCondition
    let actions: [ThunderAction]
    let lowercaseExtensions: Bool
}

// MARK: - Settings

nonisolated struct ThunderSettings: Codable, Hashable, Sendable {
    /// Every rule's first run is a dry run (preview) and needs confirmation.
    var safeMode: Bool = true
    var confirmDestructive: Bool = true
    /// Runs that touch at least this many files ask first (with the count).
    var confirmThreshold: Int = 25
    var throttleOnLowPower: Bool = true
    var stopOnError: Bool = false
    var retentionRuns: Int = 50
    var retentionDays: Int = 30
    var automationEnabled: Bool = true

    init() {}

    private enum CodingKeys: String, CodingKey {
        case safeMode, confirmDestructive, confirmThreshold, throttleOnLowPower, stopOnError,
             retentionRuns, retentionDays, automationEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        safeMode = try c.decodeIfPresent(Bool.self, forKey: .safeMode) ?? true
        confirmDestructive = try c.decodeIfPresent(Bool.self, forKey: .confirmDestructive) ?? true
        confirmThreshold = try c.decodeIfPresent(Int.self, forKey: .confirmThreshold) ?? 25
        throttleOnLowPower = try c.decodeIfPresent(Bool.self, forKey: .throttleOnLowPower) ?? true
        stopOnError = try c.decodeIfPresent(Bool.self, forKey: .stopOnError) ?? false
        retentionRuns = try c.decodeIfPresent(Int.self, forKey: .retentionRuns) ?? 50
        retentionDays = try c.decodeIfPresent(Int.self, forKey: .retentionDays) ?? 30
        automationEnabled = try c.decodeIfPresent(Bool.self, forKey: .automationEnabled) ?? true
    }
}

// MARK: - File facts

nonisolated struct ThunderMetadata: Codable, Hashable, Sendable {
    var loaded: ThunderMetadataNeeds = []
    var exifDate: Date?
    var camera: String?
    var hasGPS: Bool?
    var pixelWidth: Int?
    var pixelHeight: Int?
    var artist: String?
    var album: String?
    var year: Int?
    var duration: Double?
}

nonisolated struct ThunderFileFacts: Codable, Hashable, Sendable, Identifiable {
    var url: URL
    /// The folder the scan started from (rule scope root).
    var scopeRoot: URL
    var isPackage: Bool
    var size: Int64
    var created: Date?
    var modified: Date?
    var added: Date?
    var typeIdentifier: String?
    var tags: [String]
    /// Rule fingerprints already applied to this item (xattr).
    var stamps: [String]
    var meta: ThunderMetadata

    var id: URL { url }
    var name: String { url.lastPathComponent }
    var ext: String { url.pathExtension }
    var baseName: String { url.deletingPathExtension().lastPathComponent }
    var parentName: String { url.deletingLastPathComponent().lastPathComponent }
    var kind: ThunderKind { ThunderKind.of(typeIdentifier: typeIdentifier, ext: ext) }

    /// Path relative to the scope root ("" when the item is the root itself).
    var relativePath: String {
        let root = scopeRoot.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        guard p.hasPrefix(root + "/") else { return name }
        return String(p.dropFirst(root.count + 1))
    }

    func date(_ field: ThunderDateField) -> Date? {
        switch field {
        case .created:  return created
        case .modified: return modified
        case .added:    return added ?? created
        }
    }

    /// Best "taken" date: photo date, then created, then modified.
    var bestDate: Date { meta.exifDate ?? created ?? modified ?? Date(timeIntervalSince1970: 0) }
}

// MARK: - Context

nonisolated struct ThunderContext: Hashable, Sendable {
    var folder: URL
    var selection: [URL]
    var mountedRoots: [URL]

    init(folder: URL, selection: [URL] = [], mountedRoots: [URL] = LibraryMounts.shared.mountedURLs()) {
        self.folder = folder
        self.selection = selection
        self.mountedRoots = mountedRoots
    }

    static func library() -> ThunderContext { ThunderContext(folder: ThunderPaths.documents) }
}

// MARK: - Plan

nonisolated struct ThunderPlannedOp: Codable, Hashable, Identifiable, Sendable {
    nonisolated enum Kind: String, Codable, Sendable {
        case move, copy, trash, tag, extract, createFolder, setDates
    }

    nonisolated enum Conflict: String, Codable, Sendable {
        case none
        /// Target exists; skipped by policy.
        case exists
        /// Two files wanted the same target; this one was renamed (Keep Both) or skipped.
        case duplicateTarget
        /// Target existed; this op uses a " (2)" name.
        case renamed
        /// Target exists and will be moved to Trash first.
        case replacing
        /// Policy "Ask": disabled until the user decides.
        case needsDecision
    }

    var id: UUID = UUID()
    var kind: Kind
    var source: URL
    var destination: URL?
    var ruleID: UUID
    var ruleFingerprint: String
    /// Original path of the file this op belongs to. Ops of one file run in order; if one is
    /// skipped or fails, the rest of that file's ops are skipped too.
    var chainKey: String
    var size: Int64 = 0
    var tagsAdd: [String] = []
    var tagsRemove: [String] = []
    var newCreated: Date? = nil
    var newModified: Date? = nil
    var trashArchive: Bool = false
    var conflict: Conflict = .none
    var replaceExisting: Bool = false
    var isTempHop: Bool = false
    var enabled: Bool = true
    /// Path to stamp with the rule fingerprint after this op succeeds.
    var stamp: URL? = nil
    /// Also stamp `source` (a copy's original stays where it is).
    var stampSource: Bool = false

    var isRename: Bool {
        kind == .move && destination?.deletingLastPathComponent().standardizedFileURL
            == source.deletingLastPathComponent().standardizedFileURL
    }

    var title: String {
        switch kind {
        case .move:         return isTempHop ? "Temporary rename" : (isRename ? "Rename" : "Move")
        case .copy:         return "Copy"
        case .trash:        return "Move to Trash"
        case .tag:          return "Tag"
        case .extract:      return "Extract"
        case .createFolder: return "Create Folder"
        case .setDates:     return "Set Dates"
        }
    }
}

nonisolated struct ThunderPlan: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var title: String
    var ruleIDs: [UUID]
    var ops: [ThunderPlannedOp]
    var scannedFiles: Int = 0
    var matchedFiles: Int = 0
    var alreadyDone: Int = 0
    var warnings: [String] = []

    var enabledOps: [ThunderPlannedOp] { ops.filter(\.enabled) }
    var isEmpty: Bool { !ops.contains { $0.enabled && !$0.isTempHop } }
    var conflictCount: Int { ops.filter { $0.conflict != .none && $0.conflict != .renamed }.count }
    var destructiveCount: Int { ops.filter { $0.enabled && ($0.kind == .trash || $0.replaceExisting || $0.trashArchive) }.count }
    var fileCount: Int { Set(ops.filter { $0.enabled && !$0.isTempHop }.map(\.chainKey)).count }
    var totalBytes: Int64 {
        ops.filter { $0.enabled && ($0.kind == .move || $0.kind == .copy) && !$0.isTempHop }.reduce(0) { $0 + $1.size }
    }
}
