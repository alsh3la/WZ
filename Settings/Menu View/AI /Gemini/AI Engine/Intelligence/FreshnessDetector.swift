//
//  FreshnessDetector.swift
//  Live Intelligence — decides whether a question needs current information.
//
//  Deterministic, on-device, no network and no model call (so Auto mode costs nothing when the
//  answer is "no"). Scores signals; ≥ 3 means live retrieval. Recognises English and Arabic cues.
//
//    "Explain Swift concurrency"                       → general knowledge
//    "What is the latest Swift version?"               → live (software versions)
//    "Find the latest Apple developer documentation"   → live (technical docs)
//    "What happened today?"                            → live (breaking news)
//    "Explain how JSON works"                          → general knowledge
//    "What's the weather today in Bahrain?"            → live (weather → Open-Meteo)
//    "What time is it in Tokyo?"                       → live (local time → device clock)
//

import Foundation

struct FreshnessDetector: Sendable {

    var threshold = 3
    /// Injected so tests can pin "this year".
    var now: @Sendable () -> Date = { Date() }

    func assess(_ rawQuestion: String) -> FreshnessAssessment {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = " " + question.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        var score = 0
        var reasons: [String] = []
        let urls = Self.urls(in: question)

        func has(_ words: [String]) -> String? { words.first { Self.containsWord($0, in: q) } }

        // URLs: the user wants that page read.
        if !urls.isEmpty { score += 3; reasons.append("contains a link") }

        // Strong time cues.
        if let w = has(Self.timeWords) { score += 3; reasons.append("mentions “\(w)”") }
        if let w = has(Self.newsWords) { score += 3; reasons.append("asks about news (“\(w)”)") }
        if let w = has(Self.priceWords) { score += 3; reasons.append("asks about price or availability (“\(w)”)") }
        if let w = has(Self.statisticsWords) { score += 3; reasons.append("asks for current figures (“\(w)”)") }
        let weatherCue = has(Self.weatherWords)
        if let w = weatherCue { score += 3; reasons.append("asks about the weather (“\(w)”)") }
        let timeCue = Self.localTimePhrases.first { q.contains($0) }
        if let t = timeCue { score += 3; reasons.append("asks for the local time (“\(t.trimmingCharacters(in: .whitespaces))”)") }

        // Recent years.
        let year = Calendar(identifier: .gregorian).component(.year, from: now())
        if let y = Self.years(in: q).first(where: { $0 >= year - 1 }) { score += 3; reasons.append("mentions \(y)") }

        // Versions, releases, documentation.
        let versionCue = has(Self.versionWords)
        let docsCue = has(Self.docsWords)
        let techCue = has(Self.techWords)
        if let v = versionCue { score += techCue != nil ? 3 : 2; reasons.append("asks about versions/releases (“\(v)”)") }
        if let d = docsCue { score += 2; reasons.append("asks for documentation (“\(d)”)") }
        if let p = Self.platformVersion(in: q, currentYear: year) { score += 2; reasons.append("mentions \(p)") }
        if docsCue != nil, has(["find", "link", "where", "official", "current", "updated", "new"]) != nil { score += 1 }

        // Explanatory / timeless phrasing lowers the score only when nothing time-sensitive was found.
        let explanatory = Self.explanatoryPrefixes.contains { q.hasPrefix(" " + $0) } || has(["history of", "difference between", "what does", "meaning of"]) != nil
        if explanatory && score < threshold { score -= 2; reasons.append("explanatory question") }

        let conversational = Self.isConversational(q)
        let category: InformationCategory = {
            if conversational && urls.isEmpty { return .conversational }
            if !urls.isEmpty { return .websiteInfo }
            // Before news: "today" in "weather today" is about the forecast, not headlines.
            if weatherCue != nil { return .weather }
            if timeCue != nil { return .localTime }
            if has(Self.priceWords) != nil { return .prices }
            if has(Self.newsWords) != nil || has(["today", "tonight", "this morning", "yesterday", "this week", "happened", "اليوم", "أمس"]) != nil {
                return .breakingNews
            }
            if versionCue != nil || Self.platformVersion(in: q, currentYear: year) != nil { return .softwareVersions }
            if docsCue != nil || (techCue != nil && score >= threshold) { return .technicalDocs }
            if has(Self.statisticsWords) != nil { return .statistics }
            return .generalReference
        }()

        let live = !conversational && score >= threshold
        let confidence = min(1, max(0.1, Double(abs(score - threshold) + 1) / 6))
        return FreshnessAssessment(needsLiveData: live, category: category, confidence: confidence,
                                   reasons: reasons, urls: urls, keywords: Self.keywords(question))
    }

    // MARK: Vocabulary

