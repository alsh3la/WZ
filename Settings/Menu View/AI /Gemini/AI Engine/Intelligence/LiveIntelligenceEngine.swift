//
//  LiveIntelligenceEngine.swift
//  Live Intelligence — the shared pipeline used by the Gemini chat, Browser workflows and
//  Automation Lab:
//
//     question ─► FreshnessDetector ─► IntelligenceCache ─► QuestionRouter ─► SourceVerificationService
//                                                           │  website fetch (URLs in the question)
//                                                           │  direct data tools (weather, local time, currency)
//                                                           │  browser agent: DuckDuckGo / Google / Bing → read pages
//                                                           │  Google Search grounding (supplement; free: 2.5 Flash-Lite)
//                                                           │  free keyless sources (official data / last resort)
//                                                           └  publisher pages (dates, real content)
//            ─► IntelligenceBriefing ─► AIContextBuilder ─► any AIProvider ─► CitationManager
//
//  prepare() never throws: every failure becomes an honest status (.unavailable / .noReliableResults /
//  .staleCache), so callers can always tell the user what really happened.
//

import Foundation

enum IntelligenceStage: String, Sendable, Equatable {
    case fetchingData, searching, readingSources, verifying, generating

    var label: String {
        switch self {
        case .fetchingData:   return "Getting live data"
        case .searching:      return "Searching the web"
        case .readingSources: return "Reading sources"
        case .verifying:      return "Verifying information"
        case .generating:     return "Generating response"
        }
    }

    var symbol: String {
        switch self {
        case .fetchingData:   return "antenna.radiowaves.left.and.right"
        case .searching:      return "magnifyingglass"
        case .readingSources: return "doc.text.magnifyingglass"
        case .verifying:      return "checkmark.shield"
        case .generating:     return "sparkles"
        }
    }
}

struct IntelligenceBriefing: Sendable, Equatable {
    enum Status: Sendable, Equatable {
        /// Retrieval wasn't needed (Auto) or wasn't allowed (Knowledge Only).
        case notNeeded
        /// Fresh sources retrieved now.
        case live
        /// Unexpired cache entry.
        case cached(fetchedAt: Date)
        /// Expired cache entry shown because a refresh failed. Always labelled.
        case staleCache(fetchedAt: Date)
        /// Retrieval ran, nothing reliable came back.
        case noReliableResults
        /// Retrieval was needed but could not run.
        case unavailable(String)
    }

    var question: String
    var mode: IntelligenceMode
    var assessment: FreshnessAssessment
    var status: Status
    var retrievalMethod: String?
    var searchQueries: [String] = []
    var sources: [RetrievedSource] = []
    var supports: [ClaimSupport] = []
    var findings: String?
    var conflicts: [String] = []
    var notes: [String] = []
    var overall: OverallVerification = .noSources
    var searchSuggestionsHTML: String?
    var retrievedAt: Date?
    var expiresAt: Date?

    var hasEvidence: Bool {
        switch status {
        case .live, .cached, .staleCache: return !sources.isEmpty
        default: return false
        }
    }

    /// The provenance stored on the answer. `kind` follows strictly from what happened.
    func provenance(providerName: String) -> AIProvenance {
        let kind: AIProvenance.Kind
        switch status {
        case .notNeeded:          kind = (mode == .knowledge && assessment.needsLiveData) ? .knowledgeMayBeOutdated : .knowledgeOnly
        case .live:               kind = sources.isEmpty ? .noReliableResults : .liveSources
        case .cached:             kind = sources.isEmpty ? .noReliableResults : .cachedSources
        case .staleCache:         kind = .staleCache
        case .noReliableResults:  kind = .noReliableResults
        case .unavailable:        kind = .searchUnavailable
        }
        var notes = self.notes
        if case .unavailable(let reason) = status { notes.insert(reason, at: 0) }
        if case .staleCache(let at) = status {
            notes.insert("Cached sources from \(AIContextBuilder.dateTime(at)) have expired and could not be refreshed.", at: 0)
        }
        return AIProvenance(kind: kind, mode: mode, category: assessment.category, providerName: providerName,
                            retrievalMethod: retrievalMethod, searchQueries: searchQueries, sources: sources,
                            conflicts: conflicts, notes: notes, overall: hasEvidence ? overall : .noSources,
                            retrievedAt: retrievedAt, cacheExpiresAt: expiresAt,
                            searchSuggestionsHTML: searchSuggestionsHTML, unknownCitations: [])
    }
}

