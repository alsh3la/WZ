//
//  PasswordSecurity.swift
//  Grim
//
//  Security helpers for the Password Manager (PasswordManager.swift).
//  • PasswordSettings     – auto-lock, clipboard timeout, privacy shield, sorting
//  • PasswordCategory     – smart categories + SmartCategorizer (automatic grouping by site type)
//  • PasswordGenerator    – random passwords and EFF-wordlist passphrases
//  • PasswordStrength     – offline strength estimate (entropy, patterns, common-password list)
//  • PasswordHealthReport – weak / reused / duplicate / old / insecure audit + score
//  • TOTPConfig, Base32   – RFC 6238 one-time codes (otpauth:// links), QR reading from images
//  • SecureClipboard      – copies with an expiry, local-only, marked as concealed
//  • PMScreenCapture      – tells views when the screen is being recorded or mirrored
//
//  Everything here runs on the device. Nothing is sent anywhere.
//

import SwiftUI
import UIKit
import CryptoKit
import CoreImage
import UniformTypeIdentifiers

// MARK: - Settings

private enum PMDefaultsKey {
    static let autoLock = "pm.autoLockMinutes"
    static let clipboard = "pm.clipboardSeconds"
    static let shield = "pm.privacyShield"
    static let totpAfterFill = "pm.copyTOTPAfterFill"
    static let grouped = "pm.groupByCategory"
    static let sort = "pm.sortOrder"
}

enum PasswordSortOrder: String, CaseIterable, Identifiable {
    case name, recentlyUpdated, recentlyUsed, newest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name:            return "Name"
        case .recentlyUpdated: return "Recently Edited"
        case .recentlyUsed:    return "Recently Used"
        case .newest:          return "Newest"
        }
    }
}

@MainActor
final class PasswordSettings: ObservableObject {
    static let shared = PasswordSettings()

    /// Minutes without activity before the vault locks itself. 0 = only when you leave.
    @Published var autoLockMinutes: Int {
        didSet {
            UserDefaults.standard.set(autoLockMinutes, forKey: PMDefaultsKey.autoLock)
            PasswordStore.shared.touch()
        }
    }
    /// Seconds a copied secret stays on the clipboard.
    @Published var clipboardSeconds: Int {
        didSet { UserDefaults.standard.set(clipboardSeconds, forKey: PMDefaultsKey.clipboard) }
    }
    /// Covers the screen whenever the app is not active, so the app switcher shows nothing.
    @Published var privacyShield: Bool {
        didSet { UserDefaults.standard.set(privacyShield, forKey: PMDefaultsKey.shield) }
    }
    /// After the browser fills a password, copy that login's 2FA code.
    @Published var copyTOTPAfterFill: Bool {
        didSet { UserDefaults.standard.set(copyTOTPAfterFill, forKey: PMDefaultsKey.totpAfterFill) }
    }
    @Published var groupByCategory: Bool {
        didSet { UserDefaults.standard.set(groupByCategory, forKey: PMDefaultsKey.grouped) }
    }
    @Published var sortOrder: PasswordSortOrder {
        didSet { UserDefaults.standard.set(sortOrder.rawValue, forKey: PMDefaultsKey.sort) }
    }

    static let autoLockChoices = [0, 1, 2, 5, 10, 30]
    static let clipboardChoices = [15, 30, 60, 90, 120]

    private init() {
        let d = UserDefaults.standard
        autoLockMinutes = d.object(forKey: PMDefaultsKey.autoLock) as? Int ?? 5
        clipboardSeconds = d.object(forKey: PMDefaultsKey.clipboard) as? Int ?? 30
        privacyShield = d.object(forKey: PMDefaultsKey.shield) as? Bool ?? true
        copyTOTPAfterFill = d.object(forKey: PMDefaultsKey.totpAfterFill) as? Bool ?? true
        groupByCategory = d.object(forKey: PMDefaultsKey.grouped) as? Bool ?? true
        sortOrder = PasswordSortOrder(rawValue: d.string(forKey: PMDefaultsKey.sort) ?? "") ?? .name
    }

    /// Readable from any thread (SecureClipboard is not tied to the main actor).
    nonisolated static var currentClipboardSeconds: TimeInterval {
        let value = UserDefaults.standard.object(forKey: PMDefaultsKey.clipboard) as? Int ?? 30
        return TimeInterval(min(max(value, 10), 600))
    }

    static func autoLockTitle(_ minutes: Int) -> String {
        minutes == 0 ? "Only when leaving" : (minutes == 1 ? "After 1 minute" : "After \(minutes) minutes")
    }
}

// MARK: - Smart categories

