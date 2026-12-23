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

// MARK: - Mode

/// The playlists Grim follows. A weapon page on wzstats carries the loadouts
/// of both, one under the other, so one page load serves the two.
enum MetaMode: String, CaseIterable, Identifiable, Sendable {
    case resurgence, multiplayer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .resurgence:  return "Resurgence"
        case .multiplayer: return "Multiplayer"
        }
    }

    /// The page that ranks this playlist's weapons.
    var metaURL: URL {
        switch self {
        case .resurgence:  return URL(string: "https://wzstats.gg/warzone/meta/resurgence")!
        case .multiplayer: return URL(string: "https://wzstats.gg/mw4/meta")!
        }
    }

    /// Whether `text` is this playlist's section header on a weapon page:
    /// "Best X Loadout for Warzone Resurgence in Season 1",
    /// "Best X Loadout for Modern Warfare 4 Multiplayer in Season 1".
    func isHeader(_ text: String) -> Bool {
        switch self {
        case .resurgence:  return text.contains("for Warzone Resurgence in Season")
        case .multiplayer: return text.contains("Loadout for ") && text.contains(" Multiplayer in Season")
        }
    }
}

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

    // MARK: - Token-based parsing (preferred)

    /// HTML → ordered text tokens, one per text run between tags. Element
    /// boundaries survive (unlike `htmlToText`, which flattens everything
    /// into one string), so "Locus PX3 Canted | Optic | Level 32" stays three
    /// separate tokens and an attachment name can never swallow surrounding
    /// page text.
    static func htmlToTokens(_ html: String) -> [String] {
        var text = html
        text = text.replacingOccurrences(of: "(?is)<script.*?</script>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?is)<style.*?</style>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?s)<!--.*?-->", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?is)<[^>]+>", with: "\u{1F}", options: .regularExpression)
        text = text
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        return text.components(separatedBy: "\u{1F}")
            .map {
                $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
    }

    /// A weapon page's raw HTML by plain HTTP. The loadouts are in the
    /// server's own answer, so this is much faster than a web view.
    func pageHTML(slug: String) async throws -> String {
        guard let url = URL(string: "https://wzstats.gg/best-loadouts/\(slug)") else {
            throw ScraperError.badResponse
        }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else {
            throw ScraperError.badResponse
        }
        return html
    }

    /// Every mode's recommended loadout found on one weapon page. A mode the
    /// page has no loadout for is simply missing.
    static func parseLoadouts(fromHTML html: String, slug: String) -> [MetaMode: [WeaponAttachment]] {
        let tokens = htmlToTokens(html)
        var found: [MetaMode: [WeaponAttachment]] = [:]
        for mode in MetaMode.allCases {
            if let parsed = parseFromTokens(tokens, mode: mode), !parsed.isEmpty { found[mode] = parsed }
        }
        if found[.resurgence] == nil {
            found[.resurgence] = try? parseResurgenceRecommended(from: htmlToText(html), gunName: slug)
        }
        return found
    }

    /// "Season N" read from the Resurgence section header
    /// ("Best X Loadout for Warzone Resurgence in Season N"), e.g. "Season 1".
    /// nil if the page has no such header.
    static func parseSeasonLabel(fromHTML html: String) -> String? {
        for token in htmlToTokens(html) where token.contains("for Warzone Resurgence in Season") {
            guard let range = token.range(of: #"in Season\s+(\d+)"#, options: .regularExpression) else { continue }
            let digits = token[range].filter(\.isNumber)
            if !digits.isEmpty { return "Season \(digits)" }
        }
        return nil
    }

    private static func unlockRequirement(from token: String) -> WeaponAttachment.UnlockRequirement? {
        if token.hasPrefix("Level") {
            if let n = Int(token.filter(\.isNumber)) { return .level(n) }
            return .unknown
        }
        if token.hasPrefix("Armory") { return .armory }
        if token.hasPrefix("Prestige") || token.hasPrefix("Battle Pass") { return .unknown }
        return nil
    }

    /// Layout (confirmed against wzstats.gg/best-loadouts/cronen-osprey-mw4):
    ///   "Best X Loadout for Warzone Resurgence in Season N"   <- header
    ///   "<loadout tab name>"                                   <- e.g. Long Range
    ///   "<attachment name>", "<Slot>", "Level N"  (repeated)
    ///   "<next tab name>" ...                                  <- alternate loadout
    ///   "Up to date for Season N"
    /// The first loadout is the recommended one; a repeated slot means the
    /// alternate loadout started.
    private static func parseFromTokens(_ tokens: [String], mode: MetaMode) -> [WeaponAttachment]? {
        guard let headerIndex = tokens.firstIndex(where: { mode.isHeader($0) }) else {
            return nil
        }

        var attachments: [WeaponAttachment] = []
        var seenSlots = Set<String>()
        var i = headerIndex + 1

        while i < tokens.count {
            let token = tokens[i]

            // End of this section.
            if token.contains("Loadout for ")
                || token.hasPrefix("Up to date for")
                || token.hasPrefix("Updated on")
                || token.hasPrefix("Ranking of")
                || token.hasPrefix("Related Articles") {
                break
            }

            if knownSlots.contains(token),
               i > headerIndex + 1,
               i + 1 < tokens.count,
               let unlock = unlockRequirement(from: tokens[i + 1]) {

                if seenSlots.contains(token) { break }   // alternate loadout started
                seenSlots.insert(token)

                let name = tokens[i - 1]
                let nameIsValid = !name.isEmpty
                    && name.count <= 60
                    && unlockRequirement(from: name) == nil
                    && !knownSlots.contains(name)
                if nameIsValid {
                    attachments.append(WeaponAttachment(slot: token, name: name, unlock: unlock))
                }
                i += 2
            } else {
                i += 1
            }
        }
        return attachments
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
           // Generic "Loadout for " (not just "...for Warzone"): MW4 weapon pages put
           // "Best X Loadout for Modern Warfare 4 Multiplayer" right after the
           // Warzone sections, and bounding only on "Loadout for Warzone" let the
           // Multiplayer loadout leak into the Resurgence parse.
           guard let endRange = afterHeader.range(of: "Loadout for ") else {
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
        // Anchor on the "<Slot> <unlock>" marker only, NOT on the attachment
        // name. The page text reads "<Name> <Slot> Level N" (or "Armory Not
        // Unlocked?" etc), so the name is whatever sits between the previous
        // marker and this slot word. The old pattern restricted names to
        // [A-Z0-9.-"'\s], which truncated or dropped any name containing a
        // lowercase letter (e.g. "FSS IS300 Long Barrel").
        let pattern = #"\b(\#(slotAlternation))\s+(Level\s+\d+|Armory Not Unlocked\?|Prestige Not Unlocked\?|Battle Pass Not Unlocked\?)"#

        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            throw ScraperError.noAttachmentsParsed(gun: gunName)
        }

        let blockString = String(recommendedBlock)
        let nsRange = NSRange(blockString.startIndex..<blockString.endIndex, in: blockString)
        let matches = regex.matches(in: blockString, range: nsRange)

        var attachments: [WeaponAttachment] = []
        var seenSlots = Set<String>()
        var cursor = blockString.startIndex
        for match in matches {
            guard let wholeRange = Range(match.range, in: blockString),
                  let slotRange = Range(match.range(at: 1), in: blockString),
                  let unlockRange = Range(match.range(at: 2), in: blockString) else { continue }

            // Name = text between the previous marker's end and this slot word.
            let name = blockString[cursor..<wholeRange.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            cursor = wholeRange.upperBound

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

            // Attachment names are short. Anything longer is page text that got
            // swallowed between markers — drop it rather than store garbage.
            guard !name.isEmpty, name.count <= 60 else { continue }
            attachments.append(WeaponAttachment(slot: slot, name: name, unlock: unlock))
        }
        guard !attachments.isEmpty else {
            throw ScraperError.noAttachmentsParsed(gun: gunName)
        }
        return attachments
    }
}
