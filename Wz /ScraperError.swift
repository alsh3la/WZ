//
//  ScraperError.swift
//  Grim
//
//  Created by rs on 25/07/2026.
//


//
//  WarzoneMetaScraper.swift
//  Grim
//
//  Self-contained scraper: no hosted JSON, no remoteURL. The app fetches
//  wzstats.gg directly and parses the Resurgence recommended loadout for
//  each tracked weapon. wzstats server-renders this content (confirmed by
//  fetching a weapon page with plain HTTP — the "Recommended" attachment
//  block is present in the raw response), so a WKWebView / JS engine is
//  NOT required — URLSession is enough.
//
//  This is a text-pattern parser, not a DOM parser (no HTML parsing lib
//  in this target). It strips tags to plain text, then walks the
//  Resurgence-specific section of that text using a fixed vocabulary of
//  slot names as anchors. It's more resilient to CSS/markup churn than a
//  selector-based scrape, but it WILL break if wzstats changes the
//  wording of "Recommended", "Code", slot labels, or the section headers
//  it uses to separate playlists (Battle Royale / Resurgence / Ranked /
//  Iron Gauntlet / etc). If parsing starts silently returning empty
//  results, check those literals first.
//

import Foundation

// MARK: - Errors

enum ScraperError: Error {
    case badResponse
    case sectionNotFound(gun: String)
    case noAttachmentsParsed(gun: String)
}

// MARK: - Scraper

