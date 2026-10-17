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
        guard let text = SubtitleParser.decode(data, language: sub.language) else { return [] }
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
