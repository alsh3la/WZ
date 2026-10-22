//
//  PerkScrapeError.swift
//  Grim
//
//  Created by rs on 25/07/2026.
//


//
//  PerksTierListScraper.swift
//  Grim
//
//  Parser for wzstats.gg/warzone-2/loadouts/best-perks-tier-list/resurgence.
//
//  Structure (confirmed by fetching the live page) is much simpler than
//  the weapon loadout page: "Perk 1 / Perk 2 / Perk 3" up top is just a
//  client-side filter over ONE flat list — every perk already carries
//  its own slot label inline. No hidden tabs to fight, one page fetch is
//  enough. The list is grouped under tier headers (META, TIER A, TIER B,
//  TIER C, TIER D) stacked top to bottom.
//
//  Text example (after tag-stripping), one entry:
//    "Sprinter Perk 2"
//  preceded somewhere above by a tier header:
//    "META"
//

import Foundation

// MARK: - Errors

enum PerkScrapeError: Error {
    case badResponse
    case noEntriesParsed
}

// MARK: - Model

struct PerkTierEntry: Identifiable, Codable, Hashable {
    var id: String { name }
    let name: String
    /// "Perk 1" / "Perk 2" / "Perk 3", exactly as shown on site.
    let slotLabel: String
    /// "META" / "TIER A" / "TIER B" / "TIER C" / "TIER D", site's own wording.
    let tier: String
    let iconURLString: String?
}

// MARK: - Parser

enum PerksTierListParser {

    private static let tierPattern = "META|TIER A|TIER B|TIER C|TIER D"
    /// Perk names are Title Case, 1–3 words ("Sprinter", "Field Medic",
    /// "Drill Instructor"). Bounded to 3 words so it can't run on past a
    /// perk name into unrelated text.
    private static let entryPattern =
        #"([A-Z][A-Za-z''.\-]*(?:\s[A-Z][A-Za-z''.\-]*){0,2})\s+Perk\s+([1-3])\b"#

    /// Parses the flat perk list out of the page's tag-stripped text.
    /// Tier headers and entries are interleaved in document order — walk
    /// both regexes' matches together sorted by position, tracking
    /// whichever tier header was most recently passed.
    static func parseEntries(from strippedText: String, iconURLs: [String]) throws -> [PerkTierEntry] {
        guard let headerRegex = try? NSRegularExpression(pattern: tierPattern),
              let entryRegex = try? NSRegularExpression(pattern: entryPattern) else {
            throw PerkScrapeError.noEntriesParsed
        }

        let fullRange = NSRange(strippedText.startIndex..<strippedText.endIndex, in: strippedText)

        enum Token {
            case header(String)
            case entry(name: String, slot: String)
        }

        let headerMatches = headerRegex.matches(in: strippedText, range: fullRange)
        let headerRanges = headerMatches.map(\.range)

        var positioned: [(location: Int, token: Token)] = []

        for match in headerMatches {
            guard let r = Range(match.range, in: strippedText) else { continue }
            positioned.append((match.range.location, .header(String(strippedText[r]))))
        }

        for match in entryRegex.matches(in: strippedText, range: fullRange) {
            // A tier header like "TIER A" can false-match the name
            // pattern (the lone capital "A" reads as a valid 1-word
            // "name" if something with "Perk N" happens to follow
            // shortly after). Discard any entry match that overlaps a
            // header's own range.
            let overlapsHeader = headerRanges.contains { NSIntersectionRange($0, match.range).length > 0 }
            if overlapsHeader { continue }

            guard let nameRange = Range(match.range(at: 1), in: strippedText),
                  let slotRange = Range(match.range(at: 2), in: strippedText) else { continue }
            let name = strippedText[nameRange].trimmingCharacters(in: .whitespaces)
            let slot = "Perk " + strippedText[slotRange]
            positioned.append((match.range.location, .entry(name: name, slot: slot)))
        }

        positioned.sort { $0.location < $1.location }

        var currentTier: String?
        var iconIndex = 0
        var entries: [PerkTierEntry] = []

        for (_, token) in positioned {
            switch token {
            case .header(let tier):
                currentTier = tier
            case .entry(let name, let slot):
                guard let tier = currentTier, !name.isEmpty else { continue }
                let icon = iconIndex < iconURLs.count ? iconURLs[iconIndex] : nil
                iconIndex += 1
                entries.append(PerkTierEntry(name: name, slotLabel: slot, tier: tier, iconURLString: icon))
            }
        }

        guard !entries.isEmpty else { throw PerkScrapeError.noEntriesParsed }
        return entries
    }

    /// Perk icon `src` attributes don't survive htmlToText's tag
    /// stripping (attributes aren't text nodes), so this runs on the raw
    /// HTML separately, in document order, to line back up with the
    /// entries parsed above by index.
    static func extractIconURLs(fromRawHTML html: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"https://img\.wzstats\.gg/[a-z0-9\-]+/perksV2"#
        ) else { return [] }
        let ns = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
    }
}
