//
//  CitationManager.swift
//  Live Intelligence — turns the model's [S1] markers into links and audits them.
//
//  • valid ids become tappable "[1]" links to the source (opened by Grim's in-app browser)
//  • ids that match no source are removed and recorded (a model must not invent citations)
//  • marks which sources were actually cited, for the sources sheet
//

import Foundation

enum CitationManager {

    struct Result: Equatable {
        var text: String
        var citedIDs: [String]
        var unknownIDs: [String]
    }

    private static let marker = try! NSRegularExpression(pattern: #"\[((?:S\d{1,3})(?:\s*[,;]\s*S\d{1,3})*)\]"#)

    static func process(_ answer: String, sources: [RetrievedSource]) -> Result {
        let byID = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ns = answer as NSString
        var out = ""
        var last = 0
        var cited: [String] = []
        var unknown: [String] = []

        for m in marker.matches(in: answer, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let ids = ns.substring(with: m.range(at: 1))
                .components(separatedBy: CharacterSet(charactersIn: ",;"))
                .map { $0.trimmingCharacters(in: .whitespaces) }
            var links: [String] = []
            for id in ids {
                if let s = byID[id] {
                    if !cited.contains(id) { cited.append(id) }
                    let number = id.dropFirst()
                    links.append("[[\(number)]](\(markdownSafe(s.displayURL)))")
                } else if !unknown.contains(id) {
                    unknown.append(id)
                }
            }
            out += links.joined()
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return Result(text: out, citedIDs: cited, unknownIDs: unknown)
    }

    /// Applies citation results to the sources (cited = true/false).
    static func mark(_ sources: [RetrievedSource], cited: [String]) -> [RetrievedSource] {
        sources.map { var s = $0; s.cited = cited.contains(s.id); return s }
    }

    /// Parentheses and spaces would end a Markdown link early.
    private static func markdownSafe(_ url: URL) -> String {
        url.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            .replacingOccurrences(of: " ", with: "%20")
    }
}
