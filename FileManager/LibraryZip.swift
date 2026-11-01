//
//  LibraryZip.swift
//  Grim
//
//  Created by rs on 11/10/2026.
//


//
//  LibraryZip.swift
//  Streaming zip / unzip for the Library file manager.
//  Zip: stored (no recompression — media is already compressed), low memory.
//  Unzip: stored + deflate (standard zips from macOS/Windows/etc). No zip64 / encryption.
//

import Foundation
import Compression

enum LibraryZip {

    enum ZipError: LocalizedError {
        case invalid, encrypted, tooLarge(String), unsupported(UInt16), unsafePath(String), truncated

        var errorDescription: String? {
            switch self {
            case .invalid:               return "Not a valid zip file."
            case .encrypted:             return "Password-protected zips aren't supported."
            case .tooLarge(let n):       return "\(n) is too large (zip64 isn't supported)."
            case .unsupported(let m):    return "Unsupported zip compression method (\(m))."
            case .unsafePath(let p):     return "Blocked unsafe path in zip: \(p)"
            case .truncated:             return "The zip file is truncated or corrupt."
            }
        }
    }

    private static let ioChunk = 1 << 18

    // MARK: - Zip

    nonisolated static func zip(items: [URL], to dest: URL) throws {
        struct Item { let url: URL; let name: String; let isDir: Bool }
        let fm = FileManager.default

        var list: [Item] = []
        for root in items {
            let parent = root.deletingLastPathComponent().standardizedFileURL.path
            let rootIsDir = (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            list.append(Item(url: root, name: root.lastPathComponent + (rootIsDir ? "/" : ""), isDir: rootIsDir))
            guard rootIsDir,
                  let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                         options: [.skipsHiddenFiles]) else { continue }
            for case let u as URL in en {
                let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let full = u.standardizedFileURL.path
                guard full.count > parent.count + 1 else { continue }
                let rel = String(full.dropFirst(parent.count + 1))
                list.append(Item(url: u, name: rel + (isDir ? "/" : ""), isDir: isDir))
            }
        }

        fm.createFile(atPath: dest.path, contents: nil)
        let out = try FileHandle(forWritingTo: dest)
        var offset: UInt64 = 0
        var central = Data()

        do {
            for item in list {
                guard offset < 0xFFFF_FFFF else { throw ZipError.tooLarge(item.name) }
                let name = Data(item.name.utf8)
                var crc: UInt32 = 0
                var size: UInt64 = 0
                if !item.isDir {
                    (crc, size) = try crcAndSize(of: item.url)
                    guard size < 0xFFFF_FFFF else { throw ZipError.tooLarge(item.name) }
                }
                let headerOffset = UInt32(offset)

                var h = Data()
                h.lzAppend(UInt32(0x04034b50)); h.lzAppend(UInt16(20)); h.lzAppend(UInt16(0x0800))
                h.lzAppend(UInt16(0)); h.lzAppend(UInt16(0)); h.lzAppend(UInt16(0x21))
                h.lzAppend(crc); h.lzAppend(UInt32(size)); h.lzAppend(UInt32(size))
                h.lzAppend(UInt16(name.count)); h.lzAppend(UInt16(0))
                h.append(name)
                try out.write(contentsOf: h)
                offset += UInt64(h.count)

                if !item.isDir {
                    try copyWhole(from: item.url, to: out)
                    offset += size
                }

                central.lzAppend(UInt32(0x02014b50)); central.lzAppend(UInt16(20)); central.lzAppend(UInt16(20))
                central.lzAppend(UInt16(0x0800)); central.lzAppend(UInt16(0)); central.lzAppend(UInt16(0))
                central.lzAppend(UInt16(0x21))
                central.lzAppend(crc); central.lzAppend(UInt32(size)); central.lzAppend(UInt32(size))
                central.lzAppend(UInt16(name.count)); central.lzAppend(UInt16(0)); central.lzAppend(UInt16(0))
                central.lzAppend(UInt16(0)); central.lzAppend(UInt16(0))
                central.lzAppend(UInt32(item.isDir ? 0x10 : 0))
                central.lzAppend(headerOffset)
                central.append(name)
            }

            guard list.count < 0xFFFF, offset + UInt64(central.count) < 0xFFFF_FFFF else {
                throw ZipError.tooLarge(dest.lastPathComponent)
            }
            var end = Data()
            end.lzAppend(UInt32(0x06054b50)); end.lzAppend(UInt16(0)); end.lzAppend(UInt16(0))
            end.lzAppend(UInt16(list.count)); end.lzAppend(UInt16(list.count))
            end.lzAppend(UInt32(central.count)); end.lzAppend(UInt32(offset)); end.lzAppend(UInt16(0))
            try out.write(contentsOf: central)
            try out.write(contentsOf: end)
            try out.close()
        } catch {
            try? out.close()
            try? fm.removeItem(at: dest)
            throw error
        }
    }

