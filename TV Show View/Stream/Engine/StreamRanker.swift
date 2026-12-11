import Foundation

/// Remembers which servers failed this session so they sink in the ranking.
/// Keyed by `StreamSource.healthKey` (add-on + server label), so two add-ons using the same label don't share a penalty.
public actor SourceHealth {
    private var strikes: [String: Int] = [:]

    public init() {}

    public func failure(_ key: String) { strikes[key, default: 0] += 1 }
    public func success(_ key: String) { strikes[key] = 0 }
    /// 0 = healthy ... 3 = repeatedly failing.
    public func penalty(_ key: String) -> Int { min(strikes[key] ?? 0, 3) }
}

public enum StreamRanker {
    private static func qualityScore(_ q: Int?) -> Int {
        guard let q else { return 0 }
        return q <= 1080 ? q : 1079
    }

    /// Healthy servers first; within a health bucket: direct MP4, then HLS, then proxied MP4;
    /// then higher quality (above 1080p counts just under 1080p), ties keep the Worker's order.
    public static func rank(_ sources: [StreamSource], health: SourceHealth) async -> [StreamSource] {
        var scored: [(source: StreamSource, penalty: Int, index: Int)] = []
        for (index, source) in sources.enumerated() {
            scored.append((source, await health.penalty(source.healthKey), index))
        }
        return scored.sorted { a, b in
            if a.penalty != b.penalty { return a.penalty < b.penalty }
            if a.source.kind.rawValue != b.source.kind.rawValue { return a.source.kind.rawValue < b.source.kind.rawValue }
            let qa = qualityScore(a.source.quality), qb = qualityScore(b.source.quality)
            if qa != qb { return qa > qb }
            return a.index < b.index
        }
        .map(\.source)
    }
}
