//
//  SubtitleCue.swift
//  RS Infinity
//
//  Created by RS on 29/04/2026.
//


//
//  SubtitleEngine.swift
//  RS Infinity
//
//  Parses SRT and WebVTT subtitle files and answers the
//  question "what subtitle text should be showing right now?"
//
//  Usage:
//    let engine = SubtitleEngine()
//    engine.load(url: srtFileURL)          // background parse
//    engine.delayMs = -500                 // half-second earlier
//
//    // In CADisplayLink / timer tick:
//    subtitleLabel.text = engine.subtitle(at: player.time.intValue)
//

import Foundation

// MARK: - SubtitleCue

/// A single subtitle entry: the half-open time interval [start, end) and
/// the display text (HTML tags stripped, leading/trailing whitespace removed).
struct SubtitleCue {
    let start: Int32   // milliseconds
    let end:   Int32   // milliseconds
    let text:  String  // plain text, newlines preserved for multi-line cues
}

// MARK: - SubtitleEngine

final class SubtitleEngine {

    // MARK: - Public

    /// Offset applied to every lookup, in milliseconds.
    /// Positive  → subtitles appear later  (video is ahead of subs).
    /// Negative  → subtitles appear earlier (subs are ahead of video).
    var delayMs: Int32 = 0

    /// `true` when a subtitle file has been successfully loaded.
    private(set) var isLoaded = false

    // MARK: - Private

    private var cues: [SubtitleCue] = []

    /// Index of the last cue returned — used as a fast-path hint for sequential seeks.
    private var lastIndex: Int = 0

    // MARK: - Loading

    /// Loads and parses a subtitle file on a background queue.
    /// Safe to call multiple times; replaces any previously loaded cues.
    func load(url: URL) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            guard let raw = try? String(contentsOf: url, encoding: .utf8)
                         ?? String(contentsOf: url, encoding: .isoLatin1) else { return }

            let parsed: [SubtitleCue]
            if raw.hasPrefix("WEBVTT") {
                parsed = Self.parseVTT(raw)
            } else {
                parsed = Self.parseSRT(raw)
            }

