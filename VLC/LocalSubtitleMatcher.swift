//
//  LocalSubtitleMatcher.swift
//  RS Infinity
//
//  Created by rs on 11/07/2026.
//


//
//  LocalSubtitleMatcher.swift
//  RS Infinity
//
//  Searches subtitle files already sitting in the app's local storage for
//  the one that best matches whatever is currently playing — same title,
//  same year, same SxxExx — before ever hitting the network. Reuses
//  SubtitleBestMatchQueryBuilder's parser so "does this local file match"
//  and "what should I search online for" share exactly the same logic.
//
//  ┌──────────────────────────────────────────────────────────────────┐
//  │  HOW IT WORKS                                                    │
//  │                                                                  │
//  │  1. LocalSubtitleMatcher.bestMatch(for:roots:) recursively walks  │
//  │     the given root directories (defaults to Documents) looking   │
//  │     for files with a recognised subtitle extension.               │
//  │                                                                  │
//  │  2. Each candidate's filename is parsed with the same             │
//  │     SubtitleBestMatchQueryBuilder used for the currently-playing  │
//  │     video, then scored against it:                                │
//  │       - If the target is a TV episode (has season+episode), any  │
//  │         candidate whose season/episode doesn't match exactly is  │
//  │         thrown out immediately — wrong episode is worse than no  │
//  │         match at all.                                            │
//  │       - Remaining candidates are scored on title word overlap,   │
//  │         year match, and season/episode match.                    │
//  │                                                                  │
//  │  3. The highest-scoring candidate above the confidence threshold  │
//  │     is returned, or nil if nothing scored high enough.            │
//  └──────────────────────────────────────────────────────────────────┘

import Foundation

enum LocalSubtitleMatcher {

    struct Match {
        let url:   URL
        let score: Double
    }

    /// Minimum score (0...1) required to treat a local file as a confident match.
    private static let confidenceThreshold = 0.5

    /// Safety cap so a huge local library can't make this scan forever.
    private static let maxFilesScanned = 5000

    /// Recursively searches `roots` for the local subtitle file that best
    /// matches `target`. Runs off the main thread; safe to `await` from UI code.
    ///
    /// - Parameters:
    ///   - target: The parsed info (title/year/season/episode) for the file currently playing.
    ///   - roots: Directories to search recursively. Duplicates are ignored.
    ///   - extensions: Which file extensions count as subtitles.
    static func bestMatch(
        for target: SubtitleBestMatchQueryBuilder.ParsedMedia,
        roots: [URL],
        extensions: Set<String> = SubtitlePickerViewController.supportedExtensions
    ) async -> Match? {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.isDirectoryKey]
            var scanned = 0
            var best: Match?

            // De-dupe roots (currentDirectory is often inside/equal to Documents).
            var seenRoots = Set<String>()
            let uniqueRoots = roots.filter { seenRoots.insert($0.standardizedFileURL.path).inserted }

            for root in uniqueRoots {
                guard let enumerator = fm.enumerator(
                    at: root,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles],
                    errorHandler: nil
                ) else { continue }

                for case let fileURL as URL in enumerator {
                    scanned += 1
                    if scanned > maxFilesScanned { break }

                    let isDir = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if isDir { continue }

                    let ext = fileURL.pathExtension.lowercased()
                    guard extensions.contains(ext) else { continue }

                    let candidate = SubtitleBestMatchQueryBuilder.parse(fileURL)
                    let s = score(candidate: candidate, target: target)
                    if s > (best?.score ?? 0) {
                        best = Match(url: fileURL, score: s)
                    }
                }
                if scanned > maxFilesScanned { break }
            }

            guard let best, best.score >= confidenceThreshold else { return nil }
            return best
        }.value
    }

    // ── Scoring ───────────────────────────────────────────────────────

    private static func score(
        candidate: SubtitleBestMatchQueryBuilder.ParsedMedia,
        target: SubtitleBestMatchQueryBuilder.ParsedMedia
    ) -> Double {
        // If we know exactly which episode we're playing, a subtitle for a
        // different episode is worse than no subtitle — reject outright.
        if let ts = target.season, let te = target.episode {
            guard candidate.season == ts, candidate.episode == te else { return 0 }
        }

        var s = 0.0

        // Title word overlap (both titles already cleaned by the shared parser).
        let targetWords = Set(target.title.lowercased().split(separator: " ").map(String.init))
        let candWords    = Set(candidate.title.lowercased().split(separator: " ").map(String.init))
        if !targetWords.isEmpty {
            let overlap = targetWords.intersection(candWords).count
            s += 0.6 * (Double(overlap) / Double(targetWords.count))
        }

        // Year match bonus.
        if let ty = target.year, let cy = candidate.year, ty == cy {
            s += 0.25
        }

        // Season/episode match bonus (already gated above when target specifies both,
        // but still counted here so it contributes to the final score).
        if let ts = target.season, let te = target.episode,
           candidate.season == ts, candidate.episode == te {
            s += 0.15
        }

        return min(s, 1.0)
    }
}