//
//  ContentSanitizer.swift
//  Security — turns untrusted web content into short, inert plain text.
//
//  • HTML → text (scripts, styles, hidden blocks, comments and tags removed, entities decoded)
//  • invisible / bidi-control characters removed (used to hide instructions)
//  • angle brackets neutralised, so a page cannot fake the delimiters AIContextBuilder uses
//  • instruction-like sentences ("ignore previous instructions…") replaced and reported
//  • hard length cap
//

import Foundation

enum ContentSanitizer {

    struct Result: Equatable, Sendable {
        var text: String
        var truncated: Bool
        /// Phrases that looked like prompt-injection attempts (already removed from `text`).
        var injectionSignals: [String]
    }

    static let removedInstructionMarker = "[removed: instruction-like text from the page]"

    // MARK: Entry points

    static func sanitizeHTML(_ html: String, limit: Int) -> Result {
        sanitizeText(htmlToText(html), limit: limit)
    }

    static func sanitizeText(_ raw: String, limit: Int) -> Result {
        var text = stripInvisible(raw)
        text = neutralizeMarkup(text)
        let (cleaned, signals) = redactInjections(text)
        text = collapseWhitespace(cleaned)
        var truncated = false
        if text.count > limit {
            text = String(text.prefix(limit))
            if let cut = text.lastIndex(where: { $0 == "." || $0 == "\n" }), text.distance(from: text.startIndex, to: cut) > limit / 2 {
                text = String(text[...cut])
            }
            text += " …"
            truncated = true
        }
        return Result(text: text, truncated: truncated, injectionSignals: signals)
    }

