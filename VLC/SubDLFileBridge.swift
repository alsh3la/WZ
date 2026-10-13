//
//  SubDLFileBridge.swift
//
//  Writes subtitle files downloaded via SubDL into the app's own storage
//  and logs them to the Inbox, so a downloaded subtitle shows up in the
//  same place as everything else the app surfaces to the user.
//
//  Two call sites feed off this:
//
//  1. SubDLSubtitleDetailViewController's `saveToFiles()` (SubDLMediaType.swift),
//     which extracts every recognised subtitle entry from a ZIP in-memory and
//     calls `save(data:fileName:mediaName:)` per entry — files land flat in
//     Documents/Subtitles/ and are logged to the Inbox immediately.
//
//  2. SubtitleDownloadBridge's `downloadAndExtract(subtitle:movieName:)`
//     (SubtitleDownloadBridge.swift), which extracts a single best-match
//     subtitle straight to disk via ZIPFoundation's `archive.extract(_:to:)`
//     and only needs a destination folder — `subdlFolder(named:)` — since it
//     posts its own "FileDownloaded" notification rather than calling into
//     InboxStore directly. InboxStore.syncSubtitleDownloads() picks those up.
//

import Foundation

enum SubDLFileBridge {

    enum SaveError: LocalizedError {
        case documentsUnavailable
        case writeFailed(Error)

        var errorDescription: String? {
            switch self {
            case .documentsUnavailable:
                return "Couldn't access app storage."
            case .writeFailed(let error):
                return error.localizedDescription
            }
        }
    }

    // MARK: - Flat save (SubDLSubtitleDetailViewController)

    /// Writes one extracted subtitle file to `Documents/Subtitles` and adds
    /// an Inbox entry for it. Safe to call repeatedly for multiple entries
    /// from the same ZIP — each gets its own file and its own Inbox row.
    ///
    /// - Parameters:
    ///   - data: Raw subtitle bytes, already extracted from the ZIP entry.
    ///   - fileName: Original file name from the ZIP entry (e.g. "movie.en.srt").
    ///   - mediaName: Film/show name — used as the Inbox row title.
    ///   - completion: Always called on the main queue. `.success` carries
    ///     the final on-disk URL (renamed if a same-named file already existed).
    static func save(
        data: Data,
        fileName: String,
        mediaName: String,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        let fileManager = FileManager.default
        guard let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            DispatchQueue.main.async { completion(.failure(SaveError.documentsUnavailable)) }
            return
        }

        let subtitlesFolder = documentsURL.appendingPathComponent("Subtitles", isDirectory: true)

        do {
            try fileManager.createDirectory(at: subtitlesFolder, withIntermediateDirectories: true)

            // Avoid clobbering a file with the same name (e.g. re-downloading
            // the same release, or two entries in one ZIP sharing a name).
            var destinationURL = subtitlesFolder.appendingPathComponent(fileName)
            if fileManager.fileExists(atPath: destinationURL.path) {
                let base = destinationURL.deletingPathExtension().lastPathComponent
                let ext = destinationURL.pathExtension
                let unique = "\(base)-\(Int(Date().timeIntervalSince1970))"
                destinationURL = subtitlesFolder
                    .appendingPathComponent(unique)
                    .appendingPathExtension(ext)
            }

            try data.write(to: destinationURL, options: .atomic)

            DispatchQueue.main.async {
                InboxStore.shared.addSavedSubtitle(fileURL: destinationURL, mediaName: mediaName)
                completion(.success(destinationURL))
            }
        } catch {
            DispatchQueue.main.async {
                completion(.failure(SaveError.writeFailed(error)))
            }
        }
    }

    // MARK: - Per-movie folder (SubtitleDownloadBridge)

    /// Returns `Documents/Subdl/<movieName>/`, creating it (and any missing
    /// intermediate directories) if needed. `movieName` is sanitized to safe
    /// filesystem characters so titles with slashes, colons, etc. can't
    /// escape the intended folder or fail directory creation.
    ///
    /// Callers extract subtitle files directly into the returned folder
    /// (e.g. via `Archive.extract(_:to:)`); this method only owns the path,
    /// not the write. `InboxStore.syncSubtitleDownloads()` scans this
    /// directory tree to log entries into the Inbox.
    static func subdlFolder(named movieName: String) -> URL {
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]

        let safeName = movieName
            .components(separatedBy: CharacterSet.alphanumerics.union(.init(charactersIn: " -_")).inverted)
            .joined()
            .trimmingCharacters(in: .whitespaces)
        let folderName = safeName.isEmpty ? "Untitled" : safeName

        let folder = documentsURL
            .appendingPathComponent("Subdl", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)

        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