enum PasswordCategory: String, Codable, CaseIterable, Identifiable {
    case email, social, finance, crypto, shopping, work, developer
    case entertainment, gaming, travel, health, education, government, utilities, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .email:         return "Email"
        case .social:        return "Social"
        case .finance:       return "Finance"
        case .crypto:        return "Crypto"
        case .shopping:      return "Shopping"
        case .work:          return "Work"
        case .developer:     return "Developer"
        case .entertainment: return "Entertainment"
        case .gaming:        return "Gaming"
        case .travel:        return "Travel"
        case .health:        return "Health"
        case .education:     return "Education"
        case .government:    return "Government"
        case .utilities:     return "Utilities"
        case .other:         return "Other"
        }
    }

    var symbol: String {
        switch self {
        case .email:         return "envelope.fill"
        case .social:        return "person.2.fill"
        case .finance:       return "creditcard.fill"
        case .crypto:        return "bitcoinsign.circle.fill"
        case .shopping:      return "bag.fill"
        case .work:          return "briefcase.fill"
        case .developer:     return "chevron.left.forwardslash.chevron.right"
        case .entertainment: return "play.tv.fill"
        case .gaming:        return "gamecontroller.fill"
        case .travel:        return "airplane"
        case .health:        return "cross.case.fill"
        case .education:     return "graduationcap.fill"
        case .government:    return "building.columns.fill"
        case .utilities:     return "bolt.fill"
        case .other:         return "square.grid.2x2.fill"
        }
    }

    var color: Color {
        switch self {
        case .email:         return Color(red: 0.36, green: 0.62, blue: 1.00)
        case .social:        return Color(red: 0.62, green: 0.50, blue: 1.00)
        case .finance:       return Color(red: 0.26, green: 0.80, blue: 0.56)
        case .crypto:        return Color(red: 1.00, green: 0.66, blue: 0.22)
        case .shopping:      return Color(red: 1.00, green: 0.48, blue: 0.40)
        case .work:          return Color(red: 0.55, green: 0.66, blue: 0.80)
        case .developer:     return Color(red: 0.40, green: 0.86, blue: 0.90)
        case .entertainment: return Color(red: 0.96, green: 0.40, blue: 0.56)
        case .gaming:        return Color(red: 0.50, green: 0.86, blue: 0.36)
        case .travel:        return Color(red: 0.30, green: 0.74, blue: 1.00)
        case .health:        return Color(red: 1.00, green: 0.42, blue: 0.42)
        case .education:     return Color(red: 0.98, green: 0.80, blue: 0.30)
        case .government:    return Color(red: 0.72, green: 0.72, blue: 0.78)
        case .utilities:     return Color(red: 1.00, green: 0.84, blue: 0.20)
        case .other:         return Color(red: 0.55, green: 0.58, blue: 0.66)
        }
    }
}

/// Puts each login into a category from its website (and title, for logins without one).
/// A category picked by hand in the editor always wins.
enum SmartCategorizer {

    static func category(for entry: PasswordEntry) -> PasswordCategory {
        entry.category ?? detect(website: entry.website, title: entry.title)
    }

    static func detect(website: String, title: String) -> PasswordCategory {
        let host = PasswordAutofill.normalizedHost(website) ?? ""
        if !host.isEmpty {
            // Most specific first: "aws.amazon.com" is Developer, "amazon.com" is Shopping.
            if let known = knownSites[host] { return known }
            if let known = knownSites[PasswordAutofill.siteKey(host)] { return known }
            let labels = host.split(separator: ".").map(String.init)
            if labels.contains("gov") || labels.contains("mil") || labels.last == "gov" { return .government }
            if labels.contains("edu") || labels.contains("ac") || labels.last == "edu" { return .education }
        }
        let titleTokens = tokens(title)
        // "Netflix" without a website still lands in Entertainment.
        for token in titleTokens {
            if let known = brands[token] { return known }
        }
        let haystack = tokens(host) + titleTokens
        for (category, words) in keywordRules {
            for token in haystack {
                if words.contains(where: { token == $0 || ($0.count >= 4 && token.contains($0)) }) {
                    return category
                }
            }
        }
        return .other
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
    }

    /// "google" -> .email, built from the known sites below.
    private static let brands: [String: PasswordCategory] = {
        var map: [String: PasswordCategory] = [:]
        for (site, category) in knownSites {
            if let brand = site.split(separator: ".").first.map(String.init), brand.count >= 3, map[brand] == nil {
                map[brand] = category
            }
        }
        return map
    }()

    private static let keywordRules: [(PasswordCategory, [String])] = [
        (.crypto, ["crypto", "coin", "btc", "eth", "bitcoin", "defi", "swap", "ledger", "nft"]),
        (.finance, ["bank", "pay", "credit", "card", "invest", "broker", "loan", "finance", "tax",
                    "insur", "trade", "capital", "money", "mortgage", "savings", "fund", "wallet"]),
        (.email, ["mail", "inbox", "smtp", "imap"]),
        (.government, ["gov", "ministry", "passport", "visa", "police", "council", "municipal"]),
        (.health, ["health", "clinic", "hospital", "pharma", "medic", "doctor", "fitness", "gym",
                   "dental", "care", "lab"]),
        (.education, ["school", "univ", "academy", "course", "learn", "college", "student", "campus", "edu"]),
        (.travel, ["air", "flight", "hotel", "travel", "trip", "booking", "rail", "airline", "airways",
                   "taxi", "rental", "tour"]),
        (.gaming, ["game", "gaming", "steam", "xbox", "nintendo", "playstation", "esport", "clan"]),
        (.entertainment, ["tv", "movie", "film", "music", "stream", "video", "anime", "radio",
                          "podcast", "cinema", "manga", "comic"]),
        (.shopping, ["shop", "store", "market", "buy", "deal", "cart", "outlet", "mall", "order"]),
        (.developer, ["dev", "git", "code", "api", "cloud", "host", "server", "docker", "npm", "deploy",
                      "console", "admin", "dashboard"]),
        (.work, ["work", "office", "corp", "hr", "payroll", "team", "crm", "intranet", "vpn", "sso"]),
        (.social, ["social", "chat", "forum", "community", "dating", "messenger", "friends"]),
        (.utilities, ["energy", "electric", "water", "gas", "telecom", "mobile", "internet", "isp",
                      "phone", "power", "utility", "broadband"])
    ]