final class LiveIntelligenceEngine: @unchecked Sendable {

    static let shared = LiveIntelligenceEngine()

    private let detector: FreshnessDetector
    private let grounding: GroundingSearching
    private let freeSources: FreeSourceSearching
    private let fetcher: PageFetching
    private let verifier: SourceVerificationService
    private let cache: IntelligenceCache
    private let quota: SearchQuotaTracker
    private let hasGeminiKey: @Sendable () -> Bool
    private let directTools: DirectToolRegistry
    private let webResearch: WebResearching
    private let router = QuestionRouter()

    init(detector: FreshnessDetector = FreshnessDetector(),
         grounding: GroundingSearching? = nil,
         freeSources: FreeSourceSearching? = nil,
         fetcher: PageFetching? = nil,
         verifier: SourceVerificationService = SourceVerificationService(),
         cache: IntelligenceCache = .shared,
         quota: SearchQuotaTracker = .shared,
         hasGeminiKey: @escaping @Sendable () -> Bool = { APIKeyManager.hasKey(for: .gemini) },
         currency: @escaping @Sendable (String, Date) async -> RetrievedSource? = { await APIDataSourceService.currencySource(for: $0, now: $1) },
         directTools: DirectToolRegistry? = nil,
         webResearch: WebResearching? = nil) {
        let fetch = fetcher ?? WebsiteFetchService()
        self.detector = detector
        self.fetcher = fetch
        self.grounding = grounding ?? GoogleSearchGroundingService()
        self.freeSources = freeSources ?? APIDataSourceService(fetcher: fetch)
        self.verifier = verifier
        self.cache = cache
        self.quota = quota
        self.hasGeminiKey = hasGeminiKey
        self.directTools = directTools ?? .standard(fetcher: fetch, currency: currency)
        self.webResearch = webResearch ?? BrowserSearchAgent(fetcher: fetch)
    }

    func assess(_ question: String) -> FreshnessAssessment { detector.assess(question) }

    // MARK: Prepare