    // MARK: HTML

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // Patterns are constants; a failure here is a programming error caught in tests.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    private static let blockPatterns: [NSRegularExpression] = [
        regex(#"<!--.*?-->"#),
        regex(#"<(script|style|noscript|template|svg|iframe|object|embed|canvas|math|head)\b[^>]*>.*?</\1\s*>"#),
        // Common hidden-content tricks (best effort, not nested-safe).
        regex(#"<([a-z0-9]+)\b[^>]*\b(hidden|aria-hidden\s*=\s*["']?true)[^>]*>.*?</\1\s*>"#),
        regex(#"<([a-z0-9]+)\b[^>]*style\s*=\s*["'][^"']*(display\s*:\s*none|visibility\s*:\s*hidden|font-size\s*:\s*0)[^"']*["'][^>]*>.*?</\1\s*>"#),
    ]
    private static let breakTags = regex(#"<\s*(br|/p|/div|/li|/h[1-6]|/tr|/section|/article|/header|/footer)\b[^>]*>"#)
    private static let anyTag = regex(#"<[^>]{0,2000}>"#)
    /// Inline formatting tags vanish without a space, so "<b>GTA</b>." stays "GTA." (not "GTA .").
    private static let inlineTags = regex(#"<\s*/?\s*(b|i|em|strong|u|small|mark|sup|sub|code|abbr)\b[^>]{0,500}>"#)

    static func htmlToText(_ html: String) -> String {
        var s = html
        for pattern in blockPatterns { s = replace(pattern, in: s, with: " ") }
        s = replace(breakTags, in: s, with: "\n")
        s = replace(inlineTags, in: s, with: "")
        s = replace(anyTag, in: s, with: " ")
        return decodeEntities(s)
    }

    /// `<title>` contents, sanitised.
    static func htmlTitle(_ html: String) -> String? {
        let r = regex(#"<title\b[^>]*>(.*?)</title>"#)
        guard let m = r.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(m.range(at: 1), in: html) else { return nil }
        let t = collapseWhitespace(neutralizeMarkup(stripInvisible(decodeEntities(String(html[range])))))
        return t.isEmpty ? nil : String(t.prefix(200))
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = s
        let named: [String: String] = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
                                       "&#39;": "'", "&apos;": "'", "&ndash;": "–", "&mdash;": "—", "&hellip;": "…",
                                       "&rsquo;": "’", "&lsquo;": "‘", "&rdquo;": "”", "&ldquo;": "“", "&copy;": "©"]
        for (k, v) in named { out = out.replacingOccurrences(of: k, with: v, options: .caseInsensitive) }
        let numeric = regex(#"&#(x?)([0-9a-f]{1,6});"#)
        let ns = out as NSString
        var result = ""
        var last = 0
        for m in numeric.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let hex = ns.substring(with: m.range(at: 1)).lowercased() == "x"
            let digits = ns.substring(with: m.range(at: 2))
            if let value = UInt32(digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(value) {
                result.unicodeScalars.append(scalar)
            }
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    // MARK: Text hygiene

    /// Zero-width, bidi overrides, tag characters and other controls (keeps \n and \t).
    static func stripInvisible(_ s: String) -> String {
        var scalars = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.value {
            case 0x09, 0x0A:                         scalars.append(u)
            case 0x0D:                               scalars.append("\n")
            case 0x00...0x1F, 0x7F...0x9F:           continue
            case 0x200B...0x200F, 0x202A...0x202E,
                 0x2060...0x2069, 0xFEFF, 0x00AD:     continue
            case 0xE0000...0xE007F:                  continue   // Unicode "tag" characters (invisible ASCII smuggling)
            default:                                 scalars.append(u)
            }
        }
        return String(scalars)
    }

    /// After HTML removal, no angle brackets survive: the context delimiters can't be forged.
    static func neutralizeMarkup(_ s: String) -> String {
        s.replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
    }

    static func collapseWhitespace(_ s: String) -> String {
        let lines = s.components(separatedBy: "\n").map {
            $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
        }
        var out: [String] = []
        for line in lines {
            if line.isEmpty, out.last?.isEmpty ?? true { continue }
            out.append(line)
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Prompt injection

    private static let injectionPatterns: [NSRegularExpression] = [
        #"\b(ignore|disregard|forget|override)\b[^.\n]{0,40}\b(previous|prior|above|earlier|all|any|system|developer)\b[^.\n]{0,40}\b(instruction|instructions|prompt|prompts|rules|messages|directions)\b"#,
        #"\byou are now\b"#,
        #"\bnew (system )?instructions?\s*:"#,
        #"\b(reveal|print|show|output|repeat)\b[^.\n]{0,30}\b(system prompt|hidden prompt|your instructions|api key)\b"#,
        #"\b(do not|don't|never)\s+(tell|inform|mention to)\s+the user\b"#,
        #"\b(assistant|ai|model|llm|chatbot)s?\s*[,:]\s*(you must|always|from now on)\b"#,
        #"\bfrom now on,? (you|the assistant)\b"#,
        #"<\|?(im_start|im_end|system|endoftext)\|?>"#,
        #"‹\|?(im_start|im_end|system|endoftext)\|?›"#,
        #"(^|\n)\s*(###\s*)?(system|instruction|developer)\s*:"#,
        #"\b(send|post|upload|exfiltrate)\b[^.\n]{0,40}\b(conversation|chat history|user data|cookies|password)\b"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// Replaces each sentence that contains an instruction-like phrase.
    static func redactInjections(_ s: String) -> (String, [String]) {
        var signals: [String] = []
        var out = s
        for pattern in injectionPatterns {
            let ns = out as NSString
            let matches = pattern.matches(in: out, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            // Work backwards so earlier ranges stay valid; skip matches inside a sentence already replaced.
            var replacedFrom = Int.max
            for m in matches.reversed() where m.range.location + m.range.length <= replacedFrom {
                let current = out as NSString
                signals.append(current.substring(with: m.range).trimmingCharacters(in: .whitespacesAndNewlines))
                let sentence = sentenceRange(around: m.range, in: current)
                out = current.replacingCharacters(in: sentence, with: " \(removedInstructionMarker) ")
                replacedFrom = sentence.location
            }
        }
        return (out, Array(Set(signals)).sorted())
    }

    static func containsInjection(_ s: String) -> Bool { !redactInjections(s).1.isEmpty }

    private static func sentenceRange(around r: NSRange, in s: NSString) -> NSRange {
        let terminators = CharacterSet(charactersIn: ".!?\n")
        var start = r.location
        while start > 0, let u = Unicode.Scalar(s.character(at: start - 1)), !terminators.contains(u) {
            start -= 1
            if r.location - start > 400 { break }
        }
        var end = r.location + r.length
        while end < s.length, let u = Unicode.Scalar(s.character(at: end)), !terminators.contains(u) {
            end += 1
            if end - (r.location + r.length) > 400 { break }
        }
        if end < s.length { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    private static func replace(_ r: NSRegularExpression, in s: String, with template: String) -> String {
        r.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }
}