    private static let knownSites: [String: PasswordCategory] = [
        // Email
        "google.com": .email, "gmail.com": .email, "outlook.com": .email, "live.com": .email,
        "hotmail.com": .email, "yahoo.com": .email, "proton.me": .email, "protonmail.com": .email,
        "icloud.com": .email, "aol.com": .email, "zoho.com": .email, "fastmail.com": .email,
        "tutanota.com": .email, "tuta.com": .email, "gmx.com": .email, "mail.ru": .email, "yandex.com": .email,
        // Social
        "facebook.com": .social, "instagram.com": .social, "x.com": .social, "twitter.com": .social,
        "tiktok.com": .social, "snapchat.com": .social, "reddit.com": .social, "linkedin.com": .social,
        "pinterest.com": .social, "tumblr.com": .social, "discord.com": .social, "telegram.org": .social,
        "whatsapp.com": .social, "threads.net": .social, "bsky.app": .social, "mastodon.social": .social,
        "quora.com": .social, "vk.com": .social, "signal.org": .social, "tinder.com": .social,
        // Finance
        "paypal.com": .finance, "stripe.com": .finance, "wise.com": .finance, "revolut.com": .finance,
        "chase.com": .finance, "bankofamerica.com": .finance, "wellsfargo.com": .finance,
        "citi.com": .finance, "capitalone.com": .finance, "americanexpress.com": .finance,
        "hsbc.com": .finance, "barclays.co.uk": .finance, "monzo.com": .finance, "n26.com": .finance,
        "venmo.com": .finance, "cash.app": .finance, "schwab.com": .finance, "fidelity.com": .finance,
        "vanguard.com": .finance, "robinhood.com": .finance, "etrade.com": .finance, "klarna.com": .finance,
        "mint.com": .finance, "intuit.com": .finance, "turbotax.com": .finance, "alrajhibank.com.sa": .finance,
        "stcpay.com.sa": .finance,
        // Crypto
        "coinbase.com": .crypto, "binance.com": .crypto, "kraken.com": .crypto, "crypto.com": .crypto,
        "bybit.com": .crypto, "okx.com": .crypto, "kucoin.com": .crypto, "metamask.io": .crypto,
        "ledger.com": .crypto, "trezor.io": .crypto, "gemini.com": .crypto, "bitstamp.net": .crypto,
        // Shopping
        "amazon.com": .shopping, "amazon.co.uk": .shopping, "amazon.sa": .shopping, "amazon.ae": .shopping,
        "ebay.com": .shopping, "etsy.com": .shopping, "aliexpress.com": .shopping, "alibaba.com": .shopping,
        "walmart.com": .shopping, "target.com": .shopping, "bestbuy.com": .shopping, "ikea.com": .shopping,
        "shein.com": .shopping, "temu.com": .shopping, "noon.com": .shopping, "zara.com": .shopping,
        "nike.com": .shopping, "adidas.com": .shopping, "costco.com": .shopping, "shopify.com": .shopping,
        // Work
        "slack.com": .work, "zoom.us": .work, "microsoft.com": .work, "office.com": .work,
        "microsoftonline.com": .work, "atlassian.com": .work, "atlassian.net": .work, "notion.so": .work,
        "trello.com": .work, "asana.com": .work, "monday.com": .work, "salesforce.com": .work,
        "dropbox.com": .work, "box.com": .work, "figma.com": .work, "canva.com": .work,
        "miro.com": .work, "airtable.com": .work, "hubspot.com": .work, "docusign.com": .work,
        "adobe.com": .work, "okta.com": .work, "webex.com": .work, "workday.com": .work,
        // Developer
        "github.com": .developer, "gitlab.com": .developer, "bitbucket.org": .developer,
        "stackoverflow.com": .developer, "aws.amazon.com": .developer, "amazonaws.com": .developer,
        "azure.com": .developer, "cloudflare.com": .developer, "digitalocean.com": .developer,
        "heroku.com": .developer, "vercel.com": .developer, "netlify.com": .developer,
        "npmjs.com": .developer, "docker.com": .developer, "apple.com": .developer,
        "firebase.google.com": .developer, "cloud.google.com": .developer, "openai.com": .developer,
        "anthropic.com": .developer, "claude.ai": .developer, "huggingface.co": .developer,
        "godaddy.com": .developer, "namecheap.com": .developer, "hostinger.com": .developer,
        // Entertainment
        "netflix.com": .entertainment, "youtube.com": .entertainment, "spotify.com": .entertainment,
        "disneyplus.com": .entertainment, "hulu.com": .entertainment, "hbomax.com": .entertainment,
        "max.com": .entertainment, "primevideo.com": .entertainment, "twitch.tv": .entertainment,
        "crunchyroll.com": .entertainment, "soundcloud.com": .entertainment, "deezer.com": .entertainment,
        "tidal.com": .entertainment, "shahid.net": .entertainment, "osn.com": .entertainment,
        "anghami.com": .entertainment, "paramountplus.com": .entertainment, "peacocktv.com": .entertainment,
        "audible.com": .entertainment, "goodreads.com": .entertainment, "letterboxd.com": .entertainment,
        // Gaming
        "steampowered.com": .gaming, "steamcommunity.com": .gaming, "epicgames.com": .gaming,
        "playstation.com": .gaming, "xbox.com": .gaming, "nintendo.com": .gaming, "ea.com": .gaming,
        "ubisoft.com": .gaming, "blizzard.com": .gaming, "battle.net": .gaming, "riotgames.com": .gaming,
        "roblox.com": .gaming, "minecraft.net": .gaming, "rockstargames.com": .gaming, "gog.com": .gaming,
        // Travel
        "booking.com": .travel, "airbnb.com": .travel, "expedia.com": .travel, "tripadvisor.com": .travel,
        "uber.com": .travel, "lyft.com": .travel, "careem.com": .travel, "emirates.com": .travel,
        "qatarairways.com": .travel, "saudia.com": .travel, "flynas.com": .travel, "ryanair.com": .travel,
        "delta.com": .travel, "united.com": .travel, "aa.com": .travel, "britishairways.com": .travel,
        "lufthansa.com": .travel, "marriott.com": .travel, "hilton.com": .travel, "agoda.com": .travel,
        "skyscanner.net": .travel, "kayak.com": .travel, "hotels.com": .travel,
        // Health
        "myfitnesspal.com": .health, "fitbit.com": .health, "strava.com": .health, "headspace.com": .health,
        "calm.com": .health, "whoop.com": .health, "zocdoc.com": .health, "mychart.org": .health,
        // Education
        "coursera.org": .education, "udemy.com": .education, "edx.org": .education,
        "khanacademy.org": .education, "duolingo.com": .education, "instructure.com": .education,
        "blackboard.com": .education, "chegg.com": .education, "quizlet.com": .education,
        "skillshare.com": .education, "brilliant.org": .education, "classroom.google.com": .education,
        // Government
        "absher.sa": .government, "my.gov.sa": .government, "login.gov": .government,
        "irs.gov": .government, "gov.uk": .government, "ssa.gov": .government, "usps.com": .government,
        // Utilities
        "att.com": .utilities, "verizon.com": .utilities, "t-mobile.com": .utilities,
        "vodafone.com": .utilities, "stc.com.sa": .utilities, "mobily.com.sa": .utilities,
        "zain.com": .utilities, "comcast.com": .utilities, "xfinity.com": .utilities,
        "nordvpn.com": .utilities, "expressvpn.com": .utilities, "mullvad.net": .utilities,
        "se.com.sa": .utilities
    ]
}

