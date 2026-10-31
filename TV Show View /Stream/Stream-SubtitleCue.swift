import Compression
import Foundation

public struct SSubtitleCue: Sendable {
    public let start: TimeInterval
    public let end: TimeInterval
    public let text: String
}

/// Downloads and parses external subtitle files (SRT / WebVTT). AVPlayer can't load these
/// itself, so the player draws the active cue as an overlay.
public actor SubtitleLoader {
    public static let shared = SubtitleLoader()

    private var cache: [URL: [SSubtitleCue]] = [:]
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    /// Empty when the download fails or the file isn't a plain SRT / VTT (e.g. a zip).
    public func cues(for sub: Subtitle) async -> [SSubtitleCue] {
        if let hit = cache[sub.url] { return hit }
        guard let (data, resp) = try? await session.data(from: sub.url) else { return [] }
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return [] }
        let payload = data.starts(with: [0x50, 0x4B]) ? (SubtitleZip.firstSubtitle(in: data) ?? data) : data
        guard let text = SubtitleParser.decode(payload, language: sub.language) else { return [] }
        let cues = SubtitleParser.parse(text)
        if !cues.isEmpty { cache[sub.url] = cues }
        return cues
    }
}

public enum SubtitleParser {
    private static let timeRegex = try? NSRegularExpression(pattern: #"(?:(\d+):)?(\d{1,2}):(\d{2})[,.](\d{1,3})"#)
    private static let tagRegex = try? NSRegularExpression(pattern: #"<[^>]+>|\{\\[^}]*\}"#)

    /// UTF-8 first; legacy files fall back to a code page chosen by language.
    static func decode(_ data: Data, language: String) -> String? {
        if data.starts(with: [0x50, 0x4B]) { return nil }   // zip archive: not supported
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        if let s = String(data: data, encoding: .utf8) { return s }
        let rtl: Set<String> = ["ar", "ara", "arabic", "fa", "fas", "per", "persian", "ur", "urd"]
        // Foundation has no named constant for Windows-1256 (Arabic); build it from CoreFoundation.
        let arabic = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.windowsArabic.rawValue)))
        let legacy: String.Encoding = rtl.contains(language.lowercased()) ? arabic : .windowsCP1252
        return String(data: data, encoding: legacy) ?? String(data: data, encoding: .isoLatin1)
    }

    static func parse(_ raw: String) -> [SSubtitleCue] {
        let text = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
        if text.contains("[Events]") { return parseASS(text) }
        var cues: [SSubtitleCue] = []
        var current: (start: TimeInterval, end: TimeInterval, lines: [String])?

        func flush() {
            if let c = current {
                let body = c.lines.filter { !$0.isEmpty }.joined(separator: "\n")
                if !body.isEmpty { cues.append(SSubtitleCue(start: c.start, end: c.end, text: body)) }
            }
            current = nil
        }

        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.contains("-->") {
                flush()
                let parts = t.components(separatedBy: "-->")
                if parts.count == 2, let s = seconds(parts[0]), let e = seconds(parts[1]) {
                    current = (s, e, [])
                }
            } else if t.isEmpty {
                flush()
            } else if current != nil {
                current?.lines.append(clean(t))
            }
        }
        flush()
        return cues.sorted { $0.start < $1.start }
    }

    /// ASS / SSA: reads the [Events] Format line, keeps Start / End / Text, drops override tags and vector drawings.
    static func parseASS(_ text: String) -> [SSubtitleCue] {
        var startIdx = 1, endIdx = 2, textIdx = 9
        var inEvents = false
        var cues: [SSubtitleCue] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inEvents = line.lowercased() == "[events]"; continue }
            guard inEvents else { continue }
            let lower = line.lowercased()
            if lower.hasPrefix("format:") {
                let names = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                if let i = names.firstIndex(of: "start") { startIdx = i }
                if let i = names.firstIndex(of: "end") { endIdx = i }
                if let i = names.firstIndex(of: "text") { textIdx = i }
                continue
            }
            guard lower.hasPrefix("dialogue:") else { continue }
            let fields = line.dropFirst(9).split(separator: ",", maxSplits: textIdx, omittingEmptySubsequences: false)
            guard fields.count > textIdx,
                  let s = seconds(String(fields[startIdx])), let e = seconds(String(fields[endIdx])) else { continue }
            let raw = String(fields[textIdx])
            if raw.contains("\\p1") { continue }   // vector drawing, not text
            let body = clean(raw)                  // strips {\...} first, so \N below can't clash with a tag
                .replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " ")
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            if !body.isEmpty { cues.append(SSubtitleCue(start: s, end: e, text: body)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    private static func seconds(_ s: String) -> TimeInterval? {
        guard let re = timeRegex else { return nil }
        let range = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: range) else { return nil }
        func group(_ i: Int) -> String? { Range(m.range(at: i), in: s).map { String(s[$0]) } }
        guard let min = group(2).flatMap(Double.init), let sec = group(3).flatMap(Double.init) else { return nil }
        let hours = group(1).flatMap(Double.init) ?? 0
        let millis = group(4).flatMap { Double("0." + $0) } ?? 0
        return hours * 3600 + min * 60 + sec + millis
    }

    private static func clean(_ s: String) -> String {
        var out = s
        if let re = tagRegex {
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "")
        }
        return out
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespaces)
    }
}


/// Pulls the first .srt / .vtt / .ass / .ssa out of a ZIP (stored or deflate). Many subtitle add-ons serve zips.
enum SubtitleZip {
    private static let wanted: Set<String> = ["srt", "vtt", "ass", "ssa"]

    static func firstSubtitle(in zip: Data) -> Data? {
        let d = [UInt8](zip)
        func u16(_ o: Int) -> Int { o + 1 < d.count ? Int(d[o]) | Int(d[o + 1]) << 8 : 0 }
        func u32(_ o: Int) -> Int { o + 3 < d.count ? u16(o) | u16(o + 2) << 16 : 0 }
        guard d.count > 22 else { return nil }

        var eocd = -1
        var i = d.count - 22
        let lowest = max(0, d.count - 22 - 65_535)
        while i >= lowest {
            if u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { return nil }

        let count = u16(eocd + 10)
        var p = u32(eocd + 16)   // central directory offset
        for _ in 0..<count {
            guard p + 46 <= d.count, u32(p) == 0x02014b50 else { return nil }
            let method = u16(p + 10), csize = u32(p + 20)
            let nameLen = u16(p + 28), extraLen = u16(p + 30), commentLen = u16(p + 32)
            let local = u32(p + 42)
            guard p + 46 + nameLen <= d.count else { return nil }
            let name = String(decoding: d[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self).lowercased()
            p += 46 + nameLen + extraLen + commentLen

            guard let ext = name.split(separator: ".").last, wanted.contains(String(ext)),
                  !name.contains("__macosx"), !name.hasSuffix("/"),
                  local + 30 <= d.count, u32(local) == 0x04034b50 else { continue }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + csize <= d.count else { continue }
            let chunk = Data(d[start..<(start + csize)])
            if method == 0 { return chunk }
            if method == 8 { return inflate(chunk) }   // raw deflate
        }
        return nil
    }

    private static func inflate(_ data: Data) -> Data? {
        guard let out = try? (data as NSData).decompressed(using: .zlib) else { return nil }
        return Data(referencing: out)
    }
}