            DispatchQueue.main.async {
                self.cues      = parsed
                self.lastIndex = 0
                self.isLoaded  = !parsed.isEmpty
            }
        }
    }

    /// Clears all cues and resets state.
    func clear() {
        cues      = []
        lastIndex = 0
        isLoaded  = false
    }

    // MARK: - Lookup

    /// Returns the text of the cue active at `playerMs` (accounting for `delayMs`),
    /// or `nil` when nothing should be displayed.
    ///
    /// - Parameter playerMs: Current playback position in milliseconds.
    func subtitle(at playerMs: Int32) -> String? {
        guard !cues.isEmpty else { return nil }

        // Adjust for user-set delay:
        //   delayMs > 0 → subtitles appear later → shift query earlier
        //   delayMs < 0 → subtitles appear earlier → shift query later
        let t = playerMs - delayMs

        // Fast path: check the cue we returned last time first.
        if lastIndex < cues.count {
            let c = cues[lastIndex]
            if t >= c.start && t < c.end { return c.text }
        }

        // Binary search for the first cue whose end > t.
        let idx = cues.binarySearch { $0.end <= t }

        // Walk forward while start <= t.
        for i in idx ..< cues.count {
            let c = cues[i]
            if c.start > t { break }
            if t < c.end {
                lastIndex = i
                return c.text
            }
        }

        // No active cue.
        return nil
    }

    // MARK: - SRT Parser

    /// Parses SubRip (.srt) content into an array of `SubtitleCue`.
    static func parseSRT(_ content: String) -> [SubtitleCue] {
        // Normalise line endings.
        let text = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r",   with: "\n")

        var cues: [SubtitleCue] = []

        // Each block is separated by a blank line.
        let blocks = text.components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: "\n")
            guard lines.count >= 3 else { continue }

            // Line 0 is the sequence number; line 1 is the timecode.
            // (Some malformed files skip the number, so we find the arrow line.)
            guard let arrowLine = lines.first(where: { $0.contains("-->") }),
                  let arrowIdx  = lines.firstIndex(where: { $0.contains("-->") })
            else { continue }

            guard let (start, end) = parseTimecode(arrowLine, isVTT: false) else { continue }

            let textLines = lines[(arrowIdx + 1)...]
                .map { stripHTML($0) }
                .filter { !$0.isEmpty }
            guard !textLines.isEmpty else { continue }

            cues.append(SubtitleCue(start: start, end: end, text: textLines.joined(separator: "\n")))
        }

        return cues
    }

    // MARK: - VTT Parser

    /// Parses WebVTT (.vtt) content into an array of `SubtitleCue`.
    static func parseVTT(_ content: String) -> [SubtitleCue] {
        let text = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r",   with: "\n")

        var cues:   [SubtitleCue] = []
        var lines   = text.components(separatedBy: "\n")
        var i       = 0

        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)

            // Skip WEBVTT header, NOTE, STYLE, REGION blocks.
            if line.hasPrefix("WEBVTT") || line.hasPrefix("NOTE") ||
               line.hasPrefix("STYLE")  || line.hasPrefix("REGION") {
                // Advance past any associated block.
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    i += 1
                }
                continue
            }

            // Cue identifier (optional) — skip if the NEXT line has the arrow.
            if !line.contains("-->") && i + 1 < lines.count && lines[i + 1].contains("-->") {
                i += 1
                continue
            }

            // Timecode line.
            if line.contains("-->") {
                guard let (start, end) = parseTimecode(line, isVTT: true) else { i += 1; continue }

                var textLines: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    let stripped = stripHTML(lines[i])
                    if !stripped.isEmpty { textLines.append(stripped) }
                    i += 1
                }

                if !textLines.isEmpty {
                    cues.append(SubtitleCue(start: start, end: end,
                                            text: textLines.joined(separator: "\n")))
                }
                continue
            }

            i += 1
        }

        return cues
    }

    // MARK: - Shared helpers

    /// Parses a timecode line such as:
    ///   SRT: `00:01:23,456 --> 00:01:25,789`
    ///   VTT: `00:01:23.456 --> 00:01:25.789 align:center`
    /// Returns `(startMs, endMs)` or `nil` on failure.
    private static func parseTimecode(_ line: String, isVTT: Bool) -> (Int32, Int32)? {
        // Strip optional VTT cue settings that follow the timecodes.
        let bare = line.components(separatedBy: "-->")
        guard bare.count >= 2 else { return nil }

        let lhs = bare[0].trimmingCharacters(in: .whitespaces)
        // VTT cue settings sit after the end time, separated by spaces.
        let rhs = bare[1].trimmingCharacters(in: .whitespaces)
                         .components(separatedBy: " ")[0]

        guard let start = timeToMs(lhs, isVTT: isVTT),
              let end   = timeToMs(rhs, isVTT: isVTT) else { return nil }
        return (start, end)
    }

    /// Converts `HH:MM:SS,mmm` (SRT) or `HH:MM:SS.mmm` / `MM:SS.mmm` (VTT) to ms.
    private static func timeToMs(_ s: String, isVTT: Bool) -> Int32? {
        // Accept both comma and dot as the decimal separator.
        let normalised = s.replacingOccurrences(of: ",", with: ".")
        let parts = normalised.components(separatedBy: ":")
        guard parts.count >= 2 else { return nil }

        switch parts.count {
        case 2:
            // MM:SS.mmm
            guard let mm = Int32(parts[0]),
                  let ssMs = parseSecondsMs(parts[1]) else { return nil }
            return mm * 60_000 + ssMs

        case 3:
            // HH:MM:SS.mmm
            guard let hh = Int32(parts[0]),
                  let mm = Int32(parts[1]),
                  let ssMs = parseSecondsMs(parts[2]) else { return nil }
            return hh * 3_600_000 + mm * 60_000 + ssMs

        default:
            return nil
        }
    }

    /// Parses `"SS.mmm"` or `"SS"` into total milliseconds.
    private static func parseSecondsMs(_ s: String) -> Int32? {
        let pieces = s.components(separatedBy: ".")
        guard let sec = Int32(pieces[0]) else { return nil }
        var ms: Int32 = 0
        if pieces.count >= 2 {
            // Normalise fractional seconds: pad/trim to 3 digits.
            var frac = pieces[1]
            if frac.count > 3 { frac = String(frac.prefix(3)) }
            while frac.count < 3 { frac += "0" }
            ms = Int32(frac) ?? 0
        }
        return sec * 1000 + ms
    }

    /// Strips common HTML/VTT inline tags (<b>, <i>, <u>, <c.colour>, <v Name>, etc.)
    /// and decodes a handful of XML entities.
    private static func stripHTML(_ s: String) -> String {
        var result = s
        // Remove tags.
        if let regex = try? NSRegularExpression(pattern: "<[^>]+>") {
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: "")
        }
        // Common XML entities.
        result = result
            .replacingOccurrences(of: "&amp;",  with: "&")
            .replacingOccurrences(of: "&lt;",   with: "<")
            .replacingOccurrences(of: "&gt;",   with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#39;",  with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }
}

// MARK: - Array binary-search helper

private extension Array {
    /// Returns the index of the first element for which `predicate` returns `false`.
    /// If all elements satisfy the predicate the count is returned.
    func binarySearch(where predicate: (Element) -> Bool) -> Index {
        var low = startIndex, high = endIndex
        while low < high {
            let mid = index(low, offsetBy: distance(from: low, to: high) / 2)
            if predicate(self[mid]) { low = index(after: mid) } else { high = mid }
        }
        return low
    }
}