//
//  ClipKind.swift
//  Grim
//
//  Created by rs on 23/10/2026.
//


//
//  ClipContent.swift
//  Grim
//
//  Cloud Clipboard — "what is this note?" detection + small preferences.
//  Pure Foundation, no UI. Results are cached per note so scrolling stays cheap.
//
//    link / email / phone : the WHOLE note is one of those (so it can be opened in one tap)
//    json                 : parses as a JSON object/array
//    token                : JWT, UUID, hash, API-key-looking strings
//    otp                  : 4–8 digit codes ("123456", "123 456")
//    code                 : source code, shell commands, HTML/XML (heuristic score)
//    text                 : everything else
//

import Foundation

// MARK: - Model

enum ClipKind: Equatable {
    case text, link, email, phone, json, code, token, otp
}

struct ClipInsight: Equatable {
    var kind: ClipKind = .text
    var url: URL? = nil              // link → the page, email → mailto:, phone → tel:
    var badgeTitle: String? = nil    // "JSON", "Token", "Email", …
    var detail: String? = nil        // shown instead of the title when more useful (e.g. a link's host)

    static let plain = ClipInsight()

    /// Code, JSON, tokens and one-time codes read better in a fixed-width font.
    var isMonospaced: Bool {
        switch kind {
        case .json, .code, .token, .otp: return true
        default:                         return false
        }
    }

    var badgeSymbol: String? {
        switch kind {
        case .text:  return nil
        case .link:  return "link"
        case .email: return "envelope"
        case .phone: return "phone"
        case .json:  return "curlybraces"
        case .code:  return "chevron.left.forwardslash.chevron.right"
        case .token: return "key.fill"
        case .otp:   return "number"
        }
    }

    /// One-tap action for notes that are a link / email / phone number.
    var actionTitle: String? {
        switch kind {
        case .link:  return "Open Link"
        case .email: return "Send Email"
        case .phone: return "Call"
        default:     return nil
        }
    }

    var actionSymbol: String? {
        switch kind {
        case .link:  return "safari"
        case .email: return "envelope"
        case .phone: return "phone"
        default:     return nil
        }
    }
}

// MARK: - Analyzer

enum ClipContentAnalyzer {