/// Custom tags: trimmed, no duplicates (case-insensitive), at most 24 characters.
enum PMTags {
    static func normalized(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in tags {
            let tag = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
            guard !tag.isEmpty, seen.insert(tag.lowercased()).inserted else { continue }
            out.append(tag)
        }
        return out
    }

    static func contains(_ tags: [String], _ tag: String) -> Bool {
        tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
    }
}

// MARK: - Generator

enum PasswordGenerator {

    struct Options: Codable, Equatable {
        var length: Int = 20
        var uppercase = true
        var lowercase = true
        var digits = true
        var symbols = true
        /// Leaves out characters that look alike (l, 1, I, O, 0).
        var avoidAmbiguous = true
    }

    /// Unchanged signature (used across Grim).
    static func make(length: Int = 20, symbols: Bool = true) -> String {
        make(Options(length: length, symbols: symbols))
    }

    static func make(_ options: Options) -> String {
        let lower = Array(options.avoidAmbiguous ? "abcdefghijkmnopqrstuvwxyz" : "abcdefghijklmnopqrstuvwxyz")
        let upper = Array(options.avoidAmbiguous ? "ABCDEFGHJKLMNPQRSTUVWXYZ" : "ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let digits = Array(options.avoidAmbiguous ? "23456789" : "0123456789")
        let special = Array("!@#$%^&*-_=+?")

        var pools: [[Character]] = []
        if options.lowercase { pools.append(lower) }
        if options.uppercase { pools.append(upper) }
        if options.digits { pools.append(digits) }
        if options.symbols { pools.append(special) }
        if pools.isEmpty { pools = [lower] }
        let all = pools.flatMap { $0 }

        var rng = SystemRandomNumberGenerator()     // arc4random: cryptographically secure
        let length = min(max(options.length, pools.count, 4), 128)
        // One from every pool so the result always mixes the chosen character types.
        var chars: [Character] = pools.map { $0[Int.random(in: 0..<$0.count, using: &rng)] }
        while chars.count < length {
            chars.append(all[Int.random(in: 0..<all.count, using: &rng)])
        }
        chars.shuffle(using: &rng)
        return String(chars)
    }

    /// "Crane-Viper-Mocha7-Ruby-Sulk-Apron": about 10.3 bits per word.
    static func passphrase(words count: Int = 6,
                           separator: String = "-",
                           capitalize: Bool = true,
                           includeNumber: Bool = true) -> String {
        let list = PasswordWordlist.words
        guard !list.isEmpty else { return make() }
        var rng = SystemRandomNumberGenerator()
        let n = min(max(count, 3), 12)
        var words = (0..<n).map { _ in list[Int.random(in: 0..<list.count, using: &rng)] }
        if capitalize { words = words.map { $0.prefix(1).uppercased() + $0.dropFirst() } }
        if includeNumber {
            let i = Int.random(in: 0..<words.count, using: &rng)
            words[i] += String(Int.random(in: 0...9, using: &rng))
        }
        return words.joined(separator: separator)
    }

    /// Entropy of a generated passphrase, for the UI.
    static func passphraseBits(words: Int, includeNumber: Bool) -> Double {
        Double(min(max(words, 3), 12)) * log2(Double(max(PasswordWordlist.words.count, 2)))
            + (includeNumber ? log2(10) + log2(Double(max(words, 1))) : 0)
    }
}

// MARK: - Strength

struct PasswordStrength {
    enum Level: Int, Comparable, CaseIterable {
        case veryWeak, weak, fair, strong, veryStrong
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    let bits: Double
    let level: Level
    /// On the built-in list of most-leaked passwords, or a small variation of one.
    let isCommon: Bool
    let warnings: [String]

    var label: String {
        switch level {
        case .veryWeak:   return "Very weak"
        case .weak:       return "Weak"
        case .fair:       return "Fair"
        case .strong:     return "Strong"
        case .veryStrong: return "Very strong"
        }
    }

    var color: Color {
        switch level {
        case .veryWeak:   return .red
        case .weak:       return .orange
        case .fair:       return .yellow
        case .strong:     return .green
        case .veryStrong: return .mint
        }
    }

    var fraction: Double {
        switch level {
        case .veryWeak:   return 0.12
        case .weak:       return 0.3
        case .fair:       return 0.55
        case .strong:     return 0.8
        case .veryStrong: return 1
        }
    }

    /// Rough time for an offline attacker trying 10 billion guesses a second.
    var crackTime: String {
        let seconds = pow(2, bits) / 2 / 1e10
        switch seconds {
        case ..<1:          return "instantly"
        case ..<60:         return "in seconds"
        case ..<3_600:      return "in minutes"
        case ..<86_400:     return "in hours"
        case ..<2_592_000:  return "in days"
        case ..<31_536_000: return "in months"
        case ..<3.1536e9:   return "in years"
        default:            return "in centuries"
        }
    }

