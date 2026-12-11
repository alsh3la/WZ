//
//  QuestionRouter.swift
//  Live Intelligence — decides HOW a question is answered (the "hybrid brain"):
//
//    1. Direct data tools first. Weather, local time and exchange rates come from structured,
//       free APIs, so the numbers are exact. When a tool answers fully, no web search runs.
//    2. Otherwise the browser agent searches the web (DuckDuckGo by default; Google / Bing in
//       visible mode), opens the top results and reads them.
//    3. Google Search grounding (free on 2.5 Flash-Lite) is a supplement: it runs only when the
//       browser found fewer than two readable pages, or when web search is turned off.
//    4. Free keyless APIs (GitHub releases, official docs, Wikipedia, RSS, Hacker News) complement
//       version and documentation questions, and are the last resort for everything else.
//
//  The router only plans. LiveIntelligenceEngine runs the plan and reports exactly what ran.
//

import Foundation

struct RoutePlan: Sendable, Equatable {
    enum Use: String, Sendable, Equatable {
        /// Not used.
        case off
        /// Always runs.
        case primary
        /// Runs only when the earlier steps didn't find enough.
        case supplement
    }

    /// Direct tools that matched the question, in the order they run.
    var directTools: [DirectToolMatch] = []
    /// A matched tool fully answers the question, so web search is skipped if the tool succeeds.
    var directAnswersFully = false
    var webSearch: Use = .off
    var grounding: Use = .off
    var freeSources: Use = .off
}

struct QuestionRouter: Sendable {

    /// Pages that count as "enough" before grounding / free sources are skipped.
    static let enoughReadablePages = 2

    func plan(assessment: FreshnessAssessment, config: IntelligenceConfig, directMatches: [DirectToolMatch]) -> RoutePlan {
        var plan = RoutePlan()
        plan.directTools = directMatches
        plan.directAnswersFully = directMatches.contains { $0.answersFully }

        plan.webSearch = config.useWebSearch ? .primary : .off

        if config.groundingEnabled {
            plan.grounding = plan.webSearch == .off ? .primary : .supplement
        }

        if config.useFreeSources {
            let officialDataHelps: [InformationCategory] = [.softwareVersions, .technicalDocs]
            plan.freeSources = officialDataHelps.contains(assessment.category) ? .primary : .supplement
        }
        return plan
    }

    /// Full pages actually read (not search snippets, not failed fetches, not suspicious).
    static func readablePages(in sources: [RetrievedSource]) -> Int {
        sources.filter { s in
            !s.has(.snippetOnly) && !s.has(.fetchFailed) && !s.has(.suspectedPromptInjection)
                && !s.excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
    }

    static func hasEnough(_ sources: [RetrievedSource]) -> Bool {
        readablePages(in: sources) >= enoughReadablePages
    }
}