    // MARK: - Unzip

    private struct CDEntry {
        let name: String
        let flags: UInt16
        let method: UInt16
        let compSize: UInt64
        let localOffset: UInt64
    }

    nonisolated static func unzip(_ zip: URL, to destDir: URL) throws {
        let fm = FileManager.default
        let input = try FileHandle(forReadingFrom: zip)
        defer { try? input.close() }

        // --- locate end-of-central-directory
        let fileSize = try input.seekToEnd()
        guard fileSize >= 22 else { throw ZipError.invalid }
        let tailLen = min(fileSize, 22 + 65_535)
        try input.seek(toOffset: fileSize - tailLen)
        let tail = Data(try input.read(upToCount: Int(tailLen)) ?? Data())
        var eocd = -1
        var i = tail.count - 22
        while i >= 0 {
            if tail.lzRead(UInt32.self, at: i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.invalid }

        let count = tail.lzRead(UInt16.self, at: eocd + 10)
        let cdSize = tail.lzRead(UInt32.self, at: eocd + 12)
        let cdOffset = tail.lzRead(UInt32.self, at: eocd + 16)
        guard count != 0xFFFF, cdOffset != 0xFFFF_FFFF else { throw ZipError.tooLarge(zip.lastPathComponent) }

        try input.seek(toOffset: UInt64(cdOffset))
        let cd = Data(try input.read(upToCount: Int(cdSize)) ?? Data())
        guard cd.count == Int(cdSize) else { throw ZipError.truncated }

        // --- parse central directory
        var entries: [CDEntry] = []
        var p = 0
        for _ in 0..<Int(count) {
            guard p + 46 <= cd.count, cd.lzRead(UInt32.self, at: p) == 0x02014b50 else { throw ZipError.invalid }
            let flags = cd.lzRead(UInt16.self, at: p + 8)
            let method = cd.lzRead(UInt16.self, at: p + 10)
            let compSize = cd.lzRead(UInt32.self, at: p + 20)
            let nameLen = Int(cd.lzRead(UInt16.self, at: p + 28))
            let extraLen = Int(cd.lzRead(UInt16.self, at: p + 30))
            let commentLen = Int(cd.lzRead(UInt16.self, at: p + 32))
            let localOffset = cd.lzRead(UInt32.self, at: p + 42)
            guard p + 46 + nameLen <= cd.count else { throw ZipError.invalid }
            let name = String(decoding: cd[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            entries.append(CDEntry(name: name, flags: flags, method: method,
                                   compSize: UInt64(compSize), localOffset: UInt64(localOffset)))
            p += 46 + nameLen + extraLen + commentLen
        }

        // --- extract
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        do {
            for e in entries {
                if e.name.hasPrefix("__MACOSX/") || e.name.hasSuffix(".DS_Store") { continue }

                // Zip-slip guard done on the entry name itself. (Comparing
                // standardizedFileURL paths is unreliable: for a path that
                // doesn't exist yet Foundation keeps "/private/var/…", while
                // the already-created destDir collapses to "/var/…", so every
                // entry looked like it escaped the destination.)
                let parts = e.name.split(separator: "/", omittingEmptySubsequences: true)
                guard !e.name.hasPrefix("/"), !e.name.contains("\\"), !parts.contains("..") else {
                    throw ZipError.unsafePath(e.name)
                }
                let target = destDir.appendingPathComponent(e.name)

                if e.name.hasSuffix("/") {
                    try fm.createDirectory(at: target, withIntermediateDirectories: true)
                    continue
                }
                guard e.flags & 1 == 0 else { throw ZipError.encrypted }

                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)

                try input.seek(toOffset: e.localOffset)
                let lh = Data(try input.read(upToCount: 30) ?? Data())
                guard lh.count == 30, lh.lzRead(UInt32.self, at: 0) == 0x04034b50 else { throw ZipError.invalid }
                let skip = UInt64(lh.lzRead(UInt16.self, at: 26)) + UInt64(lh.lzRead(UInt16.self, at: 28))
                try input.seek(toOffset: e.localOffset + 30 + skip)

                fm.createFile(atPath: target.path, contents: nil)
                let out = try FileHandle(forWritingTo: target)
                do {
                    switch e.method {
                    case 0:  try copy(count: e.compSize, from: input, to: out)
                    case 8:  try inflate(compressedSize: e.compSize, from: input, to: out)
                    default: throw ZipError.unsupported(e.method)
                    }
                    try out.close()
                } catch {
                    try? out.close()
                    throw error
                }
            }
        } catch {
            try? fm.removeItem(at: destDir)
            throw error
        }
    }

    // MARK: - IO helpers

    private static func copy(count: UInt64, from input: FileHandle, to out: FileHandle) throws {
        var remaining = count
        while remaining > 0 {
            try autoreleasepool {
                let n = Int(min(UInt64(ioChunk), remaining))
                guard let d = try input.read(upToCount: n), d.count == n else { throw ZipError.truncated }
                try out.write(contentsOf: d)
                remaining -= UInt64(n)
            }
        }
    }

    private static func inflate(compressedSize: UInt64, from input: FileHandle, to out: FileHandle) throws {
        let chunk = 1 << 16
        let src = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { src.deallocate(); dst.deallocate() }

        var stream = compression_stream(dst_ptr: dst, dst_size: 0, src_ptr: UnsafePointer(src), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZipError.invalid
        }
        defer { compression_stream_destroy(&stream) }

        stream.dst_ptr = dst
        stream.dst_size = chunk
        var remaining = compressedSize
        var status = COMPRESSION_STATUS_OK

        repeat {
            if stream.src_size == 0 && remaining > 0 {
                let n = Int(min(UInt64(chunk), remaining))
                guard let d = try input.read(upToCount: n), d.count == n else { throw ZipError.truncated }
                d.copyBytes(to: src, count: n)
                stream.src_ptr = UnsafePointer(src)
                stream.src_size = n
                remaining -= UInt64(n)
            }
            let flags: Int32 = (remaining == 0) ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            status = compression_stream_process(&stream, flags)

            if status == COMPRESSION_STATUS_OK || status == COMPRESSION_STATUS_END {
                let produced = chunk - stream.dst_size
                if produced > 0 { try out.write(contentsOf: Data(bytes: dst, count: produced)) }
                stream.dst_ptr = dst
                stream.dst_size = chunk
            } else {
                throw ZipError.truncated
            }
        } while status == COMPRESSION_STATUS_OK
    }

    private static func copyWhole(from url: URL, to out: FileHandle) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        while true {
            let done: Bool = try autoreleasepool {
                guard let d = try input.read(upToCount: ioChunk), !d.isEmpty else { return true }
                try out.write(contentsOf: d)
                return false
            }
            if done { break }
        }
    }

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    private static func crcAndSize(of url: URL) throws -> (UInt32, UInt64) {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var c: UInt32 = 0xFFFF_FFFF
        var size: UInt64 = 0
        while true {
            let done: Bool = try autoreleasepool {
                guard let d = try input.read(upToCount: ioChunk), !d.isEmpty else { return true }
                for b in d { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
                size += UInt64(d.count)
                return false
            }
            if done { break }
        }
        return (c ^ 0xFFFF_FFFF, size)
    }
}

// MARK: - Little-endian helpers

private extension Data {
    mutating func lzAppend<T: FixedWidthInteger>(_ value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    func lzRead<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        var value: T = 0
        for i in 0..<MemoryLayout<T>.size {
            value |= T(self[startIndex + offset + i]) << (8 * i)
        }
        return value
    }
}
