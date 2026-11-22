//
//  ThunderFileOps.swift
//  The only place Thunder writes to disk.
//
//  • Every path is checked against ThunderScopeGuard first.
//  • NSFileCoordinator around every read/write (iCloud Drive / file providers in mounts).
//  • Same volume: move = rename. Cross volume: copy → verify (size + SHA-256 per file) → delete.
//  • Dates and xattrs are preserved (copyfile keeps them; dates are re-applied after a copy).
//  • Case-only renames go through a hidden temp hop.
//  • Collisions are never silent: replace = existing item moves to the in-app Trash first.
//  • Trash = Documents/.Trash/<uuid>/<item> (same layout as LibraryTrash, so the Library's
//    Trash screen lists and restores it) plus ".thunder-origin" with the absolute path, so items
//    from mounted folders restore to where they were.
//

import Foundation
import CryptoKit

nonisolated struct ThunderTrashRecord: Codable, Hashable, Sendable {
    var folder: URL
    var item: URL
    var original: URL
}

nonisolated struct ThunderMoveResult: Codable, Hashable, Sendable {
    var url: URL
    var displaced: ThunderTrashRecord?
    var crossVolume: Bool
}

// MARK: - Hashing

nonisolated enum ThunderHash {
    static let chunk = 1 << 20

    /// Streamed SHA-256 (1 MB chunks). Checks cancellation between chunks.
    static func sha256(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        var n = 0
        while let data = try h.read(upToCount: chunk), !data.isEmpty {
            hasher.update(data: data)
            n += 1
            if n % 16 == 0 { try Task.checkCancellation() }
        }
        return hex(hasher.finalize())
    }

    /// SHA-256 of the first and last `window` bytes (cheap pre-filter for duplicates).
    static func partial(_ url: URL, size: Int64, window: Int = 64 * 1024) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        if let head = try h.read(upToCount: window) { hasher.update(data: head) }
        if size > Int64(window * 2) {
            try h.seek(toOffset: UInt64(size - Int64(window)))
            if let tail = try h.read(upToCount: window) { hasher.update(data: tail) }
        }
        return hex(hasher.finalize())
    }

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - File operations

