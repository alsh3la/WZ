//
//  SourceVerificationService.swift
//  Live Intelligence — ranks sources, checks corroboration, spots conflicts and missing dates.
//
//  "Verified" is earned, never assumed:
//    • an OFFICIAL source for the topic that has real extracted content, or
//    • the same claim supported by sources on two independent (different registrable) domains.
//  Everything else is "single source" or "unverified". A source with signs of prompt injection
//  is never verified. Retrieval time never stands in for a publication date.
//

import Foundation

struct SourceVerificationService: Sendable {

    struct Outcome: Equatable, Sendable {
        var sources: [RetrievedSource]
        var conflicts: [String]
        var overall: OverallVerification
        var notes: [String]
    }

    func verify(sources input: [RetrievedSource], supports: [ClaimSupport], reportedConflicts: [String],
                question: String, category: InformationCategory, now: Date) -> Outcome {
        guard !input.isEmpty else { return Outcome(sources: [], conflicts: [], overall: .noSources, notes: []) }
        var sources = input
        var notes: [String] = []

        // 1. Authority, recency, missing dates.
        for i in sources.indices {
            let path = sources[i].displayURL.path
            let computed = DocumentationService.authority(domain: sources[i].domain, path: path, question: question)
            sources[i].authority = max(sources[i].authority, computed)
            if sources[i].publishedAt == nil { sources[i].flag(.missingPublicationDate) }
            if let limit = category.staleAfter, let date = sources[i].publishedAt ?? sources[i].updatedAt,
               now.timeIntervalSince(date) > limit {
                sources[i].flag(.possiblyOutdated)
            }
        }

        // 2. Corroboration from claim supports (independent registrable domains).
        let domainOf: [String: String] = Dictionary(sources.map {
            ($0.id, DocumentationService.registrableDomain($0.domain.components(separatedBy: "/").first ?? $0.domain))
        }, uniquingKeysWith: { first, _ in first })
        let suspicious = Set(sources.filter { $0.has(.suspectedPromptInjection) }.map(\.id))
        var corroborated = Set<String>()
        for support in supports {
            let clean = support.sourceIDs.filter { !suspicious.contains($0) }
            let domains = Set(clean.compactMap { domainOf[$0] })
            if domains.count >= 2 { corroborated.formUnion(clean) }
        }

        // 3. Conflicts: what the search step reported + version numbers that disagree across domains.
        var conflicts = reportedConflicts.map { "Reported by the search step: \($0)" }
        let versionConflicts = Self.versionConflicts(sources.filter { !suspicious.contains($0.id) })
        conflicts += versionConflicts.map(\.message)
        let conflicting = Set(versionConflicts.flatMap(\.sourceIDs))

        // 4. Status per source.
        for i in sources.indices {
            let s = sources[i]
            if s.has(.suspectedPromptInjection) {
                sources[i].verification = .unverified
            } else if s.excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sources[i].verification = .unverified
            } else if conflicting.contains(s.id) {
                sources[i].verification = .conflicting
            } else if corroborated.contains(s.id) || s.authority == .official {
                sources[i].verification = .verified
            } else {
                sources[i].verification = .singleSource
            }
        }

        // 5. Order: verified/official first, then authority, recency, relevance.
        sources.sort { a, b in
            let ra = Self.rank(a), rb = Self.rank(b)
            if ra != rb { return ra > rb }
            if a.authority != b.authority { return a.authority > b.authority }
            if category.staleAfter != nil, let da = a.publishedAt, let db = b.publishedAt, da != db { return da > db }
            return (a.relevance ?? 0) > (b.relevance ?? 0)
        }

        // 6. Notes the model and UI should know about.
        let undated = sources.filter { $0.publishedAt == nil }.count
        if undated > 0 { notes.append("\(undated) of \(sources.count) sources state no publication date.") }
        if !suspicious.isEmpty { notes.append("\(suspicious.count) source(s) contained instruction-like text; it was removed and those sources are not trusted.") }
        let outdated = sources.filter { $0.has(.possiblyOutdated) }.count
        if outdated > 0 { notes.append("\(outdated) source(s) may be too old for this question.") }

