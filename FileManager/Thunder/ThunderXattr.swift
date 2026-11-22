//
//  ThunderXattr.swift
//  Extended attributes: Finder/Files tags and Thunder's idempotency stamps.
//

import Foundation

nonisolated enum ThunderXattr {
    /// Same attribute the Files app and Finder use for tags (binary plist of strings).
    static let tagsName = "com.apple.metadata:_kMDItemUserTags"
    /// JSON array of rule fingerprints already applied.
    static let stampsName = "com.grim.thunder.stamps"
    static let maxStamps = 16

    static func get(_ url: URL, _ name: String) -> Data? {
        url.withUnsafeFileSystemRepresentation { path -> Data? in
            guard let path else { return nil }
            let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard size > 0 else { return nil }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes { buf in
                getxattr(path, name, buf.baseAddress, size, 0, XATTR_NOFOLLOW)
            }
            return read == size ? data : nil
        }
    }

    static func set(_ url: URL, _ name: String, _ data: Data) throws {
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return data.withUnsafeBytes { buf in
                setxattr(path, name, buf.baseAddress, data.count, 0, XATTR_NOFOLLOW)
            }
        }
        if result != 0 {
            throw ThunderError.wrap(NSError(domain: NSPOSIXErrorDomain, code: Int(errno)), path: url)
        }
    }

    static func remove(_ url: URL, _ name: String) {
        _ = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return removexattr(path, name, XATTR_NOFOLLOW)
        }
    }

    // MARK: Tags

    static func tags(_ url: URL) -> [String] {
        guard let data = get(url, tagsName),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return [] }
        // Finder stores "Name\n<colour index>".
        return list.map { $0.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? $0 }
    }

    static func setTags(_ url: URL, _ tags: [String]) throws {
        var seen = Set<String>()
        let clean = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        if clean.isEmpty { remove(url, tagsName); return }
        let data = try PropertyListSerialization.data(fromPropertyList: clean, format: .binary, options: 0)
        try set(url, tagsName, data)
    }

    // MARK: Stamps

    static func stamps(_ url: URL) -> [String] {
        guard let data = get(url, stampsName) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    static func addStamp(_ url: URL, _ fingerprint: String) {
        var list = stamps(url).filter { $0 != fingerprint }
        list.append(fingerprint)
        if list.count > maxStamps { list.removeFirst(list.count - maxStamps) }
        if let data = try? JSONEncoder().encode(list) { try? set(url, stampsName, data) }
    }

    static func removeStamp(_ url: URL, _ fingerprint: String) {
        let list = stamps(url).filter { $0 != fingerprint }
        if list.isEmpty { remove(url, stampsName) }
        else if let data = try? JSONEncoder().encode(list) { try? set(url, stampsName, data) }
    }
}
