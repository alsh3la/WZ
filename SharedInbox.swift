//
//  SharedInbox.swift
//  Grim
//
//  Created by rs on 15/10/2026.
//


//
//  SharedInbox.swift
//  Add this file to BOTH targets (Grim and ShareExtension).
//
//  The share extension can't write into the app's Documents folder, so it drops
//  files into a folder inside a shared App Group container instead. The app then
//  moves them into Documents when it opens (grim://import) or the next time it
//  launches.
//
//  Setup: Signing & Capabilities → + Capability → App Groups, in BOTH targets,
//  with the same group ID as `AppGroup.literal` (AppGroup.swift).
//

import Foundation

enum SharedInbox {

    /// Resolved at runtime (see AppGroup.swift / AppGroupResolver.swift), so it still
    /// matches the signed entitlement when SideStore/AltStore add a team suffix.
    static var appGroupID: String { AppGroup.id }

    /// Imported files land here, inside the app's Documents folder
    /// (nil = Documents root, where the Library / Music / Watch tabs look).
    static let destinationSubfolder: String? = nil

    /// A batch still being written by the extension carries this suffix; the app ignores it.
    static let incomingExtension = "incoming"

    /// Unfinished batches older than this are assumed abandoned (extension killed) and deleted.
    static let staleAfter: TimeInterval = 60 * 60

    private static let terminalFileName = "terminal-input.txt"

    // MARK: Shared container

    static var inboxRoot: URL? {
        AppGroup.containerURL?
            .appendingPathComponent("ShareInbox", isDirectory: true)
    }

    /// A fresh folder for one share action (extension side).
    static func makeBatch() throws -> URL {
        guard let root = inboxRoot else { throw SharedInboxError.noAppGroup }
        let batch = root.appendingPathComponent("\(UUID().uuidString).\(incomingExtension)", isDirectory: true)
        try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        return batch
    }

    /// Marks a batch complete (extension side) so the app may import it. Atomic rename.
    @discardableResult
    static func finish(_ batch: URL) throws -> URL {
        let done = batch.deletingPathExtension()
        try FileManager.default.moveItem(at: batch, to: done)
        return done
    }

    // MARK: Text snippets & terminal

    /// Default file name (no extension) for shared text: its first line, or a timestamp.
    static func suggestedTextName(for text: String) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let cleaned = sanitizedFileName(firstLine.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))
        if !cleaned.isEmpty { return cleaned }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return "Note \(formatter.string(from: Date()))"
    }

    static func looksLikeMarkdown(_ text: String) -> Bool {
        text.hasPrefix("#") || text.contains("```") || text.contains("](")
    }

    static func sanitizedFileName(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|\n\r\t")
        let cleaned = name.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return String(cleaned.prefix(60)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    @discardableResult
    static func writeText(_ text: String, name: String, markdown: Bool, into batch: URL) throws -> URL {
        var base = sanitizedFileName(name)
        if base.isEmpty { base = suggestedTextName(for: text) }
        let url = uniqueURL(in: batch, name: "\(base).\(markdown ? "md" : "txt")")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Extension side: leave text for the mini terminal (picked up via grim://terminal).
    static func stageTerminalText(_ text: String) throws {
        guard let root = inboxRoot else { throw SharedInboxError.noAppGroup }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try text.write(to: root.appendingPathComponent(terminalFileName), atomically: true, encoding: .utf8)
    }

    /// App side: returns the staged terminal text (if any) and deletes it.
    static func takeTerminalText() -> String? {
        guard let url = inboxRoot?.appendingPathComponent(terminalFileName),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        try? FileManager.default.removeItem(at: url)
        return text
    }

    /// `name`, or "name 2", "name 3"... if something with that name already exists in `dir`.
    static func uniqueURL(in dir: URL, name: String) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(name)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }

        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        repeat {
            let numbered = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = dir.appendingPathComponent(numbered)
            n += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }

    // MARK: App side

    struct ImportResult {
        var names: [String] = []
        var failed = 0
        var count: Int { names.count }
    }

    /// Moves everything waiting in the shared inbox into Documents. Safe to call any time.
    @discardableResult
    static func importAll() -> ImportResult {
        var result = ImportResult()
        let fm = FileManager.default
        guard let root = inboxRoot, fm.fileExists(atPath: root.path) else { return result }

        var destination = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let sub = destinationSubfolder, !sub.isEmpty {
            destination.appendPathComponent(sub, isDirectory: true)
            try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
        }

        let batches = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                   options: [.skipsHiddenFiles])) ?? []
        for batch in batches {
            // Only batch folders (the staged terminal text file lives in the same root).
            guard (try? batch.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }

            // Still being copied by the extension: skip, unless it was abandoned.
            if batch.pathExtension == incomingExtension {
                let modified = (try? batch.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                if Date().timeIntervalSince(modified) > staleAfter { try? fm.removeItem(at: batch) }
                continue
            }
            let items = (try? fm.contentsOfDirectory(at: batch, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles])) ?? []
            for item in items {
                let target = uniqueURL(in: destination, name: item.lastPathComponent)
                do {
                    try fm.moveItem(at: item, to: target)
                    result.names.append(target.lastPathComponent)
                } catch {
                    result.failed += 1
                }
            }
            try? fm.removeItem(at: batch)
        }
        return result
    }
}

enum SharedInboxError: LocalizedError {
    case noAppGroup
    var errorDescription: String? {
        switch self {
        case .noAppGroup:
            return "The App Group isn't set up. Enable it on both the app and the share extension."
        }
    }
}