actor ThunderFileOps {
    private let scopeProvider: @Sendable () -> ThunderScopeGuard
    private var cachedScope: ThunderScopeGuard?

    init(scope: @escaping @Sendable () -> ThunderScopeGuard = { ThunderScopeGuard.current() }) {
        scopeProvider = scope
    }

    /// Call before a run: picks up mounts added or removed since last time.
    func refreshScopes() { cachedScope = scopeProvider() }

    private var scope: ThunderScopeGuard {
        if let s = cachedScope { return s }
        let s = scopeProvider()
        cachedScope = s
        return s
    }

    // MARK: Move / copy

    func move(_ src: URL, to dst: URL, replace: Bool) throws -> ThunderMoveResult {
        try scope.check(src)
        try scope.check(dst)
        let fm = FileManager.default
        guard fm.fileExists(atPath: src.path) else { throw ThunderError.notFound(src.path) }
        try createParent(of: dst)

        let caseOnly = ThunderNaming.key(src) == ThunderNaming.key(dst) && src.path != dst.path
        var displaced: ThunderTrashRecord?
        if !caseOnly && fm.fileExists(atPath: dst.path) {
            guard replace else { throw ThunderError.collision(dst.path) }
            displaced = try trash(dst)
        }
        let cross = !Self.sameVolume(src, dst.deletingLastPathComponent())
        do {
            if caseOnly {
                let tmp = src.deletingLastPathComponent().appendingPathComponent(ThunderPaths.tempPrefix + UUID().uuidString)
                try coordinatedMove(src, tmp)
                do { try coordinatedMove(tmp, dst) }
                catch { try? coordinatedMove(tmp, src); throw error }
            } else if cross {
                try crossVolumeMove(src, dst)
            } else {
                try coordinatedMove(src, dst)
            }
        } catch {
            if let displaced { _ = try? restore(displaced) }
            throw ThunderError.wrap(error, path: src)
        }
        ThunderLog.ops.debug("Moved \(src.lastPathComponent, privacy: .private) → \(dst.path, privacy: .private)")
        return ThunderMoveResult(url: dst, displaced: displaced, crossVolume: cross)
    }

    func copy(_ src: URL, to dst: URL, replace: Bool) throws -> ThunderMoveResult {
        try scope.check(src)
        try scope.check(dst)
        let fm = FileManager.default
        guard fm.fileExists(atPath: src.path) else { throw ThunderError.notFound(src.path) }
        try createParent(of: dst)
        var displaced: ThunderTrashRecord?
        if fm.fileExists(atPath: dst.path) {
            guard replace else { throw ThunderError.collision(dst.path) }
            displaced = try trash(dst)
        }
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(ThunderPaths.tempPrefix + UUID().uuidString)
        do {
            try coordinatedCopy(src, tmp)
            try Self.verify(src, tmp)
            try Self.copyDates(from: src, to: tmp)
            try fm.moveItem(at: tmp, to: dst)
        } catch {
            try? fm.removeItem(at: tmp)
            if let displaced { _ = try? restore(displaced) }
            throw ThunderError.wrap(error, path: src)
        }
        return ThunderMoveResult(url: dst, displaced: displaced,
                                 crossVolume: !Self.sameVolume(src, dst.deletingLastPathComponent()))
    }

    /// Moves `src` back to `original`; uses a " (2)" name if something else took the spot meanwhile.
    func moveBack(_ src: URL, to original: URL) throws -> URL {
        let fm = FileManager.default
        var target = original
        if fm.fileExists(atPath: target.path) && ThunderNaming.key(target) != ThunderNaming.key(src) {
            target = ThunderNaming.keepBoth(original) { !fm.fileExists(atPath: $0.path) }
        }
        return try move(src, to: target, replace: false).url
    }

    // MARK: Trash

    func trash(_ url: URL) throws -> ThunderTrashRecord {
        try scope.check(url)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { throw ThunderError.notFound(url.path) }
        let folder = ThunderPaths.trash.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let item = folder.appendingPathComponent(url.lastPathComponent)
        do {
            if Self.sameVolume(url, folder) { try coordinatedMove(url, item) }
            else { try crossVolumeMove(url, item) }
        } catch {
            try? fm.removeItem(at: folder)
            throw ThunderError.wrap(error, path: url)
        }
        let docs = ThunderPaths.documents.resolvingSymlinksInPath().standardizedFileURL.path
        let full = url.resolvingSymlinksInPath().standardizedFileURL.path
        let rel = full.hasPrefix(docs + "/") ? String(full.dropFirst(docs.count + 1)) : url.lastPathComponent
        try? rel.write(to: folder.appendingPathComponent(".origin"), atomically: true, encoding: .utf8)
        try? url.path.write(to: folder.appendingPathComponent(".thunder-origin"), atomically: true, encoding: .utf8)
        return ThunderTrashRecord(folder: folder, item: item, original: url)
    }

    func restore(_ record: ThunderTrashRecord) throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: record.item.path) else { throw ThunderError.notFound(record.item.path) }
        var target = record.original
        try scope.check(target)
        try createParent(of: target)
        if fm.fileExists(atPath: target.path) {
            target = ThunderNaming.keepBoth(target) { !fm.fileExists(atPath: $0.path) }
        }
        if Self.sameVolume(record.item, target.deletingLastPathComponent()) { try coordinatedMove(record.item, target) }
        else { try crossVolumeMove(record.item, target) }
        try? fm.removeItem(at: record.folder)
        return target
    }

    // MARK: Attributes

    func tags(_ url: URL) -> [String] { ThunderXattr.tags(url) }

    func setTags(_ url: URL, _ tags: [String]) throws {
        try scope.check(url)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ThunderError.notFound(url.path) }
        try ThunderXattr.setTags(url, tags)
    }

    func dates(_ url: URL) -> (created: Date?, modified: Date?) {
        let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return (v?.creationDate, v?.contentModificationDate)
    }

    func setDates(_ url: URL, created: Date?, modified: Date?) throws {
        try scope.check(url)
        var attrs: [FileAttributeKey: Any] = [:]
        if let created { attrs[.creationDate] = created }
        if let modified { attrs[.modificationDate] = modified }
        guard !attrs.isEmpty else { return }
        do { try FileManager.default.setAttributes(attrs, ofItemAtPath: url.path) }
        catch { throw ThunderError.wrap(error, path: url) }
    }

    func stamp(_ url: URL, _ fingerprint: String) {
        guard scope.contains(url) else { return }
        ThunderXattr.addStamp(url, fingerprint)
    }

    func unstamp(_ url: URL, _ fingerprint: String) {
        guard scope.contains(url) else { return }
        ThunderXattr.removeStamp(url, fingerprint)
    }

    // MARK: Folders / archives

    /// Returns true when the folder was created (false = it already existed).
    func createFolder(_ url: URL) throws -> Bool {
        try scope.check(url)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw ThunderError.collision(url.path) }
            return false
        }
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        catch { throw ThunderError.wrap(error, path: url) }
        return true
    }

    /// Removes a folder only if it is empty (ignoring .DS_Store).
    func removeFolderIfEmpty(_ url: URL) throws {
        try scope.check(url)
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
        guard items.allSatisfy({ $0 == ".DS_Store" }) else { return }
        try? fm.removeItem(at: url)
    }

    func extract(_ archive: URL, to folder: URL) throws -> URL {
        try scope.check(archive)
        try scope.check(folder)
        guard archive.pathExtension.lowercased() == "zip" else { throw ThunderError.unsupportedArchive(archive.path) }
        guard FileManager.default.fileExists(atPath: archive.path) else { throw ThunderError.notFound(archive.path) }
        if FileManager.default.fileExists(atPath: folder.path) { throw ThunderError.collision(folder.path) }
        try createParent(of: folder)
        do {
            var coordError: NSError?
            var opError: Error?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: archive, options: [], error: &coordError) { r in
                do { try LibraryZip.unzip(r, to: folder) } catch { opError = error }
            }
            if let e = coordError ?? opError { throw e }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw ThunderError.wrap(error, path: archive)
        }
        return folder
    }

    // MARK: Internals

    private func createParent(of url: URL) throws {
        let parent = url.deletingLastPathComponent()
        guard !FileManager.default.fileExists(atPath: parent.path) else { return }
        try scope.check(parent)
        do { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
        catch { throw ThunderError.wrap(error, path: parent) }
    }

    private func coordinatedMove(_ src: URL, _ dst: URL) throws {
        var coordError: NSError?
        var opError: Error?
        let c = NSFileCoordinator(filePresenter: nil)
        c.coordinate(writingItemAt: src, options: .forMoving, writingItemAt: dst, options: .forReplacing,
                     error: &coordError) { s, d in
            do {
                try FileManager.default.moveItem(at: s, to: d)
                c.item(at: s, didMoveTo: d)
            } catch { opError = error }
        }
        if let e = coordError ?? opError { throw e }
    }

    private func coordinatedCopy(_ src: URL, _ dst: URL) throws {
        var coordError: NSError?
        var opError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: src, options: [], writingItemAt: dst,
                                                         options: .forReplacing, error: &coordError) { s, d in
            do { try FileManager.default.copyItem(at: s, to: d) } catch { opError = error }
        }
        if let e = coordError ?? opError { throw e }
    }

    private func coordinatedDelete(_ url: URL) throws {
        var coordError: NSError?
        var opError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forDeleting,
                                                         error: &coordError) { w in
            do { try FileManager.default.removeItem(at: w) } catch { opError = error }
        }
        if let e = coordError ?? opError { throw e }
    }

    /// Copy to a hidden temp name next to the destination, verify, rename into place, delete source.
    private func crossVolumeMove(_ src: URL, _ dst: URL) throws {
        let fm = FileManager.default
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(ThunderPaths.tempPrefix + UUID().uuidString)
        do {
            try coordinatedCopy(src, tmp)
            try Self.verify(src, tmp)
            try Self.copyDates(from: src, to: tmp)
            try fm.moveItem(at: tmp, to: dst)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
        do { try coordinatedDelete(src) }
        catch {
            ThunderLog.ops.error("Copied but couldn't remove original \(src.lastPathComponent, privacy: .private)")
            throw error
        }
    }

    nonisolated static func sameVolume(_ a: URL, _ bDir: URL) -> Bool {
        var probe = bDir
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe = probe.deletingLastPathComponent()
        }
        guard let va = (try? a.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier,
              let vb = (try? probe.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier else { return false }
        return va.isEqual(vb)
    }

    /// Size + SHA-256 for a file; for folders/packages every regular file is compared.
    nonisolated static func verify(_ original: URL, _ copy: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: original.path, isDirectory: &isDir) else { throw ThunderError.notFound(original.path) }
        if !isDir.boolValue {
            try verifyFile(original, copy)
            return
        }
        guard let e = fm.enumerator(at: original, includingPropertiesForKeys: [.isRegularFileKey], options: []) else {
            throw ThunderError.verifyFailed(original.path)
        }
        let base = original.standardizedFileURL.path
        while let next = e.nextObject() {
            guard let u = next as? URL,
                  (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let rel = String(u.standardizedFileURL.path.dropFirst(base.count))
            try verifyFile(u, URL(fileURLWithPath: copy.standardizedFileURL.path + rel))
        }
    }

    private nonisolated static func verifyFile(_ a: URL, _ b: URL) throws {
        let sa = (try? a.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        let sb = (try? b.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        guard let sa, sa == sb else { throw ThunderError.verifyFailed(a.path) }
        guard try ThunderHash.sha256(a) == ThunderHash.sha256(b) else { throw ThunderError.verifyFailed(a.path) }
    }

    nonisolated static func copyDates(from src: URL, to dst: URL) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: src.path)
        var keep: [FileAttributeKey: Any] = [:]
        if let c = attrs[.creationDate] { keep[.creationDate] = c }
        if let m = attrs[.modificationDate] { keep[.modificationDate] = m }
        if !keep.isEmpty { try FileManager.default.setAttributes(keep, ofItemAtPath: dst.path) }
    }
}