    private final class Box {
        let insight: ClipInsight
        init(_ insight: ClipInsight) { self.insight = insight }
    }

    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 600
        return c
    }()

    /// Cached. Safe to call from `cellForRowAt`.
    static func insight(for entry: ClipEntry) -> ClipInsight {
        let source = entry.copyText
        let key = NSString(string: "\(entry.id)|\(source.utf8.count)|\(source.prefix(64).hashValue)|\(source.suffix(64).hashValue)")
        if let hit = cache.object(forKey: key) { return hit.insight }
        let result = analyze(source)
        cache.setObject(Box(result), forKey: key)
        return result
    }

    // MARK: Detection

    private static let linkDetector: NSDataDetector? = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
             | NSTextCheckingResult.CheckingType.phoneNumber.rawValue)

    static func analyze(_ raw: String) -> ClipInsight {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.utf8.count <= 200_000 else { return .plain }   // huge notes: don't bother
        let singleLine = !s.contains(where: { $0.isNewline })

        // One-time code
        if singleLine, matches(#"^(?:\d{3}[ -]?\d{3}|\d{4,8})$"#, s) {
            return ClipInsight(kind: .otp, badgeTitle: "OTP")
        }

        // The whole note is a link / email / phone number
        if singleLine, s.count <= 300, let detector = linkDetector {
            let ns = s as NSString
            let hits = detector.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length))
            if hits.count == 1, let hit = hits.first, hit.range.length == ns.length {
                if hit.resultType == .phoneNumber, let number = hit.phoneNumber {
                    let digits = number.filter { $0.isNumber || $0 == "+" }
                    return ClipInsight(kind: .phone, url: URL(string: "tel:\(digits)"), badgeTitle: "Phone")
                }
                if let url = hit.url {
                    if url.scheme == "mailto" {
                        return ClipInsight(kind: .email, url: url, badgeTitle: "Email")
                    }
                    // "main.sh" / "index.md" look like domains; only trust explicit links.
                    let explicit = s.contains("://") || s.lowercased().hasPrefix("www.") || s.contains("/")
                    if explicit {
                        let host = url.host?.replacingOccurrences(of: "www.", with: "")
                        return ClipInsight(kind: .link, url: url, badgeTitle: "Link", detail: host)
                    }
                }
            }
        }

        // JSON
        if let f = s.first, f == "{" || f == "[",
           let l = s.last,  l == "}" || l == "]",
           let data = s.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil {
            return ClipInsight(kind: .json, badgeTitle: "JSON")
        }

        // Token / id / hash
        if singleLine, let label = tokenLabel(s) {
            return ClipInsight(kind: .token, badgeTitle: label)
        }

        // Code
        if looksLikeCode(s) {
            return ClipInsight(kind: .code, badgeTitle: "Code")
        }

        return .plain
    }

    // MARK: Helpers

    private static func matches(_ pattern: String, _ s: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
    }

    private static func tokenLabel(_ s: String) -> String? {
        guard s.count >= 16, s.count <= 2048, !s.contains(where: { $0.isWhitespace }) else { return nil }

        if matches(#"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#, s) { return "UUID" }
        if s.hasPrefix("eyJ"), s.filter({ $0 == "." }).count == 2 { return "JWT" }
        if matches(#"^[0-9a-fA-F]{32,}$"#, s) { return "Hash" }

        let prefixes = ["sk-", "sk_", "pk_", "ghp_", "gho_", "github_pat_", "glpat-", "xox", "AKIA", "AIza", "shpat_"]
        if prefixes.contains(where: { s.hasPrefix($0) }), matches(#"^[A-Za-z0-9_\-\.\+/=:]+$"#, s) { return "Token" }

        // Long, mixed-case, with digits: looks like a key or password.
        guard matches(#"^[A-Za-z0-9_\-\.\+/=]{20,}$"#, s) else { return nil }
        let hasUpper = s.contains(where: { $0.isUppercase })
        let hasLower = s.contains(where: { $0.isLowercase })
        let hasDigit = s.contains(where: { $0.isNumber })
        return (hasUpper && hasLower && hasDigit) ? "Token" : nil
    }

    private static let keywordRegex = try? NSRegularExpression(
        pattern: #"^\s*(?:func |let |var |const |def |class |struct |enum |import |from \S+ import |return\b|if \(|for \(|while \(|public |private |static |#include|using |package |SELECT |INSERT |UPDATE |DELETE FROM|CREATE TABLE|<\?php|#!/)"#,
        options: [.anchorsMatchLines])

    private static let shellRegex = try? NSRegularExpression(
        pattern: #"^\s*(?:\$ |sudo |git |npm |npx |yarn |pnpm |pip3? |brew |curl |wget |docker |kubectl |cd |ssh |scp |chmod |export |python3? |node |swift |xcodebuild |apt(?:-get)? )"#,
        options: [.anchorsMatchLines])

    private static let codeSymbols = Set("{}[]();=<>/\\|&*$#`~^")

    private static func looksLikeCode(_ s: String) -> Bool {
        // HTML / XML
        if s.hasPrefix("<"), s.hasSuffix(">"), s.contains("</") || s.contains("/>") { return true }

        let ns = s as NSString
        let full = NSRange(location: 0, length: ns.length)
        let lines = s.split(whereSeparator: { $0.isNewline })

        // Shell commands: "git commit -m …", "curl https://… | sh"
        let shellHits = shellRegex?.numberOfMatches(in: s, options: [], range: full) ?? 0
        if shellHits >= 1, s.contains(" -") || s.contains("/") || s.contains("&&") || s.contains("|") { return true }

        let keywordHits = keywordRegex?.numberOfMatches(in: s, options: [], range: full) ?? 0
        let symbolCount = s.reduce(0) { codeSymbols.contains($1) ? $0 + 1 : $0 }
        let ratio = Double(symbolCount) / Double(max(s.count, 1))
        let indented = lines.count >= 2 && lines.contains { $0.hasPrefix("  ") || $0.hasPrefix("\t") }
        let endings = lines.filter { l in
            let t = l.trimmingCharacters(in: .whitespaces)
            return t.hasSuffix(";") || t.hasSuffix("{") || t.hasSuffix("}")
        }.count

        var score = 0
        if keywordHits >= 1 { score += 1 }
        if keywordHits >= 3 { score += 1 }
        if indented { score += 1 }
        if endings >= 2 { score += 1 }
        if ratio > 0.08, s.count >= 12 { score += 1 }
        return score >= 2
    }
}

// MARK: - Preferences

/// What a single tap on a note does. The other action lives on the small trailing button.
enum ClipTapAction: String {
    case open     // tap → expanded sheet, small button copies
    case copy     // tap → copies,         small button opens the sheet
}

enum ClipboardPreferences {
    private static let tapKey = "RSCod.clipboardTapAction"

    static var tapAction: ClipTapAction {
        get { ClipTapAction(rawValue: UserDefaults.standard.string(forKey: tapKey) ?? "") ?? .open }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: tapKey) }
    }
}