//
//  IntelligenceModels.swift
//  Live Intelligence — shared value types (modes, categories, sources, provenance).
//
//  Everything here is Codable + Equatable so it can be stored on GeminiChatModel.Message
//  (saved chats) and in IntelligenceCache. All new fields on stored types are optional,
//  so chats saved before this upgrade still decode.
//

import Foundation

// MARK: - Modes

/// The three user-selectable intelligence modes.
enum IntelligenceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// FreshnessDetector decides whether live retrieval is needed.
    case auto
    /// Always retrieve current sources first.
    case live
    /// Never retrieve; answer from model knowledge and say when it may be outdated.
    case knowledge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto:      return "Auto Intelligence"
        case .live:      return "Live Search"
        case .knowledge: return "Knowledge Only"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto:      return "Auto"
        case .live:      return "Live"
        case .knowledge: return "Knowledge"
        }
    }

    var symbol: String {
        switch self {
        case .auto:      return "sparkle.magnifyingglass"
        case .live:      return "globe"
        case .knowledge: return "brain"
        }
    }

    var explanation: String {
        switch self {
        case .auto:      return "Searches only when the question needs current information."
        case .live:      return "Checks current sources before every answer."
        case .knowledge: return "Never searches. Answers may be outdated."
        }
    }
}

// MARK: - Information categories (drive cache lifetimes and retrieval routing)

enum InformationCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case breakingNews
    case prices
    case softwareVersions
    case technicalDocs
    case websiteInfo
    case statistics
    case generalReference
    case conversational
    case weather
    case localTime

    var id: String { rawValue }

    var title: String {
        switch self {
        case .breakingNews:     return "Breaking news"
        case .prices:           return "Product prices"
        case .softwareVersions: return "Software versions"
        case .technicalDocs:    return "Technical documentation"
        case .websiteInfo:      return "Website information"
        case .statistics:       return "Statistics"
        case .generalReference: return "General reference"
        case .conversational:   return "Conversation"
        case .weather:          return "Weather"
        case .localTime:        return "Local time"
        }
    }

    /// How old a publication may be before it is flagged as possibly outdated for this kind of question.
    var staleAfter: TimeInterval? {
        switch self {
        case .breakingNews:     return 3 * 86_400
        case .prices:           return 30 * 86_400
        case .softwareVersions: return 365 * 86_400
        case .technicalDocs:    return 2 * 365 * 86_400
        case .statistics:       return 2 * 365 * 86_400
        case .weather:          return 6 * 3600
        case .websiteInfo, .generalReference, .conversational, .localTime: return nil
        }
    }
}

struct FreshnessAssessment: Codable, Equatable, Sendable {
    var needsLiveData: Bool
    var category: InformationCategory
    /// 0...1, how sure the detector is.
    var confidence: Double
    /// Human-readable reasons ("mentions “latest”", "contains a URL") for debugging and the sources sheet.
    var reasons: [String]
    /// http(s) URLs the user typed, fetched directly.
    var urls: [URL]
    /// Keywords for keyless sources (stop words removed).
    var keywords: [String]
}

// MARK: - Sources

enum SourceOrigin: String, Codable, Sendable {
    case googleSearchGrounding
    case websiteFetch
    case officialDocumentation
    case rssFeed
    case githubReleases
    case wikipedia
    case hackerNews
    case currencyAPI
    case webSearch
    case browserPage
    case weatherAPI
    case deviceClock

    var label: String {
        switch self {
        case .googleSearchGrounding: return "Google Search"
        case .websiteFetch:          return "Website"
        case .officialDocumentation: return "Official docs"
        case .rssFeed:               return "RSS feed"
        case .githubReleases:        return "GitHub releases"
        case .wikipedia:             return "Wikipedia"
        case .hackerNews:            return "Hacker News"
        case .currencyAPI:           return "Exchange-rate API"
        case .webSearch:             return "Web search result"
        case .browserPage:           return "Read in browser"
        case .weatherAPI:            return "Open-Meteo weather API"
        case .deviceClock:           return "Device clock + time-zone database"
        }
    }
}

/// How much the publisher itself can be trusted for this question.
enum SourceAuthority: String, Codable, Comparable, Sendable {
    case unknown, community, reputable, primary, official

    private var rank: Int {
        switch self {
        case .unknown: return 0
        case .community: return 1
        case .reputable: return 2
        case .primary: return 3
        case .official: return 4
        }
    }
    static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }

    var label: String {
        switch self {
        case .official:  return "Official"
        case .primary:   return "Primary source"
        case .reputable: return "Established publisher"
        case .community: return "Community"
        case .unknown:   return "Unknown publisher"
        }
    }
}

