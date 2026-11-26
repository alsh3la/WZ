//
//  SearchResultParser.swift
//  Retrieval — turns Gemini groundingMetadata into provider-neutral sources and claim supports.
//
//  Wire format (ai.google.dev/gemini-api/docs/generate-content/google-search, checked 2026-11-26):
//    groundingChunks[i].web { uri, title }        uri is usually a vertexaisearch redirect, title the domain
//    groundingSupports[j] { segment { startIndex, endIndex, text }, groundingChunkIndices: [i…] }
//    webSearchQueries, searchEntryPoint.renderedContent
//
//  Segment indices are treated as UTF-8 byte offsets into the answer text (Google's own citation
//  sample slices the response text with them); `segment.text` is preferred when present.
//

import Foundation

enum SearchResultParser {

    struct Parsed: Equatable, Sendable {
        var sources: [RetrievedSource]
        var supports: [ClaimSupport]
        var queries: [String]
        var suggestionsHTML: String?
        /// False when the metadata shows no search happened (never claim one then).
        var searchPerformed: Bool
    }

    static func parse(_ meta: GeminiGroundingMetadata?, answer: String, retrievedAt: Date,
                      idPrefix: String = "S", firstIndex: Int = 1, excerptLimit: Int = 1_200) -> Parsed {
        guard let meta else { return Parsed(sources: [], supports: [], queries: [], suggestionsHTML: nil, searchPerformed: false) }

        let chunks = meta.groundingChunks ?? []
        var chunkToSource: [Int: String] = [:]
        var sources: [RetrievedSource] = []
        var byURI: [String: String] = [:]

        for (i, chunk) in chunks.enumerated() {
            guard let web = chunk.web, let uriString = web.uri, let url = URL(string: uriString),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            if let existing = byURI[uriString] { chunkToSource[i] = existing; continue }
            let id = "\(idPrefix)\(firstIndex + sources.count)"
            byURI[uriString] = id
            chunkToSource[i] = id
            let rawTitle = ContentSanitizer.sanitizeText(web.title ?? "", limit: 200).text
            let domain = domainFrom(web: web, url: url)
            var source = RetrievedSource(id: id, url: url, resolvedURL: nil,
                                         title: rawTitle.isEmpty ? domain : rawTitle,
                                         domain: domain, publishedAt: nil, updatedAt: nil,
                                         retrievedAt: retrievedAt, excerpt: "", origin: .googleSearchGrounding)
            source.flag(.missingPublicationDate)   // grounding never returns publication dates
            if isGoogleRedirect(url) { source.flag(.redirectUnresolved) }
            sources.append(source)
        }

        var supports: [ClaimSupport] = []
        var excerpts: [String: [String]] = [:]
        var supportCount: [String: Int] = [:]
        var confidence: [String: [Double]] = [:]
        for support in meta.groundingSupports ?? [] {
            let text = segmentText(support.segment, in: answer)
            guard !text.isEmpty else { continue }
            var ids: [String] = []
            for (k, chunkIndex) in (support.groundingChunkIndices ?? []).enumerated() {
                guard let id = chunkToSource[chunkIndex], !ids.contains(id) else { continue }
                ids.append(id)
                excerpts[id, default: []].append(text)
                supportCount[id, default: 0] += 1
                if let scores = support.confidenceScores, k < scores.count { confidence[id, default: []].append(scores[k]) }
            }
            guard !ids.isEmpty else { continue }
            let conf = support.confidenceScores.flatMap { $0.isEmpty ? nil : $0.reduce(0, +) / Double($0.count) }
            supports.append(ClaimSupport(text: ContentSanitizer.sanitizeText(text, limit: 600).text, sourceIDs: ids, confidence: conf))
        }

        let total = max(1, supports.count)
        for i in sources.indices {
            let id = sources[i].id
            let joined = (excerpts[id] ?? []).joined(separator: " … ")
            let clean = ContentSanitizer.sanitizeText(joined, limit: excerptLimit)
            sources[i].excerpt = clean.text
            if clean.truncated { sources[i].flag(.contentTruncated) }
            if !clean.injectionSignals.isEmpty { sources[i].flag(.suspectedPromptInjection) }
            let share = Double(supportCount[id] ?? 0) / Double(total)
            if let scores = confidence[id], !scores.isEmpty {
                sources[i].relevance = min(1, 0.5 * share + 0.5 * scores.reduce(0, +) / Double(scores.count))
            } else {
                sources[i].relevance = min(1, share)
            }
        }

        let queries = (meta.webSearchQueries ?? []).map { ContentSanitizer.sanitizeText($0, limit: 200).text }.filter { !$0.isEmpty }
        return Parsed(sources: sources, supports: supports, queries: queries,
                      suggestionsHTML: meta.searchEntryPoint?.renderedContent,
                      searchPerformed: meta.searchHappened)
    }

    // MARK: Helpers

    static func segmentText(_ segment: GeminiGroundingMetadata.Segment?, in answer: String) -> String {
        guard let segment else { return "" }
        if let t = segment.text, !t.isEmpty { return t }
        let utf8 = Array(answer.utf8)
        let start = max(0, segment.startIndex ?? 0)
        guard let end = segment.endIndex, end > start, end <= utf8.count else { return "" }
        return String(decoding: utf8[start..<end], as: UTF8.self)
    }

    static func isGoogleRedirect(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host == "vertexaisearch.cloud.google.com" || host.hasSuffix(".vertexaisearch.cloud.google.com")
    }

    /// web.domain when Google sends it, else a title that looks like a domain, else the URL host.
    static func domainFrom(web: GeminiGroundingMetadata.WebChunk, url: URL) -> String {
        if let d = web.domain?.lowercased(), looksLikeDomain(d) { return d }
        if let t = web.title?.lowercased().trimmingCharacters(in: .whitespaces), looksLikeDomain(t) { return t }
        return (url.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
    }

    static func looksLikeDomain(_ s: String) -> Bool {
        !s.isEmpty && !s.contains(" ") && s.contains(".") && s.count <= 253
            && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
    }
}
