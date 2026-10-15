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
//  with the same group ID as `appGroupID` below.
//

import Foundation

enum SharedInbox {

    /// Must match the App Group enabled on the app AND the share extension.
    static let appGroupID = "group.com.RS.Grrim"

    /// Imported files land here, inside the app's Documents folder
    /// (nil = Documents root, where the Library / Music / Watch tabs look).
    static let destinationSubfolder: String? = nil

    // MARK: Shared container

    static var inboxRoot: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent("ShareInbox", isDirectory: true)
    }

    /// A fresh folder for one share action (extension side).
    static func makeBatch() throws -> URL {
        guard let root = inboxRoot else { throw SharedInboxError.noAppGroup }
        let batch = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        return batch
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

        let batches = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                   options: [.skipsHiddenFiles])) ?? []
        for batch in batches {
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