enum VerificationStatus: String, Codable, Sendable {
    /// An official/primary source states it directly, or two independent domains agree.
    case verified
    /// Only one independent source supports it.
    case singleSource
    /// Sources disagree.
    case conflicting
    /// No usable content, or the page looked manipulated.
    case unverified

    var label: String {
        switch self {
        case .verified:     return "Verified"
        case .singleSource: return "Single source"
        case .conflicting:  return "Conflicting"
        case .unverified:   return "Unverified"
        }
    }
}

enum SourceFlag: String, Codable, Sendable {
    case missingPublicationDate
    case possiblyOutdated
    case suspectedPromptInjection
    case contentTruncated
    case redirectUnresolved
    case blockedByRobots
    case fetchFailed
    /// The site showed a CAPTCHA / bot check. Grim does not try to get past it.
    case humanCheckRequired
    /// The page needs a login; not read.
    case loginRequired
    /// Only the search-result snippet was available (the page itself wasn't read).
    case snippetOnly
}

struct RetrievedSource: Codable, Equatable, Identifiable, Sendable {
    /// "S1", "S2"… unique within one answer. The model cites these.
    var id: String
    /// The URL Google or the source returned (may be a Google redirect).
    var url: URL
    /// The publisher URL after resolving a redirect, when known.
    var resolvedURL: URL?
    var title: String
    var domain: String
    /// Publication date as stated by the publisher. Nil when unknown — never filled with retrieval time.
    var publishedAt: Date?
    /// "Last updated" date stated by the publisher, kept separate from publication.
    var updatedAt: Date?
    /// When Grim retrieved it.
    var retrievedAt: Date
    /// Sanitized, length-limited extracted text. Untrusted.
    var excerpt: String
    var origin: SourceOrigin
    var authority: SourceAuthority = .unknown
    var verification: VerificationStatus = .unverified
    /// 0...1 when the retrieval layer could estimate it.
    var relevance: Double?
    var flags: [SourceFlag] = []
    /// Set after the answer is generated: did the model cite this source?
    var cited: Bool? = nil

    /// The link to show and open.
    var displayURL: URL { resolvedURL ?? url }

    func has(_ flag: SourceFlag) -> Bool { flags.contains(flag) }
    mutating func flag(_ flag: SourceFlag) { if !flags.contains(flag) { flags.append(flag) } }
}

/// A span of the grounded summary and the sources Google says support it.
struct ClaimSupport: Codable, Equatable, Sendable {
    var text: String
    var sourceIDs: [String]
    var confidence: Double?
}

// MARK: - Verification result

enum OverallVerification: String, Codable, Sendable {
    case verified, partiallyVerified, conflicting, unverified, noSources

    var label: String {
        switch self {
        case .verified:          return "Verified"
        case .partiallyVerified: return "Partly verified"
        case .conflicting:       return "Sources disagree"
        case .unverified:        return "Unable to verify"
        case .noSources:         return "No reliable sources"
        }
    }
}

// MARK: - Provenance (stored on each answer)

/// What actually happened for one answer. The UI reads this; nothing here is guessed.
struct AIProvenance: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Fresh retrieval this turn, and at least one usable source.
        case liveSources
        /// Sources from a cache entry that has not expired.
        case cachedSources
        /// Only an expired cache entry was available; shown with a warning.
        case staleCache
        /// Retrieval ran but found nothing reliable.
        case noReliableResults
        /// Retrieval was needed but could not run (no key, quota, network…).
        case searchUnavailable
        /// No retrieval needed / not requested.
        case knowledgeOnly
        /// Knowledge Only mode on a question that needs current data.
        case knowledgeMayBeOutdated
    }

    var kind: Kind
    var mode: IntelligenceMode
    var category: InformationCategory
    var providerName: String
    /// e.g. "Google Search grounding · gemini-2.5-flash-lite" or "Free sources: Wikipedia, GitHub". Nil when nothing ran.
    var retrievalMethod: String?
    var searchQueries: [String] = []
    var sources: [RetrievedSource] = []
    var conflicts: [String] = []
    var notes: [String] = []
    var overall: OverallVerification = .noSources
    var retrievedAt: Date?
    var cacheExpiresAt: Date?
    /// Google Search Suggestions HTML (searchEntryPoint.renderedContent). Google's terms require showing it.
    var searchSuggestionsHTML: String?
    /// Citations the model used that matched no source (removed from the text).
    var unknownCitations: [String] = []

    var usedLiveSources: Bool { ([.liveSources, .cachedSources, .staleCache] as [Kind]).contains(kind) && !sources.isEmpty }
}