    static func evaluate(_ password: String, userInputs: [String] = []) -> PasswordStrength {
        let chars = Array(password)
        guard !chars.isEmpty else {
            return PasswordStrength(bits: 0, level: .veryWeak, isCommon: false, warnings: [])
        }
        var warnings: [String] = []
        let lower = password.lowercased()

        // Size of the character pool the password draws from.
        var pool = 0
        if password.rangeOfCharacter(from: .lowercaseLetters) != nil { pool += 26 }
        if password.rangeOfCharacter(from: .uppercaseLetters) != nil { pool += 26 }
        if password.rangeOfCharacter(from: .decimalDigits) != nil { pool += 10 }
        if password.rangeOfCharacter(from: symbolSet) != nil { pool += 33 }
        if password.unicodeScalars.contains(where: { !$0.isASCII }) { pool += 100 }
        let perChar = log2(Double(max(pool, 10)))

        // Effective length: repeats and simple sequences ("aaa", "abc", "123") add little.
        var effective = 0.0
        var previous: Character?
        for c in chars {
            defer { previous = c }
            guard let p = previous else { effective += 1; continue }
            if c == p {
                effective += 0.2
            } else if let a = p.lowercased().first?.asciiValue, let b = c.lowercased().first?.asciiValue,
                      abs(Int(a) - Int(b)) == 1,
                      (p.isLetter && c.isLetter) || (p.isNumber && c.isNumber) {
                effective += 0.35
            } else {
                effective += 1
            }
        }
        if chars.count >= 4, Set(chars).count <= max(2, chars.count / 4) {
            effective = min(effective, Double(Set(chars).count) * 1.5)
            warnings.append("Uses only a few different characters")
        }

        // Keyboard walks ("qwerty", "asdf").
        if let walk = longestKeyboardWalk(lower), walk >= 4 {
            effective -= Double(walk - 1) * 0.7
            warnings.append("Contains a keyboard pattern")
        }

        // Years are easy to guess.
        if lower.range(of: #"(19[5-9]\d|20[0-4]\d)"#, options: .regularExpression) != nil {
            effective -= 2.5
            warnings.append("Contains a year")
        }

        // The site name or your username.
        var personal = false
        for token in userInputs.flatMap(personalTokens) where lower.contains(token) {
            effective -= Double(token.count) * 0.8
            personal = true
        }
        if personal { warnings.append("Contains your username or the site's name") }

        var bits = max(0, effective) * perChar

        // Offline "breach-style" check against the most-leaked passwords.
        let trimmedEnd = String(lower.reversed().drop(while: { $0.isNumber || symbolCharacters.contains($0) }).reversed())
        let suffixLength = lower.count - trimmedEnd.count
        let core = deleet(trimmedEnd)
        var isCommon = false
        if CommonPasswords.list.contains(lower) {
            isCommon = true
            bits = min(bits, 8)
            warnings.insert("One of the most common passwords", at: 0)
        } else if core.count >= 4, CommonPasswords.list.contains(core) || CommonPasswords.list.contains(deleet(lower)) {
            isCommon = true
            bits = min(bits, 18 + Double(suffixLength) * 3.3)
            warnings.insert("A common password with small changes", at: 0)
        }

        if chars.count < 8 { warnings.append("Shorter than 8 characters") }

        let level: Level
        switch bits {
        case ..<28: level = .veryWeak
        case ..<40: level = .weak
        case ..<60: level = .fair
        case ..<80: level = .strong
        default:    level = .veryStrong
        }
        return PasswordStrength(bits: bits, level: isCommon ? min(level, .weak) : level,
                                isCommon: isCommon, warnings: warnings)
    }

    private static let symbolCharacters = Set(" !\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")
    private static let symbolSet = CharacterSet(charactersIn: " !\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")

    private static let keyboardRows = ["qwertyuiop", "asdfghjkl", "zxcvbnm", "qazwsxedc", "1qaz2wsx3edc"]

    private static func longestKeyboardWalk(_ text: String) -> Int? {
        var best = 0
        for row in keyboardRows {
            for candidate in [row, String(row.reversed())] {
                let rowChars = Array(candidate)
                var length = rowChars.count
                while length >= 4 && length > best {
                    var found = false
                    for start in 0...(rowChars.count - length) where text.contains(String(rowChars[start..<(start + length)])) {
                        found = true
                        break
                    }
                    if found { best = length; break }
                    length -= 1
                }
            }
        }
        return best > 0 ? best : nil
    }

    /// "alice.smith@gmail.com" -> ["alice", "smith", "gmail"]
    private static func personalTokens(_ input: String) -> [String] {
        let host = PasswordAutofill.normalizedHost(input).map { PasswordAutofill.siteKey($0) } ?? ""
        let brand = host.split(separator: ".").first.map(String.init) ?? ""
        let words = input.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        let ignore: Set<String> = ["https", "http", "www", "com", "net", "org", "mail", "login"]
        return Array(Set((words + [brand]).filter { $0.count >= 4 && !ignore.contains($0) }))
    }