    static let timeWords = ["latest", "newest", "current", "currently", "today", "tonight", "right now", "this week",
                            "this month", "this year", "yesterday", "recent", "recently", "just released", "just announced",
                            "up to date", "up-to-date", "as of now", "nowadays", "still", "anymore", "upcoming", "next week",
                            "breaking", "trending", "status of", "is it down",
                            "اليوم", "الآن", "حاليا", "حالياً", "آخر", "أحدث", "مؤخرا", "مؤخراً", "هذا الأسبوع", "أمس"]
    static let newsWords = ["news", "headline", "headlines", "breaking", "happened", "election", "announced", "announcement",
                            "score", "match result", "outage", "أخبار", "خبر", "عاجل"]
    static let weatherWords = ["weather", "forecast", "temperature", "raining", "rain today", "humidity", "how hot", "how cold",
                               "degrees outside", "umbrella", "الطقس", "طقس", "درجة الحرارة", "الحرارة", "أمطار", "رطوبة"]
    static let localTimePhrases = ["what time is it", "what's the time", "what is the time", "current time", "local time", "time now in",
                                   "الساعة كم", "كم الساعة", "الوقت في"]
    static let priceWords = ["price", "prices", "cost", "costs", "how much", "cheapest", "deals", "discount",
                             "in stock", "availability", "available in", "buy", "exchange rate", "stock price", "subscription fee",
                             "سعر", "أسعار", "كم سعر", "بكم", "تكلفة"]
    static let statisticsWords = ["population", "statistics", "stats", "gdp", "inflation", "unemployment", "market share",
                                  "how many people", "ranking", "rankings", "إحصائيات", "عدد سكان"]
    // "update", "supported", "compatible" are left out on purpose: they are everyday programming words
    // ("update a SwiftUI view") and caused needless searches.
    static let versionWords = ["version", "versions", "release", "released", "releases", "changelog", "release notes",
                               "beta", "deprecated", "deprecation", "new in", "what's new", "إصدار", "تحديث"]
    static let docsWords = ["documentation", "docs", "api reference", "reference docs", "developer documentation",
                            "specification", "spec", "guidelines", "migration guide", "sdk", "توثيق"]
    static let techWords = ["swift", "swiftui", "uikit", "xcode", "ios", "ipados", "macos", "watchos", "visionos", "tvos",
                            "apple", "api", "sdk", "framework", "library", "package", "gemini", "openai", "claude", "python",
                            "node", "kotlin", "android", "chrome", "safari", "react", "flutter", "github", "app store"]
    static let explanatoryPrefixes = ["explain", "how does", "how do", "how to", "what is a ", "what are ", "why does", "why do",
                                      "define", "teach me", "describe", "tell me about", "example of", "write ", "translate",
                                      "summarize", "اشرح", "ما هو", "ما هي", "كيف"]

    // MARK: Helpers

    static func containsWord(_ word: String, in text: String) -> Bool {
        // Arabic and multi-word phrases: substring match. Latin single words: word boundaries.
        if word.contains(" ") || word.unicodeScalars.contains(where: { $0.value >= 0x0600 && $0.value <= 0x06FF }) {
            return text.contains(word)
        }
        var searchRange = text.startIndex..<text.endIndex
        while let r = text.range(of: word, range: searchRange) {
            let before = r.lowerBound > text.startIndex ? text[text.index(before: r.lowerBound)] : " "
            let after = r.upperBound < text.endIndex ? text[r.upperBound] : " "
            if !before.isLetter && !before.isNumber && !after.isLetter && !after.isNumber { return true }
            searchRange = r.upperBound..<text.endIndex
        }
        return false
    }

    static func years(in text: String) -> [Int] {
        guard let r = try? NSRegularExpression(pattern: #"\b(19|20)\d{2}\b"#) else { return [] }
        let ns = text as NSString
        return r.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { Int(ns.substring(with: $0.range)) }
    }

    /// "ios 26", "swift 6.2", "xcode 27": a platform with a version number.
    static func platformVersion(in text: String, currentYear: Int) -> String? {
        guard let r = try? NSRegularExpression(pattern: #"\b(ios|ipados|macos|watchos|visionos|tvos|xcode|swift|android)\s?(\d{1,2})(\.\d+)?\b"#) else { return nil }
        let ns = text as NSString
        guard let m = r.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range)
    }

    static func urls(in text: String) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let ns = text as NSString
        var out: [URL] = []
        for m in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let url = m.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            if !out.contains(url) { out.append(url) }
        }
        return Array(out.prefix(3))
    }

    static func isConversational(_ q: String) -> Bool {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let small = ["hi", "hello", "hey", "thanks", "thank you", "ok", "okay", "cool", "great", "bye", "good morning",
                     "good night", "مرحبا", "شكرا", "السلام عليكم"]
        return small.contains(t) || (t.count <= 3 && !t.isEmpty)
    }

    private static let stopWords: Set<String> = [
        "the", "a", "an", "is", "are", "was", "were", "be", "of", "in", "on", "for", "to", "and", "or", "what", "whats",
        "which", "who", "how", "when", "where", "why", "do", "does", "did", "can", "could", "should", "would", "will",
        "me", "my", "i", "you", "your", "it", "its", "this", "that", "these", "those", "please", "tell", "find", "show",
        "give", "about", "with", "from", "at", "by", "as", "any", "there", "now", "get", "know", "much", "many"]

    static func keywords(_ question: String) -> [String] {
        let words = question.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".+#-")).inverted)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".-")) }
            .filter { $0.count >= 2 && !stopWords.contains($0) && !$0.hasPrefix("http") }
        var seen = Set<String>()
        return words.filter { seen.insert($0).inserted }.prefix(10).map { $0 }
    }
}