actor WarzoneMetaScraper {
    static let shared = WarzoneMetaScraper()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (compatible; WzApp/1.0; +https://github.com/alsh3la)"
        ]
        return URLSession(configuration: config)
    }()

    /// Delay between consecutive weapon-page fetches. Keep this polite —
    /// this runs from every install on its own schedule, not from one
    /// centralized job, so the aggregate request volume across users adds
    /// up fast even at a "reasonable" per-request pace.
    private let politeDelayNanoseconds: UInt64 = 400_000_000 // 0.4s

    /// Fetches the Resurgence recommended loadout for a single weapon.
    /// `slug` must match wzstats' `/best-loadouts/{slug}` path.
    func fetchLoadout(slug: String, gunName: String) async throws -> [WeaponAttachment] {
        guard let url = URL(string: "https://wzstats.gg/best-loadouts/\(slug)") else {
            throw ScraperError.badResponse
        }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else {
            throw ScraperError.badResponse
        }
        let text = Self.htmlToText(html)
        return try Self.parseResurgenceRecommended(from: text, gunName: gunName)
    }

    /// Fetches loadouts for several weapons in sequence with a polite
    /// delay between requests. Returns whatever succeeded — a single
    /// weapon's page changing shape or timing out doesn't drop the rest.
    func fetchLoadouts(slugs: [(slug: String, name: String)]) async -> [String: [WeaponAttachment]] {
        var results: [String: [WeaponAttachment]] = [:]
        for (index, entry) in slugs.enumerated() {
            if index > 0 {
                try? await Task.sleep(nanoseconds: politeDelayNanoseconds)
            }
            do {
                results[entry.slug] = try await fetchLoadout(slug: entry.slug, gunName: entry.name)
            } catch {
                // Skip this weapon this round; caller keeps whatever was
                // cached from a previous successful run for it.
                continue
            }
        }
        return results
    }

    // MARK: - HTML → text

    /// Strips tags and script/style content, decodes the handful of HTML
    /// entities that show up in weapon names (mainly `"` from barrel
    /// lengths), and collapses whitespace. Good enough for text-pattern
    /// matching; not a general-purpose HTML→text converter.
    static func htmlToText(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(of: "(?is)<script.*?</script>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?is)<style.*?</style>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?is)<[^>]+>", with: " ", options: .regularExpression)
        text = text
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Section isolation

    /// wzstats' weapon page stacks multiple playlists (Battle Royale,
    /// Resurgence, BR Ranked, Resurgence Ranked, Iron Gauntlet, ...) on
    /// one page, each with its own "Recommended" block. We need the
    /// Resurgence one specifically, so first isolate that section by its
    /// header, bounded by the next "Related Articles" marker that closes
    /// every section on the page.
    private static func isolateResurgenceSection(in text: String, gunName: String) throws -> String {
           // "Best VST Loadout for Warzone Resurgence in Season 4" — but not
           // "...Resurgence Ranked..." (different section). Match up to
           // "in Season" so "Resurgence Ranked" can't satisfy this pattern.
           let headerPattern = "for Warzone Resurgence in Season"
           guard let headerRange = text.range(of: headerPattern) else {
               throw ScraperError.sectionNotFound(gun: gunName)
           }
           let afterHeader = text[headerRange.upperBound...]
           // Every subsequent playlist section's header contains this same
           // substring ("...Loadout for Warzone BR Ranked in Season X",
           // "...Loadout for Warzone Iron Gauntlet in Season X", etc), so it
           // reliably marks where the next section starts. If Resurgence
           // happens to be the last section on the page, there's nothing to
           // bound against — take the rest of the text; the regex below
           // only matches well-formed attachment triples anyway, so trailing
           // unrelated content (perks, related guns) is harmless noise.
           guard let endRange = afterHeader.range(of: "Loadout for Warzone") else {
               return String(afterHeader)
           }
           return String(afterHeader[afterHeader.startIndex..<endRange.lowerBound])
       }

    // MARK: - Attachment parsing

    /// Slot vocabulary used as anchors to split the flat "Recommended"
    /// text block into (name, slot, unlock) triples. Longer/two-word
    /// slots must be checked before their substrings (e.g. "Rear Grip"
    /// before a bare "Grip" would ever be added).
    private static let knownSlots = [
        "Rear Grip", "Fire Mods", "Underbarrel", "Magazine", "Barrel",
        "Muzzle", "Stock", "Optic", "Laser", "Ammo"
    ]

    static func parseResurgenceRecommended(from pageText: String, gunName: String) throws -> [WeaponAttachment] {
        let section = try isolateResurgenceSection(in: pageText, gunName: gunName)

        guard let recRange = section.range(of: "Recommended") else {
            throw ScraperError.noAttachmentsParsed(gun: gunName)
        }
        let afterRecommended = section[recRange.upperBound...]
        // "Code" prefixes the loadout code (e.g. "CodeS12-9SHVG-5L11") and
        // reliably closes the recommended block.
        let recommendedBlock: Substring
        if let codeRange = afterRecommended.range(of: "Code") {
            recommendedBlock = afterRecommended[afterRecommended.startIndex..<codeRange.lowerBound]
        } else {
            recommendedBlock = afterRecommended
        }

        let slotAlternation = knownSlots
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")
        // Captures: attachment name (greedy but non-crossing), the slot
        // keyword, then either "Level N", "Armory Not Unlocked?",
        // "Prestige Not Unlocked?", or "Battle Pass Not Unlocked?".
        let pattern = #"([A-Z0-9][A-Z0-9.\-"'\s]*?)\s+(\#(slotAlternation))\s+(Level\s+\d+|Armory Not Unlocked\?|Prestige Not Unlocked\?|Battle Pass Not Unlocked\?)"#

        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            throw ScraperError.noAttachmentsParsed(gun: gunName)
        }

        let blockString = String(recommendedBlock)
        let nsRange = NSRange(blockString.startIndex..<blockString.endIndex, in: blockString)
        let matches = regex.matches(in: blockString, range: nsRange)

        var attachments: [WeaponAttachment] = []
               var seenSlots = Set<String>()
               for match in matches {
                   guard let nameRange = Range(match.range(at: 1), in: blockString),
                         let slotRange = Range(match.range(at: 2), in: blockString),
                         let unlockRange = Range(match.range(at: 3), in: blockString) else { continue }

                   let name = blockString[nameRange].trimmingCharacters(in: .whitespaces)
                   let slot = String(blockString[slotRange])
                   let unlockText = blockString[unlockRange]

                   // A single loadout uses each slot exactly once. Hitting a
                   // slot we've already seen means we've run into the next
                   // alternate list (e.g. "Sniper Support") that sits right
                   // next to "Recommended" in the DOM — stop here rather than
                   // slurping its attachments in too.
                   if seenSlots.contains(slot) {
                       break
                   }
                   seenSlots.insert(slot)

                   let unlock: WeaponAttachment.UnlockRequirement
                   if unlockText.hasPrefix("Level") {
                       let digits = unlockText.filter(\.isNumber)
                       unlock = Int(digits).map { .level($0) } ?? .unknown
                   } else if unlockText.hasPrefix("Armory") {
                       unlock = .armory
                   } else {
                       unlock = .unknown
                   }

                   guard !name.isEmpty else { continue }
                   attachments.append(WeaponAttachment(slot: slot, name: name, unlock: unlock))
               }

        guard !attachments.isEmpty else {
            throw ScraperError.noAttachmentsParsed(gun: gunName)
        }
        return attachments
    }
}
