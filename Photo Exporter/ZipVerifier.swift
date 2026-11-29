//
//  ZipVerifier.swift
//  Grim
//
//  Created by rs on 28/11/2026.
//


//
//  ZipVerifier.swift
//  Grim
//
//  Photo Export: re-reads a finished ZIP part and checks that every
//  expected file is there, has the right size, and matches its CRC-32.
//  The result is stored on the file itself (an extended attribute) so
//  History can show "Verified" without re-checking.
//

import Darwin
import Foundation
import ZIPFoundation

enum ZipVerifier {

    struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// Throws `Failure` on any mismatch, `CancellationError` if the task is
    /// cancelled. `onBytes` reports bytes checked so far.
    static func verify(
        partAt url: URL,
        expected entrySizes: [String: Int64],
        onBytes: ((Int64) -> Void)? = nil
    ) throws {
        guard let archive = Archive(url: url, accessMode: .read) else {
            throw Failure(reason: "The ZIP couldn't be opened.")
        }

        var remaining = entrySizes
        var checkedBytes: Int64 = 0

        for entry in archive {
            try Task.checkCancellation()
            guard let expectedSize = remaining.removeValue(forKey: entry.path) else {
                throw Failure(reason: "Unexpected file in ZIP: \(entry.path)")
            }
            guard Int64(entry.uncompressedSize) == expectedSize else {
                throw Failure(reason: "\(entry.path) has the wrong size.")
            }
            do {
                // Reads the whole entry and compares it with the stored CRC-32.
                _ = try archive.extract(entry, skipCRC32: false) { chunk in
                    try Task.checkCancellation()
                    checkedBytes += Int64(chunk.count)
                    onBytes?(checkedBytes)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw Failure(reason: "\(entry.path) is damaged (checksum mismatch).")
            }
        }

        if let missing = remaining.keys.first {
            throw Failure(reason: "\(missing) is missing from the ZIP.")
        }
    }
}

/// Verification result stored as an extended attribute on the ZIP. Survives
/// renames inside the app; dropped when the file is copied elsewhere.
enum ExportVerificationMark {
    private static let attributeName = "com.grim.export.verification"

    static func set(_ status: ExportVerificationStatus, on url: URL) {
        let value = Array(status.rawValue.utf8)
        _ = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return setxattr(path, attributeName, value, value.count, 0, 0)
        }
    }

    static func get(_ url: URL) -> ExportVerificationStatus? {
        url.withUnsafeFileSystemRepresentation { path -> ExportVerificationStatus? in
            guard let path else { return nil }
            let length = getxattr(path, attributeName, nil, 0, 0, 0)
            guard length > 0 else { return nil }
            var buffer = [UInt8](repeating: 0, count: length)
            let read = getxattr(path, attributeName, &buffer, length, 0, 0)
            guard read == length else { return nil }
            return ExportVerificationStatus(rawValue: String(decoding: buffer, as: UTF8.self))
        }
    }
}
