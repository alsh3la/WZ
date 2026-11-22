//
//  ThunderDuplicateFinder.swift
//  Size buckets → partial hash (first + last 64 KB) → full streamed SHA-256 (CryptoKit, 1 MB
//  chunks). Only candidates that survive each stage are read further, so large libraries are cheap.
//

import Foundation

nonisolated enum ThunderKeepStrategy: String, Codable, CaseIterable, Sendable {
    case newest, oldest, shortestPath, manual

    var title: String {
        switch self {
        case .newest:       return "Keep Newest"
        case .oldest:       return "Keep Oldest"
        case .shortestPath: return "Keep Shortest Path"
        case .manual:       return "Choose Manually"
        }
    }
}

nonisolated struct ThunderDuplicateGroup: Hashable, Sendable, Identifiable {
    var hash: String
    var size: Int64
    var files: [ThunderFileFacts]
    /// The file to keep (nil with `.manual` until the user picks).
    var keep: URL?

    var id: String { hash }
    var wasted: Int64 { size * Int64(max(files.count - 1, 0)) }
    var removable: [ThunderFileFacts] {
        guard let keep else { return [] }
        return files.filter { $0.url != keep }
    }
}

nonisolated struct ThunderDuplicateProgress: Sendable {
    nonisolated enum Stage: String, Sendable { case scanning, partialHash, fullHash, done }
    var stage: Stage
    var done: Int
    var total: Int
}

nonisolated enum ThunderDuplicateFinder {
    static let minimumSize: Int64 = 1

    /// Groups identical files. `progress` is called from the worker (keep it cheap).
    static func find(_ facts: [ThunderFileFacts], strategy: ThunderKeepStrategy,
                     progress: (@Sendable (ThunderDuplicateProgress) -> Void)? = nil) throws -> [ThunderDuplicateGroup] {
        // 1. Size buckets.
        var bySize: [Int64: [ThunderFileFacts]] = [:]
        for f in facts where f.size >= minimumSize && !f.isPackage { bySize[f.size, default: []].append(f) }
        let sizeGroups = bySize.values.filter { $0.count > 1 }
        let partialTotal = sizeGroups.reduce(0) { $0 + $1.count }

        // 2. Partial hash.
        var done = 0
        var partialGroups: [[ThunderFileFacts]] = []
        for group in sizeGroups {
            var byPartial: [String: [ThunderFileFacts]] = [:]
            for f in group {
                try Task.checkCancellation()
                done += 1
                if done % 32 == 0 { progress?(ThunderDuplicateProgress(stage: .partialHash, done: done, total: partialTotal)) }
                guard let h = try? ThunderHash.partial(f.url, size: f.size) else { continue }
                byPartial[h, default: []].append(f)
            }
            partialGroups.append(contentsOf: byPartial.values.filter { $0.count > 1 })
        }

        // 3. Full hash.
        let fullTotal = partialGroups.reduce(0) { $0 + $1.count }
        done = 0
        var out: [ThunderDuplicateGroup] = []
        for group in partialGroups {
            var byFull: [String: [ThunderFileFacts]] = [:]
            for f in group {
                try Task.checkCancellation()
                done += 1
                progress?(ThunderDuplicateProgress(stage: .fullHash, done: done, total: fullTotal))
                guard let h = try? ThunderHash.sha256(f.url) else { continue }
                byFull[h, default: []].append(f)
            }
            for (hash, files) in byFull where files.count > 1 {
                let sorted = files.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
                out.append(ThunderDuplicateGroup(hash: hash, size: sorted[0].size, files: sorted,
                                                 keep: keeper(sorted, strategy)))
            }
        }
        progress?(ThunderDuplicateProgress(stage: .done, done: fullTotal, total: fullTotal))
        return out.sorted { $0.wasted > $1.wasted }
    }

    static func keeper(_ files: [ThunderFileFacts], _ strategy: ThunderKeepStrategy) -> URL? {
        switch strategy {
        case .newest:
            return files.max { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) }?.url
        case .oldest:
            return files.min { ($0.created ?? $0.modified ?? .distantFuture) < ($1.created ?? $1.modified ?? .distantFuture) }?.url
        case .shortestPath:
            return files.min {
                $0.url.pathComponents.count != $1.url.pathComponents.count
                    ? $0.url.pathComponents.count < $1.url.pathComponents.count
                    : $0.url.path.count < $1.url.path.count
            }?.url
        case .manual:
            return nil
        }
    }

    /// Keys of every file that has a duplicate (for the "is duplicate" condition: all but the keeper).
    static func duplicateKeys(_ groups: [ThunderDuplicateGroup]) -> Set<String> {
        var s = Set<String>()
        for g in groups {
            for f in g.files where f.url != g.keep { s.insert(ThunderNaming.key(f.url)) }
        }
        return s
    }

    /// Trash plan for the chosen keepers.
    static func cleanupPlan(_ groups: [ThunderDuplicateGroup]) -> ThunderPlan {
        let ruleID = UUID(uuidString: "00000000-0000-0000-0000-00000000D0B1") ?? UUID()
        var ops: [ThunderPlannedOp] = []
        for g in groups {
            for f in g.removable {
                ops.append(ThunderPlannedOp(kind: .trash, source: f.url, destination: nil, ruleID: ruleID,
                                            ruleFingerprint: "duplicates", chainKey: f.url.standardizedFileURL.path,
                                            size: f.size))
            }
        }
        var plan = ThunderPlan(title: "Duplicates", ruleIDs: [ruleID], ops: ops)
        plan.matchedFiles = ops.count
        return plan
    }
}