    func prepare(question: String, mode: IntelligenceMode, config: IntelligenceConfig,
                 bypassCache: Bool = false, now: Date = Date(),
                 onStage: @escaping @Sendable (IntelligenceStage) -> Void = { _ in }) async -> IntelligenceBriefing {
        let assessment = detector.assess(question)
        var briefing = IntelligenceBriefing(question: question, mode: mode, assessment: assessment, status: .notNeeded)

        let wantsLive: Bool
        switch mode {
        case .knowledge: wantsLive = false
        case .live:      wantsLive = assessment.category != .conversational
        case .auto:      wantsLive = assessment.needsLiveData
        }
        guard wantsLive else { return briefing }

        // Cache.
        let key = IntelligenceCache.key(question: question, category: assessment.category)
        var stale: IntelligenceCache.Entry?
        if !bypassCache {
            switch await cache.lookup(key, now: now) {
            case .fresh(let e): return Self.briefing(from: e, base: briefing, status: .cached(fetchedAt: e.fetchedAt))
            case .expired(let e): stale = e
            case .miss: break
            }
        }

        var sources: [RetrievedSource] = []
        var supports: [ClaimSupport] = []
        var methods: [String] = []
        var problems: [String] = []
        var queries: [String] = []
        var findings: String?
        var reportedConflicts: [String] = []
        var suggestionsHTML: String?
        var searchRan = false

        // 1. URLs the user gave: read them directly.
        if !assessment.urls.isEmpty {
            onStage(.readingSources)
            for url in assessment.urls {
                do {
                    let page = try await fetcher.fetchPage(url)
                    sources.append(Self.source(from: page, origin: .websiteFetch))
                    searchRan = true
                } catch {
                    problems.append("\(url.host ?? url.absoluteString): \(Self.describe(error))")
                }
            }
            if sources.contains(where: { $0.origin == .websiteFetch }) { methods.append("Read the linked page") }
        }

        // 2. Route: direct tools → browser search → grounding → free sources.
        let matched = directTools.matches(question, assessment: assessment)
        let plan = router.plan(assessment: assessment, config: config, directMatches: matched.map { $0.1 })
        var directAnswered = false
        var stopAfterTools = false
        if !matched.isEmpty {
            onStage(.fetchingData)
            for (tool, match) in matched {
                do {
                    let found = try await tool.run(match, question: question, now: now)
                    guard !found.isEmpty else { continue }
                    sources += found
                    methods.append(tool.methodName + (match.subject.isEmpty ? "" : " · \(match.subject)"))
                    searchRan = true
                    if match.answersFully { directAnswered = true }
                } catch is CancellationError {
                    return briefing
                } catch {
                    problems.append(Self.describe(error))
                    // "Which city?" is better asked than guessed with a location-less web search.
                    if let e = error as? DirectToolError, e == .noLocation, match.answersFully { stopAfterTools = true }
                }
            }
        }
        // A link the user gave was read: answer from that page instead of searching for other ones.
        let linkedPageRead = sources.contains { $0.origin == .websiteFetch }
        let needsWeb = !directAnswered && !stopAfterTools && !linkedPageRead
        if Task.isCancelled { return briefing }

        // 3. Browser agent: search, open the top results, read them.
        if needsWeb, plan.webSearch != .off {
            let web = await webResearch.research(question: question, assessment: assessment, config: config, now: now, onStage: onStage)
            if let used = web.engineUsed {
                searchRan = true
                methods.append("Web search · \(used.title)" + (web.visible ? " (visible browser)" : " (background)"))
                if !web.query.isEmpty { queries.append(web.query) }
            }
            sources += web.sources
            problems += web.problems
        }
        if Task.isCancelled { return briefing }

        // 4. Google Search grounding: primary when web search is off, otherwise only to fill gaps.
        var groundingWorked = false
        let runGrounding = needsWeb && (plan.grounding == .primary || (plan.grounding == .supplement && !QuestionRouter.hasEnough(sources)))
        if runGrounding {
            onStage(.searching)
            if !hasGeminiKey() {
                problems.append(GroundingFailure.notConfigured.errorDescription!)
            } else if !(await quota.reserve(budget: config.dailySearchBudget, now: now)) {
                problems.append(GroundingFailure.quotaExhausted.errorDescription!)
            } else {
                do {
                    let result = try await grounding.search(question: question, category: assessment.category,
                                                            model: config.groundingModel, now: now)
                    if result.parsed.searchPerformed {
                        searchRan = true
                        groundingWorked = !result.parsed.sources.isEmpty && !result.noReliableResults
                        methods.append("Google Search grounding · \(result.model)")
                        queries += result.parsed.queries
                        suggestionsHTML = result.parsed.suggestionsHTML
                        if groundingWorked {
                            sources += result.parsed.sources
                            supports += result.parsed.supports
                            findings = result.findings
                            reportedConflicts = result.reportedConflicts
                        }
                    } else {
                        // The model answered without searching. Its text is not evidence; drop it.
                        problems.append("Google didn’t run a search for this request.")
                    }
                } catch is CancellationError {
                    return briefing
                } catch let failure as GroundingFailure {
                    if failure == .quotaExhausted { await quota.markExhausted(budget: config.dailySearchBudget, now: now) }
                    problems.append(failure.errorDescription ?? "Google Search grounding failed.")
                } catch {
                    problems.append("Google Search grounding failed: \(error.localizedDescription)")
                }
            }
        }

        // 5. Free keyless sources: always for versions/docs (official data), otherwise as a last resort.
        let runFree = needsWeb && (plan.freeSources == .primary
            || (plan.freeSources == .supplement && !groundingWorked && !QuestionRouter.hasEnough(sources)))
        if runFree {
            let free = await freeSources.search(assessment, question: question, config: config, now: now)
            if !free.servicesUsed.isEmpty {
                searchRan = true
                methods.append("Free sources: " + free.servicesUsed.joined(separator: ", "))
            }
            sources += free.sources
            problems += free.problems
        }
        if Task.isCancelled { return briefing }

        // Stable ids S1…Sn, de-duplicated by URL.
        sources = Self.renumber(Self.dedupe(sources), supports: &supports)
        sources = Array(sources.prefix(max(config.maxSources, 1) + 2))

        // 5. Read publisher pages: resolve Google redirects, get stated dates and real page text.
        if config.readSourcePages, !sources.isEmpty {
            onStage(.readingSources)
            sources = await enrich(sources, maxPages: config.maxPagesToRead)
        }

        // 6. Verify.
        onStage(.verifying)
        let outcome = verifier.verify(sources: sources, supports: supports, reportedConflicts: reportedConflicts,
                                      question: question, category: assessment.category, now: now)
        let finalSources = Array(outcome.sources.prefix(max(config.maxSources, 1)))

        briefing.retrievalMethod = methods.isEmpty ? nil : methods.joined(separator: " + ")
        briefing.searchQueries = queries
        briefing.sources = finalSources
        briefing.supports = supports.filter { $0.sourceIDs.contains(where: { id in finalSources.contains { $0.id == id } }) }
        briefing.findings = findings
        briefing.conflicts = outcome.conflicts
        briefing.notes = outcome.notes + Array(problems.prefix(4))
        briefing.overall = outcome.overall
        briefing.searchSuggestionsHTML = suggestionsHTML
        briefing.retrievedAt = now

        let usable = finalSources.filter { $0.verification != .unverified }
        if !usable.isEmpty {
            briefing.status = .live
            let ttl = config.cachePolicy.lifetime(for: assessment.category)
            briefing.expiresAt = now.addingTimeInterval(ttl)
            if ttl > 0 {
                await cache.store(.init(key: key, category: assessment.category, question: question,
                                        retrievalMethod: briefing.retrievalMethod ?? "", searchQueries: queries,
                                        sources: finalSources, supports: briefing.supports, findings: findings,
                                        conflicts: outcome.conflicts, notes: outcome.notes,
                                        searchSuggestionsHTML: suggestionsHTML, fetchedAt: now,
                                        expiresAt: now.addingTimeInterval(ttl)))
            }
        } else if let stale {
            // Refresh failed: show the expired entry, explicitly labelled stale.
            var b = Self.briefing(from: stale, base: briefing, status: .staleCache(fetchedAt: stale.fetchedAt))
            b.notes = Array(problems.prefix(3)) + b.notes
            return b
        } else if searchRan {
            briefing.status = .noReliableResults
            briefing.sources = finalSources        // shown as unverified, if any
        } else {
            let reason = problems.first ?? "no retrieval source is available"
            briefing.status = .unavailable(reason)
        }
        return briefing
    }