        let usable = sources.filter { $0.verification != .unverified }
        let overall: OverallVerification
        if usable.isEmpty { overall = .unverified }
        else if !conflicts.isEmpty { overall = .conflicting }
        else if usable.contains(where: { $0.verification == .verified }) { overall = .verified }
        else { overall = .partiallyVerified }

        return Outcome(sources: sources, conflicts: Array(conflicts.prefix(6)), overall: overall, notes: notes)
    }

    private static func rank(_ s: RetrievedSource) -> Int {
        switch s.verification {
        case .verified: return 3
        case .conflicting: return 2
        case .singleSource: return 1
        case .unverified: return 0
        }
    }

    // MARK: Version conflicts

    struct VersionConflict: Equatable {
        var message: String
        var sourceIDs: [String]
    }

    private static let versionPattern = try! NSRegularExpression(
        pattern: #"\b(Swift|iOS|iPadOS|macOS|watchOS|tvOS|visionOS|Xcode|Python|Node\.js|Kotlin|Android)\s+(\d{1,3}(?:\.\d{1,3}){0,2})\b"#,
        options: [.caseInsensitive])

    /// When independent domains each name a different HIGHEST version of the same product, flag it.
    /// Old versions mentioned in passing are fine (only each source's maximum counts), and a lower
    /// version from a source published BEFORE the higher one is just older news, not a conflict.
    static func versionConflicts(_ sources: [RetrievedSource]) -> [VersionConflict] {
        struct Best { var version: [Int]; var text: String; var ids: [String]; var date: Date? }
        var best: [String: [String: Best]] = [:]   // product → domain → highest version seen
        for s in sources {
            let domain = DocumentationService.registrableDomain(s.domain.components(separatedBy: "/").first ?? s.domain)
            let text = s.title + " " + s.excerpt
            let ns = text as NSString
            let date = s.publishedAt ?? s.updatedAt
            for m in versionPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let product = ns.substring(with: m.range(at: 1)).lowercased()
                let versionText = ns.substring(with: m.range(at: 2))
                let version = versionText.split(separator: ".").compactMap { Int($0) }
                if let current = best[product]?[domain] {
                    let c = compare(version, current.version)
                    if c > 0 {
                        best[product]?[domain] = Best(version: version, text: versionText, ids: [s.id], date: date)
                    } else if c == 0, !current.ids.contains(s.id) {
                        best[product]?[domain]?.ids.append(s.id)
                    }
                } else {
                    best[product, default: [:]][domain] = Best(version: version, text: versionText, ids: [s.id], date: date)
                }
            }
        }
        var out: [VersionConflict] = []
        for (product, byDomain) in best where byDomain.count >= 2 {
            guard let top = byDomain.max(by: { compare($0.value.version, $1.value.version) < 0 }) else { continue }
            let disagreeing = byDomain.filter { entry in
                guard compare(entry.value.version, top.value.version) < 0 else { return false }
                if let d = entry.value.date, let t = top.value.date, d < t { return false }   // simply older
                return true
            }
            guard !disagreeing.isEmpty else { continue }
            let listing = ([top] + disagreeing.sorted { compare($0.value.version, $1.value.version) > 0 })
                .map { "\($0.value.text) (\($0.key))" }.joined(separator: " vs ")
            let name = product == "ios" ? "iOS" : product == "macos" ? "macOS" : product.prefix(1).uppercased() + product.dropFirst()
            out.append(VersionConflict(message: "Sources name different latest \(name) versions: \(listing).",
                                       sourceIDs: top.value.ids + disagreeing.values.flatMap(\.ids)))
        }
        return out
    }

    static func compare(_ a: [Int], _ b: [Int]) -> Int {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }
}