    private static func deleet(_ s: String) -> String {
        let map: [Character: Character] = ["@": "a", "4": "a", "3": "e", "1": "i", "!": "i", "0": "o",
                                           "$": "s", "5": "s", "7": "t", "+": "t", "8": "b", "9": "g"]
        return String(s.map { map[$0] ?? $0 })
    }
}

/// The most-leaked passwords from public breach compilations, lowercased. The health check
/// compares against this list on the device; nothing is looked up online.
enum CommonPasswords {
    static let list: Set<String> = [
        "123456", "password", "123456789", "12345678", "12345", "qwerty", "1234567", "111111",
        "1234567890", "123123", "abc123", "1234", "password1", "iloveyou", "1q2w3e4r", "000000",
        "qwerty123", "zaq12wsx", "dragon", "sunshine", "princess", "letmein", "654321", "monkey",
        "27653", "1qaz2wsx", "123321", "qwertyuiop", "superman", "asdfghjkl", "trustno1", "jordan23",
        "welcome", "696969", "football", "baseball", "master", "michael", "shadow", "ashley", "bailey",
        "passw0rd", "123qwe", "killer", "access", "hello", "charlie", "donald", "login", "admin",
        "solo", "starwars", "whatever", "freedom", "flower", "hottie", "loveme", "zxcvbnm", "hunter2",
        "hunter", "batman", "mustang", "121212", "jennifer", "jordan", "pokemon", "secret", "summer",
        "winter", "spring", "autumn", "liverpool", "chelsea", "arsenal", "manchester", "barcelona",
        "realmadrid", "computer", "internet", "google", "samsung", "apple", "iphone", "android",
        "cheese", "pepper", "ginger", "cookie", "chocolate", "banana", "orange", "purple", "yellow",
        "silver", "golden", "diamond", "love", "lovely", "angel", "angels", "baby", "babygirl",
        "jesus", "blessed", "matrix", "hacker", "ninja", "cowboy", "tigger", "thomas", "robert",
        "daniel", "andrew", "joshua", "jessica", "michelle", "nicole", "matthew", "anthony", "buster",
        "harley", "ranger", "soccer", "hockey", "tennis", "maggie", "jasmine", "family", "friends",
        "forever", "qazwsx", "asdf", "asdfgh", "asdf1234", "zxcv", "1111", "2222", "0000", "7777777",
        "888888", "999999", "112233", "123654", "147258", "159753", "987654321", "a123456",
        "aa123456", "abcd1234", "qwer1234", "changeme", "default", "guest", "root", "toor", "test",
        "test123", "testing", "temp", "temp123", "pass", "pass123", "mypass", "mypassword",
        "password123", "password12", "password!", "admin123", "administrator", "666666", "555555",
        "222222", "333333", "444444", "777777", "11111111", "00000000", "12341234", "1q2w3e",
        "1qaz2wsx3edc", "qweasd", "qweasdzxc", "zaq1zaq1", "a1b2c3", "abcdef", "abcabc", "aaaaaa",
        "letmein1", "welcome1", "welcome123", "iloveyou1", "monkey1", "dragon1", "sunshine1",
        "princess1", "football1", "shadow1", "master1", "superman1", "batman1", "naruto", "onepiece",
        "yankees", "cowboys", "eagles", "steelers", "lakers", "ferrari", "porsche", "mercedes",
        "qwerty1", "qwertz", "azerty", "1q2w3e4r5t", "q1w2e3r4", "123abc", "abc12345", "zxcvbn",
        "princesa", "contraseña", "senha", "motdepasse", "passwort", "parola", "haslo", "salasana",
        "lol123", "bismillah", "allah", "mohammed", "123456a", "a12345", "q123456", "11223344",
        "102030", "112233445566", "999999999", "88888888", "1122334455", "qwe123", "asd123",
        "zxc123", "computer1", "internet1", "secret1", "freedom1", "love123", "iloveu", "sweety",
        "sweetheart", "superstar", "rockstar", "starwars1", "pokemon1", "minecraft", "fortnite",
        "roblox", "gaming", "gamer", "player", "letmein123", "trustme", "nothing", "unknown"
    ]
}

// MARK: - Health audit

enum PasswordIssue: String, CaseIterable, Identifiable {
    case compromised, weak, reused, duplicate, insecureSite, old, lowBackupCodes, noTwoFactor

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compromised:    return "Easy to Guess"
        case .weak:           return "Weak"
        case .reused:         return "Reused"
        case .duplicate:      return "Duplicate Logins"
        case .insecureSite:   return "Not Using HTTPS"
        case .old:            return "Older Than a Year"
        case .lowBackupCodes: return "Few Backup Codes Left"
        case .noTwoFactor:    return "No 2FA Saved"
        }
    }

    var detail: String {
        switch self {
        case .compromised:    return "On the on-device list of the most-leaked passwords, or a small variation of one. Change these first."
        case .weak:           return "Short or predictable. A generated password takes seconds to set."
        case .reused:         return "The same password on more than one site. One leak unlocks all of them."
        case .duplicate:      return "More than one saved login for the same site and username. Keep one."
        case .insecureSite:   return "The saved website starts with http://. The browser never fills these."
        case .old:            return "Not changed for over a year."
        case .lowBackupCodes: return "Two or fewer unused 2FA backup codes. Generate new ones on the site."
        case .noTwoFactor:    return "An important account with no authenticator or backup codes saved."
        }
    }

    var symbol: String {
        switch self {
        case .compromised:    return "exclamationmark.octagon.fill"
        case .weak:           return "exclamationmark.triangle.fill"
        case .reused:         return "arrow.triangle.2.circlepath"
        case .duplicate:      return "square.on.square"
        case .insecureSite:   return "lock.open.fill"
        case .old:            return "clock.arrow.circlepath"
        case .lowBackupCodes: return "list.number"
        case .noTwoFactor:    return "person.badge.key.fill"
        }
    }

    var color: Color {
        switch self {
        case .compromised:    return .red
        case .weak:           return .orange
        case .reused:         return .yellow
        case .duplicate:      return Color(red: 0.62, green: 0.50, blue: 1.0)
        case .insecureSite:   return .orange
        case .old:            return Color(red: 0.55, green: 0.66, blue: 0.80)
        case .lowBackupCodes: return .yellow
        case .noTwoFactor:    return Color(red: 0.36, green: 0.62, blue: 1.0)
        }
    }

    /// How much one entry with this issue lowers the score.
    var weight: Double {
        switch self {
        case .compromised:    return 1.0
        case .weak:           return 0.6
        case .reused:         return 0.6
        case .duplicate:      return 0.15
        case .insecureSite:   return 0.3
        case .old:            return 0.15
        case .lowBackupCodes: return 0.1
        case .noTwoFactor:    return 0.05
        }
    }
}

struct PMGroup: Identifiable, Hashable {
    let id: String
    let ids: [UUID]
}

struct PasswordHealthReport {
    var total = 0
    var score = 100
    var order: [UUID] = []
    var issues: [UUID: Set<PasswordIssue>] = [:]
    var reusedGroups: [PMGroup] = []
    var duplicateGroups: [PMGroup] = []

    static let empty = PasswordHealthReport()

