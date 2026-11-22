//
//  ThunderScopes.swift
//  Where Thunder is allowed to read and write.
//
//  Granted scopes = Documents (the Library) + every mounted folder that resolves. Mount bookmarks
//  are owned by LibraryMounts (security-scoped bookmark store, stale refresh, scopes opened once
//  per mount and closed on unmount). Thunder never keeps its own copy of those bookmarks; it asks
//  LibraryMounts to revalidate and builds a guard from what resolves.
//
//  The guard resolves symlinks of the deepest existing ancestor, standardizes, strips /private,
//  and prefix-checks on a "/" boundary, so ".." tricks and symlinks pointing outside are refused.
//

import Foundation

nonisolated struct ThunderScopeGuard: Hashable, Sendable {
    /// Canonical, lowercased root paths.
    let roots: [String]
    let rootURLs: [URL]

    init(roots: [URL]) {
        rootURLs = roots
        self.roots = roots.map { Self.canonical($0) }
    }

    /// Library + mounted folders that resolve right now.
    static func current() -> ThunderScopeGuard {
        ThunderScopeGuard(roots: ThunderScopes.grantedRoots())
    }

    func contains(_ url: URL) -> Bool {
        let p = Self.canonical(url)
        return roots.contains { p == $0 || p.hasPrefix($0 + "/") }
    }

    /// Throws unless `url` (existing or not) lies inside a granted scope.
    @discardableResult
    func check(_ url: URL) throws -> URL {
        guard contains(url) else {
            ThunderLog.scopes.error("Blocked path outside scopes: \(url.path, privacy: .private)")
            throw ThunderError.outsideScope(url.path)
        }
        return url
    }

    /// The granted root that contains `url` (longest match).
    func root(for url: URL) -> URL? {
        let p = Self.canonical(url)
        var best: (Int, URL)?
        for (i, r) in roots.enumerated() where p == r || p.hasPrefix(r + "/") {
            if best == nil || r.count > roots[best!.0].count { best = (i, rootURLs[i]) }
        }
        return best?.1
    }

    /// Resolves symlinks in the deepest existing ancestor, then appends the missing tail.
    static func canonical(_ url: URL) -> String {
        let fm = FileManager.default
        var existing = url.standardizedFileURL
        var tail: [String] = []
        while !fm.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            tail.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath()
        for c in tail { resolved.appendPathComponent(c) }
        return ThunderNaming.key(resolved)
    }
}

nonisolated enum ThunderScopes {
    nonisolated struct RootStatus: Hashable, Sendable, Identifiable {
        let url: URL
        let isLibrary: Bool
        let available: Bool
        var id: URL { url }
        var title: String { isLibrary ? "Library" : url.lastPathComponent }
    }

    /// Documents + reachable mounted folders.
    static func grantedRoots() -> [URL] {
        [ThunderPaths.documents] + LibraryMounts.shared.mountedURLs().filter { reachable($0) }
    }

    static func status() -> [RootStatus] {
        let docs = RootStatus(url: ThunderPaths.documents, isLibrary: true, available: true)
        let mounts = LibraryMounts.shared.mountedURLs().map {
            RootStatus(url: $0, isLibrary: false,
                       available: LibraryMounts.shared.isResolved($0) && reachable($0))
        }
        return [docs] + mounts
    }

    /// The folder exists and can be listed (not offline, permission still valid).
    static func reachable(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return false }
        return (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil
    }

    /// Re-resolves every mount bookmark (refreshing stale ones) and reports the result.
    @discardableResult
    static func revalidate() -> [RootStatus] {
        LibraryMounts.shared.revalidate()
        let s = status()
        for r in s where !r.available {
            ThunderLog.scopes.notice("Mount unavailable: \(r.url.lastPathComponent, privacy: .private)")
        }
        return s
    }

    /// Balanced access for a security-scoped URL the user picked (e.g. an imported .thunder file).
    static func withAccess<T>(_ url: URL, _ body: () throws -> T) rethrows -> T {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        return try body()
    }

    /// Resolves a rule scope against the context. Returns only roots inside the guard.
    static func resolve(_ ref: ThunderScopeRef, context: ThunderContext, within g: ThunderScopeGuard) -> URL? {
        let url: URL
        switch ref {
        case .context:
            url = context.folder
        case .library(let rel):
            url = rel.isEmpty ? ThunderPaths.documents
                              : ThunderPaths.documents.appendingPathComponent(rel, isDirectory: true)
        case .mounted(let root, let sub):
            let key = ThunderNaming.key(URL(fileURLWithPath: root))
            let live = context.mountedRoots.first { ThunderNaming.key($0) == key }
                ?? context.mountedRoots.first { $0.lastPathComponent == (root as NSString).lastPathComponent }
            guard let base = live else { return nil }
            url = sub.isEmpty ? base : base.appendingPathComponent(sub, isDirectory: true)
        }
        guard g.contains(url), reachable(url) else { return nil }
        return url
    }

    /// Builds a scope reference for a folder (used when saving a rule from the current folder).
    static func reference(for folder: URL) -> ThunderScopeRef {
        let docs = ThunderPaths.documents.standardizedFileURL.path
        let p = folder.standardizedFileURL.path
        if p == docs { return .library("") }
        if p.hasPrefix(docs + "/") { return .library(String(p.dropFirst(docs.count + 1))) }
        for m in LibraryMounts.shared.mountedURLs() {
            let mp = m.standardizedFileURL.path
            if p == mp { return .mounted(root: mp, sub: "") }
            if p.hasPrefix(mp + "/") { return .mounted(root: mp, sub: String(p.dropFirst(mp.count + 1))) }
        }
        return .context
    }
}
