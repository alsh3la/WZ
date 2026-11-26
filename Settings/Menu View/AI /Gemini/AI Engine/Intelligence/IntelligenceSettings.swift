//
//  IntelligenceSettings.swift
//  Live Intelligence — user preferences (UserDefaults) and the Sendable snapshot the engine uses.
//
//  Free plan by default:
//  • grounding runs on gemini-2.5-flash-lite (Google Search grounding is free there, ≤500 RPD
//    shared with 2.5 Flash; it is NOT free on Gemini 3+ models — pricing page, 2026-11-26)
//  • a daily budget of 450 grounded requests keeps a margin under that limit
//  • paid providers (OpenAI, Claude) stay off until the user turns free-plan mode off
//

import Foundation
import SwiftUI

/// Everything the engine needs, copied off the main actor.
struct IntelligenceConfig: Sendable {
    var groundingEnabled = true
    var groundingModel = IntelligenceSettings.defaultGroundingModel
    var dailySearchBudget = 450
    var freePlanOnly = true
    var useFreeSources = true
    /// Fetch the top publisher pages to read publication dates and cross-check content.
    var readSourcePages = true
    var maxSources = 6
    var maxPagesToRead = 3
    var cachePolicy = CachePolicy()
    var rssFeeds: [RSSFeedService.Feed] = RSSFeedService.defaultFeeds
    var wikipediaLanguage = "en"
    /// Hybrid brain: search the web with Grim's own browser engine (DuckDuckGo by default).
    var useWebSearch = true
    var searchEngine: WebSearchEngine = .duckDuckGo
    var browsingVisibility: BrowsingVisibility = .background
    /// How many search results are opened and read in full.
    var pagesToRead = 4
    /// Used for weather / time questions that don't name a place, e.g. "Manama, Bahrain".
    var defaultLocation = ""
}

@MainActor
final class IntelligenceSettings: ObservableObject {
    static let shared = IntelligenceSettings()

    /// Free-tier grounding models, in order of preference (verified on the pricing page 2026-11-26).
    static let freeGroundingModels = ["gemini-2.5-flash-lite", "gemini-2.5-flash"]
    nonisolated static let defaultGroundingModel = "gemini-2.5-flash-lite"

    @Published var mode: IntelligenceMode { didSet { d.set(mode.rawValue, forKey: K.mode) } }
    @Published var groundingEnabled: Bool { didSet { d.set(groundingEnabled, forKey: K.grounding) } }
    @Published var groundingModel: String { didSet { d.set(groundingModel, forKey: K.groundingModel) } }
    @Published var dailySearchBudget: Int { didSet { d.set(dailySearchBudget, forKey: K.budget) } }
    @Published var freePlanOnly: Bool { didSet { d.set(freePlanOnly, forKey: K.freePlan) } }
    @Published var useFreeSources: Bool { didSet { d.set(useFreeSources, forKey: K.freeSources) } }
    @Published var readSourcePages: Bool { didSet { d.set(readSourcePages, forKey: K.readPages) } }
    @Published var cachePolicy: CachePolicy { didSet { saveCodable(cachePolicy, K.cache) } }
    @Published var rssFeeds: [RSSFeedService.Feed] { didSet { saveCodable(rssFeeds, K.feeds) } }
    @Published var useWebSearch: Bool { didSet { d.set(useWebSearch, forKey: K.webSearch) } }
    @Published var searchEngine: WebSearchEngine { didSet { d.set(searchEngine.rawValue, forKey: K.engine) } }
    @Published var browsingVisibility: BrowsingVisibility { didSet { d.set(browsingVisibility.rawValue, forKey: K.visibility) } }
    @Published var pagesToRead: Int { didSet { d.set(pagesToRead, forKey: K.pagesToRead) } }
    @Published var defaultLocation: String { didSet { d.set(defaultLocation, forKey: K.defaultLocation) } }

    private let d = UserDefaults.standard
    private enum K {
        static let mode = "ai.intel.mode"
        static let grounding = "ai.intel.grounding"
        static let groundingModel = "ai.intel.groundingModel"
        static let budget = "ai.intel.dailyBudget"
        static let freePlan = "ai.intel.freePlanOnly"
        static let freeSources = "ai.intel.freeSources"
        static let readPages = "ai.intel.readPages"
        static let cache = "ai.intel.cachePolicy"
        static let feeds = "ai.intel.rssFeeds"
        static let webSearch = "ai.intel.webSearch"
        static let engine = "ai.intel.searchEngine"
        static let visibility = "ai.intel.browsingVisibility"
        static let pagesToRead = "ai.intel.pagesToRead"
        static let defaultLocation = "ai.intel.defaultLocation"   // also read by WeatherTool
    }

    private init() {
        mode = IntelligenceMode(rawValue: d.string(forKey: K.mode) ?? "") ?? .auto
        groundingEnabled = d.object(forKey: K.grounding) as? Bool ?? true
        groundingModel = d.string(forKey: K.groundingModel) ?? Self.defaultGroundingModel
        dailySearchBudget = d.object(forKey: K.budget) as? Int ?? 450
        freePlanOnly = d.object(forKey: K.freePlan) as? Bool ?? true
        useFreeSources = d.object(forKey: K.freeSources) as? Bool ?? true
        readSourcePages = d.object(forKey: K.readPages) as? Bool ?? true
        cachePolicy = Self.loadCodable(CachePolicy.self, K.cache) ?? CachePolicy()
        rssFeeds = Self.loadCodable([RSSFeedService.Feed].self, K.feeds) ?? RSSFeedService.defaultFeeds
        useWebSearch = d.object(forKey: K.webSearch) as? Bool ?? true
        searchEngine = WebSearchEngine(rawValue: d.string(forKey: K.engine) ?? "") ?? .duckDuckGo
        browsingVisibility = BrowsingVisibility(rawValue: d.string(forKey: K.visibility) ?? "") ?? .background
        pagesToRead = min(max(d.object(forKey: K.pagesToRead) as? Int ?? 4, 1), 8)
        defaultLocation = d.string(forKey: K.defaultLocation) ?? ""
    }

    /// True when the chosen grounding model is one Google lists as free for Search grounding.
    var groundingModelIsFree: Bool {
        Self.freeGroundingModels.contains(groundingModel.lowercased().replacingOccurrences(of: "models/", with: ""))
    }

    var config: IntelligenceConfig {
        var c = IntelligenceConfig()
        c.groundingEnabled = groundingEnabled
        // In free-plan mode a paid-only grounding model is never used.
        c.groundingModel = (freePlanOnly && !groundingModelIsFree) ? Self.defaultGroundingModel : groundingModel
        c.dailySearchBudget = freePlanOnly ? min(max(dailySearchBudget, 1), 500) : dailySearchBudget
        c.freePlanOnly = freePlanOnly
        c.useFreeSources = useFreeSources
        c.readSourcePages = readSourcePages
        c.cachePolicy = cachePolicy
        c.rssFeeds = rssFeeds.filter(\.enabled)
        c.useWebSearch = useWebSearch
        c.searchEngine = searchEngine
        c.browsingVisibility = browsingVisibility
        c.pagesToRead = min(max(pagesToRead, 1), 8)
        c.defaultLocation = defaultLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        return c
    }

    func resetCachePolicy() { cachePolicy = CachePolicy() }

    private func saveCodable<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { d.set(data, forKey: key) }
    }

    private static func loadCodable<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