    func ids(for issue: PasswordIssue) -> [UUID] {
        order.filter { issues[$0]?.contains(issue) == true }
    }

    func count(_ issue: PasswordIssue) -> Int {
        issues.values.filter { $0.contains(issue) }.count
    }

    /// Worst first.
    func issues(for id: UUID) -> [PasswordIssue] {
        (issues[id] ?? []).sorted { $0.weight > $1.weight }
    }

    var grade: String {
        switch score {
        case 90...: return "Excellent"
        case 75..<90: return "Good"
        case 50..<75: return "Fair"
        default: return "At Risk"
        }
    }

    var gradeColor: Color {
        switch score {
        case 90...: return .mint
        case 75..<90: return .green
        case 50..<75: return .yellow
        default: return .red
        }
    }

    var summaryLine: String {
        let parts: [String] = [
            (count(.compromised) + count(.weak), "weak"),
            (count(.reused), "reused"),
            (duplicateGroups.count, duplicateGroups.count == 1 ? "duplicate" : "duplicates")
        ].compactMap { $0.0 > 0 ? "\($0.0) \($0.1)" : nil }
        return parts.isEmpty ? "No serious issues found" : parts.joined(separator: " · ")
    }

    static func analyze(_ entries: [PasswordEntry], now: Date = Date()) -> PasswordHealthReport {
        var report = PasswordHealthReport()
        report.total = entries.count
        report.order = entries.map(\.id)
        guard !entries.isEmpty else { return report }

        func flag(_ id: UUID, _ issue: PasswordIssue) { report.issues[id, default: []].insert(issue) }

        var byPassword: [String: [UUID]] = [:]
        var byAccount: [String: [UUID]] = [:]
        let important: Set<PasswordCategory> = [.email, .finance, .crypto, .social, .developer, .work]

        for e in entries where !e.password.isEmpty {
            let strength = PasswordStrength.evaluate(e.password, userInputs: [e.username, e.title, e.website])
            if strength.isCommon {
                flag(e.id, .compromised)
            } else if strength.level <= .weak {
                flag(e.id, .weak)
            }

            // Group by a hash so the map never holds the passwords themselves.
            let digest = SHA256.hash(data: Data(e.password.utf8)).map { String(format: "%02x", $0) }.joined()
            byPassword[digest, default: []].append(e.id)

            if let host = PasswordAutofill.normalizedHost(e.website) {
                byAccount["\(host)|\(e.username.lowercased())", default: []].append(e.id)
                if e.website.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://") {
                    flag(e.id, .insecureSite)
                }
            }

            if now.timeIntervalSince(e.passwordChangedAt ?? e.createdAt) > 365 * 86_400 { flag(e.id, .old) }

            if !e.recoveryCodes.isEmpty && e.recoveryCodes.filter({ !$0.isUsed }).count <= 2 {
                flag(e.id, .lowBackupCodes)
            }
            if e.totp == nil, e.recoveryCodes.isEmpty, important.contains(SmartCategorizer.category(for: e)) {
                flag(e.id, .noTwoFactor)
            }
        }

        for (key, ids) in byPassword where ids.count > 1 {
            report.reusedGroups.append(PMGroup(id: "pw-" + String(key.prefix(16)), ids: ids))
            ids.forEach { flag($0, .reused) }
        }
        for (key, ids) in byAccount where ids.count > 1 {
            report.duplicateGroups.append(PMGroup(id: "acct-" + key, ids: ids))
            ids.forEach { flag($0, .duplicate) }
        }
        report.reusedGroups.sort { $0.ids.count > $1.ids.count }
        report.duplicateGroups.sort { $0.ids.count > $1.ids.count }

        let penalty = report.issues.values.reduce(0.0) { sum, set in
            sum + min(1, set.reduce(0.0) { $0 + $1.weight })
        }
        report.score = max(0, min(100, Int((100 * (1 - penalty / Double(entries.count))).rounded())))
        return report
    }
}

// MARK: - Backup codes and history

/// A 2FA recovery / backup code that can be marked as used.
struct RecoveryCode: Identifiable, Codable, Hashable {
    var id = UUID()
    var code: String
    var usedAt: Date? = nil
    var addedAt = Date()

    var isUsed: Bool { usedAt != nil }

    mutating func toggleUsed() { usedAt = isUsed ? nil : Date() }

    /// Splits pasted text into codes: one per line, or separated by commas, semicolons,
    /// tabs or wide gaps. Numbering such as "1." or "2)" is removed.
    static func parse(_ text: String) -> [String] {
        let spaced = text.replacingOccurrences(of: #"\t| {2,}"#, with: "\n", options: .regularExpression)
        var seen = Set<String>()
        var out: [String] = []
        for raw in spaced.components(separatedBy: CharacterSet(charactersIn: "\n\r,;")) {
            var s = raw.trimmingCharacters(in: .whitespaces)
            if let r = s.range(of: #"^\d{1,2}[.)]\s+"#, options: .regularExpression) { s.removeSubrange(r) }
            s = s.trimmingCharacters(in: .whitespaces)
            guard (4...64).contains(s.count), seen.insert(s.lowercased()).inserted else { continue }
            out.append(s)
        }
        return out
    }
}

/// An earlier password of a login, kept when you change it.
struct PasswordHistoryItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var password: String
    var replacedAt = Date()
}

// MARK: - TOTP (RFC 6238)

struct TOTPConfig: Codable, Hashable {
    enum Algorithm: String, Codable, CaseIterable {
        case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512"
    }

    /// Base32, upper case, no spaces.
    var secret: String
    var algorithm: Algorithm = .sha1
    var digits: Int = 6
    var period: Int = 30
    var issuer: String = ""
    var account: String = ""

    var isValid: Bool {
        (6...8).contains(digits) && (10...300).contains(period) && !(Base32.decode(secret) ?? Data()).isEmpty
    }