    // MARK: One-call answer (Browser workflow, Automation Lab, any non-chat feature)

    /// Retrieves, builds context, asks `provider`, then links citations. Never claims a search
    /// that didn't happen: provenance comes straight from the briefing.
    func answer(question: String, provider: AIProvider, mode: IntelligenceMode, config: IntelligenceConfig,
                systemPrompt: String = "You are Grim's assistant. Be concise and accurate.",
                history: [AIMessage] = [], bypassCache: Bool = false,
                onStage: @escaping @Sendable (IntelligenceStage) -> Void = { _ in },
                onText: @escaping @Sendable (String) -> Void = { _ in }) async throws -> AIResponse {
        let briefing = await prepare(question: question, mode: mode, config: config, bypassCache: bypassCache, onStage: onStage)
        let context = AIContextBuilder.build(question: question, briefing: briefing, providerName: provider.displayName,
                                             previousContext: history, evidenceBudget: provider.evidenceBudgetChars)
        let request = AIRequest(systemPrompt: systemPrompt + "\n\n" + context.systemAddendum,
                                messages: [.user(AIContextBuilder.userTurn(question: question, context: context))])
        onStage(.generating)
        var text = ""
        for try await chunk in provider.stream(request) {
            if case .text(let t) = chunk { text += t; onText(text) }
        }
        guard !text.isEmpty else { throw AIProviderError.emptyResponse }
        var provenance = briefing.provenance(providerName: provider.displayName)
        let cited = CitationManager.process(text, sources: provenance.sources)
        provenance.sources = CitationManager.mark(provenance.sources, cited: cited.citedIDs)
        provenance.unknownCitations = cited.unknownIDs
        return AIResponse(text: cited.text, providerID: provider.id, model: nil, provenance: provenance)
    }

    func clearCache() async { await cache.removeAll() }

    // MARK: Helpers

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private static func briefing(from e: IntelligenceCache.Entry, base: IntelligenceBriefing,
                                 status: IntelligenceBriefing.Status) -> IntelligenceBriefing {
        var b = base
        b.status = status
        b.retrievalMethod = e.retrievalMethod.isEmpty ? nil : e.retrievalMethod + " (cached)"
        b.searchQueries = e.searchQueries
        b.sources = e.sources
        b.supports = e.supports
        b.findings = e.findings
        b.conflicts = e.conflicts
        b.notes = e.notes
        b.searchSuggestionsHTML = e.searchSuggestionsHTML
        b.retrievedAt = e.fetchedAt
        b.expiresAt = e.expiresAt
        let usable = e.sources.filter { $0.verification != .unverified }
        b.overall = usable.isEmpty ? .unverified
            : !e.conflicts.isEmpty ? .conflicting
            : usable.contains { $0.verification == .verified } ? .verified : .partiallyVerified
        return b
    }