    func code(at date: Date = Date()) -> String? {
        guard isValid, let keyData = Base32.decode(secret) else { return nil }
        let counter = UInt64(max(0, date.timeIntervalSince1970) / Double(period))
        var bigEndian = counter.bigEndian
        let message = withUnsafeBytes(of: &bigEndian) { Data($0) }
        let key = SymmetricKey(data: keyData)

        let mac: [UInt8]
        switch algorithm {
        case .sha1:
            mac = HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key).withUnsafeBytes { Array($0) }
        case .sha256:
            mac = HMAC<SHA256>.authenticationCode(for: message, using: key).withUnsafeBytes { Array($0) }
        case .sha512:
            mac = HMAC<SHA512>.authenticationCode(for: message, using: key).withUnsafeBytes { Array($0) }
        }
        guard let last = mac.last else { return nil }
        let offset = Int(last & 0x0f)
        guard offset + 3 < mac.count else { return nil }
        let binary = (UInt32(mac[offset] & 0x7f) << 24)
            | (UInt32(mac[offset + 1]) << 16)
            | (UInt32(mac[offset + 2]) << 8)
            | UInt32(mac[offset + 3])
        var modulus: UInt32 = 1
        for _ in 0..<digits { modulus *= 10 }
        let value = String(binary % modulus)
        return String(repeating: "0", count: max(0, digits - value.count)) + value
    }

    func secondsRemaining(at date: Date = Date()) -> Int {
        let p = max(period, 1)
        return p - Int(date.timeIntervalSince1970) % p
    }

    /// otpauth:// link, for CSV export and other authenticator apps.
    var uri: String {
        var c = URLComponents()
        c.scheme = "otpauth"
        c.host = "totp"
        let label = issuer.isEmpty ? account : (account.isEmpty ? issuer : "\(issuer):\(account)")
        c.path = "/" + label
        var items = [URLQueryItem(name: "secret", value: secret)]
        if !issuer.isEmpty { items.append(URLQueryItem(name: "issuer", value: issuer)) }
        if algorithm != .sha1 { items.append(URLQueryItem(name: "algorithm", value: algorithm.rawValue)) }
        if digits != 6 { items.append(URLQueryItem(name: "digits", value: String(digits))) }
        if period != 30 { items.append(URLQueryItem(name: "period", value: String(period))) }
        c.queryItems = items
        return c.string ?? ""
    }
}

extension TOTPConfig {
    /// Accepts an otpauth://totp/... link or a bare Base32 secret.
    init?(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("otpauth://") {
            self.init(uri: trimmed)
        } else {
            let secret = Base32.normalize(trimmed)
            guard secret.count >= 8 else { return nil }
            self.init(secret: secret)
            guard isValid else { return nil }
        }
    }

    init?(uri raw: String) {
        guard let comps = URLComponents(string: raw),
              comps.scheme?.lowercased() == "otpauth",
              comps.host?.lowercased() == "totp" else { return nil }
        var query: [String: String] = [:]
        for item in comps.queryItems ?? [] where query[item.name.lowercased()] == nil {
            query[item.name.lowercased()] = item.value ?? ""
        }
        guard let secret = query["secret"] else { return nil }

        var label = comps.path
        if label.hasPrefix("/") { label.removeFirst() }
        var issuer = query["issuer"] ?? ""
        var account = label
        if let colon = label.firstIndex(of: ":") {
            let prefix = String(label[..<colon]).trimmingCharacters(in: .whitespaces)
            account = String(label[label.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if issuer.isEmpty { issuer = prefix }
        }
        self.init(secret: Base32.normalize(secret),
                  algorithm: Algorithm(rawValue: (query["algorithm"] ?? "SHA1").uppercased()) ?? .sha1,
                  digits: Int(query["digits"] ?? "") ?? 6,
                  period: Int(query["period"] ?? "") ?? 30,
                  issuer: issuer,
                  account: account)
        guard isValid else { return nil }
    }
}

enum Base32 {
    private static let alphabet: [Character: UInt32] = {
        var map: [Character: UInt32] = [:]
        for (i, c) in "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".enumerated() { map[c] = UInt32(i) }
        return map
    }()

    static func normalize(_ s: String) -> String {
        s.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "=" }
    }

    static func decode(_ s: String) -> Data? {
        var buffer: UInt32 = 0
        var bits = 0
        var out = Data()
        for ch in normalize(s) {
            guard let value = alphabet[ch] else { return nil }
            buffer = ((buffer << 5) | value) & 0xFFFF
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((buffer >> UInt32(bits)) & 0xFF))
            }
        }
        return out
    }
}

/// Reads QR codes from a picture (a screenshot of a 2FA setup page). No camera permission needed.
enum PMQRCodeReader {
    static func strings(in image: UIImage) -> [String] {
        guard let ci = CIImage(image: image),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return [] }
        return detector.features(in: ci).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }
}

// MARK: - Clipboard

enum SecureClipboard {
    /// From Settings (30 seconds unless changed).
    static var seconds: TimeInterval { PasswordSettings.currentClipboardSeconds }

    static func copy(_ text: String) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: text,
              // Tells clipboard managers and history tools not to keep this item.
              "org.nspasteboard.ConcealedType": Data()]],
            options: [.localOnly: true,
                      .expirationDate: Date().addingTimeInterval(seconds)]
        )
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

// MARK: - Screen capture

/// True while the screen is recorded, mirrored or shared. Revealed passwords hide themselves then.
@MainActor
final class PMScreenCapture: ObservableObject {
    static let shared = PMScreenCapture()

    @Published private(set) var isCaptured = false
    private var observer: NSObjectProtocol?

    private init() {
        refresh()
        observer = NotificationCenter.default.addObserver(forName: UIScreen.capturedDidChangeNotification,
                                                          object: nil, queue: .main) { _ in
            Task { @MainActor in PMScreenCapture.shared.refresh() }
        }
    }

    func refresh() {
        isCaptured = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .contains { $0.traitCollection.sceneCaptureState == .active }
    }
}