    static func source(from page: WebsiteFetchService.Page, origin: SourceOrigin) -> RetrievedSource {
        let host = (page.finalURL.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
        var s = RetrievedSource(id: "", url: page.finalURL, title: page.title ?? host, domain: host,
                                publishedAt: page.publishedAt, updatedAt: page.updatedAt, retrievedAt: page.retrievedAt,
                                excerpt: String(page.text.prefix(2_500)), origin: origin)
        if page.publishedAt == nil { s.flag(.missingPublicationDate) }
        if page.truncated || page.text.count > 2_500 { s.flag(.contentTruncated) }
        if !page.injectionSignals.isEmpty { s.flag(.suspectedPromptInjection) }
        return s
    }

    static func dedupe(_ sources: [RetrievedSource]) -> [RetrievedSource] {
        var seen = Set<String>()
        return sources.filter { seen.insert($0.displayURL.absoluteString).inserted }
    }

    /// Gives every source a unique S-number and rewrites claim supports to match.
    static func renumber(_ sources: [RetrievedSource], supports: inout [ClaimSupport]) -> [RetrievedSource] {
        var mapping: [String: String] = [:]
        var out: [RetrievedSource] = []
        for (i, var s) in sources.enumerated() {
            let newID = "S\(i + 1)"
            if !s.id.isEmpty, mapping[s.id] == nil { mapping[s.id] = newID }
            s.id = newID
            out.append(s)
        }
        supports = supports.map { var c = $0; c.sourceIDs = c.sourceIDs.compactMap { mapping[$0] }; return c }
            .filter { !$0.sourceIDs.isEmpty }
        return out
    }

    /// Resolves Google redirect links and reads up to `maxPages` publisher pages concurrently.
    private func enrich(_ input: [RetrievedSource], maxPages: Int) async -> [RetrievedSource] {
        var sources = input
        let targets = sources.indices.filter {
            ([.googleSearchGrounding, .rssFeed, .hackerNews] as [SourceOrigin]).contains(sources[$0].origin)
        }.prefix(maxPages)
        let fetcher = self.fetcher
        await withTaskGroup(of: (Int, URL?, WebsiteFetchService.Page?, Bool).self) { group in
            for i in targets {
                let s = sources[i]
                group.addTask {
                    var target = s.url
                    var resolved: URL?
                    if SearchResultParser.isGoogleRedirect(s.url) {
                        resolved = await fetcher.resolveRedirect(s.url)
                        guard let r = resolved else { return (i, nil, nil, false) }
                        target = r
                    }
                    do {
                        return (i, resolved, try await fetcher.fetchPage(target), false)
                    } catch let e as WebsiteFetchService.FetchError where e == .blockedByRobots {
                        return (i, resolved, nil, true)
                    } catch {
                        return (i, resolved, nil, false)
                    }
                }
            }
            for await (i, resolved, page, robots) in group {
                if let resolved {
                    sources[i].resolvedURL = resolved
                    sources[i].flags.removeAll { $0 == .redirectUnresolved }
                    sources[i].domain = (resolved.host ?? sources[i].domain).lowercased().replacingOccurrences(of: "www.", with: "")
                }
                if robots { sources[i].flag(.blockedByRobots); continue }
                guard let page else { sources[i].flag(.fetchFailed); continue }
                if let p = page.publishedAt {
                    sources[i].publishedAt = p
                    sources[i].flags.removeAll { $0 == .missingPublicationDate }
                }
                if sources[i].updatedAt == nil { sources[i].updatedAt = page.updatedAt }
                if let t = page.title, !t.isEmpty, sources[i].origin == .googleSearchGrounding { sources[i].title = t }
                // Keep the grounded statements and add what the page itself says.
                let pageText = String(page.text.prefix(1_500))
                sources[i].excerpt = sources[i].excerpt.isEmpty ? pageText
                    : sources[i].excerpt + "\nFrom the page: " + pageText
                if !page.injectionSignals.isEmpty { sources[i].flag(.suspectedPromptInjection) }
            }
        }
        return sources
    }
}
