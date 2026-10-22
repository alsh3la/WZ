//
//  R2Quota.swift
//  Grim
//
//  Created by rs on 22/10/2026.
//


//
//  R2Quota.swift
//  R2Engine
//
//  Free-plan tracking. Cloudflare R2's free tier (Standard storage only), per month:
//    10 GB storage · 1 million Class A operations · 10 million Class B operations.
//  Beyond it: $0.015 / GB-month, $4.50 / million Class A, $0.36 / million Class B.
//
//  Storage comes from the bucket stats already loaded for the overview. Operation counts come
//  from GraphQL analytics (needs "Account Analytics: Read"); without it only storage is tracked.
//

import Foundation

struct R2Quota: Equatable, Sendable {

    static let freeStorageBytes: Int64 = 10_000_000_000
    static let freeClassA: Int64 = 1_000_000
    static let freeClassB: Int64 = 10_000_000
    static let warnFraction = 0.8

    enum Metric: String, CaseIterable, Sendable {
        case storage, classA, classB

        var title: String {
            switch self {
            case .storage: return "Storage"
            case .classA:  return "Class A operations"
            case .classB:  return "Class B operations"
            }
        }
        var limit: Int64 {
            switch self {
            case .storage: return R2Quota.freeStorageBytes
            case .classA:  return R2Quota.freeClassA
            case .classB:  return R2Quota.freeClassB
            }
        }
        var overagePrice: String {
            switch self {
            case .storage: return "$0.015 per GB-month"
            case .classA:  return "$4.50 per million"
            case .classB:  return "$0.36 per million"
            }
        }
        var limitText: String {
            switch self {
            case .storage: return "10 GB"
            case .classA:  return "1 million"
            case .classB:  return "10 million"
            }
        }
    }

    enum Level: Int, Comparable, Sendable {
        case ok = 0, warning = 1, exceeded = 2
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    var storageBytes: Int64
    /// True when some bucket's size is unknown or only partially counted (real usage is higher).
    var storageIsLowerBound: Bool
    var classA: Int64?
    var classB: Int64?

    func used(_ m: Metric) -> Int64? {
        switch m {
        case .storage: return storageBytes
        case .classA:  return classA
        case .classB:  return classB
        }
    }

    func fraction(_ m: Metric) -> Double? {
        guard let u = used(m) else { return nil }
        return Double(u) / Double(m.limit)
    }

    func level(_ m: Metric) -> Level {
        guard let f = fraction(m) else { return .ok }
        if f >= 1 { return .exceeded }
        if f >= R2Quota.warnFraction { return .warning }
        return .ok
    }

    func usedText(_ m: Metric) -> String {
        guard let u = used(m) else { return "—" }
        switch m {
        case .storage:
            let t = ByteCountFormatter.string(fromByteCount: u, countStyle: .file)
            return storageIsLowerBound ? "≥ " + t : t
        case .classA, .classB:
            return u.formatted(.number)
        }
    }

    func percentText(_ m: Metric) -> String {
        guard let f = fraction(m) else { return "—" }
        return "\(Int((f * 100).rounded()))%"
    }

    /// One sentence for the alert dialog.
    func alertLine(_ m: Metric) -> String {
        let used = usedText(m)
        if level(m) == .exceeded {
            return "\(m.title): \(used) used — past the free \(m.limitText). Extra is billed at \(m.overagePrice)."
        }
        return "\(m.title): \(used) of the free \(m.limitText) used (\(percentText(m))). Extra is billed at \(m.overagePrice)."
    }
}

// MARK: - Monthly operation counts (best effort)

enum R2QuotaLoader {

    /// Billing classes per Cloudflare's R2 pricing page. DeleteObject / DeleteBucket /
    /// AbortMultipartUpload are free; unknown action types are ignored.
    static let classAActions: Set<String> = [
        "ListBuckets", "PutBucket", "ListObjects", "ListObjectsV2", "PutObject", "CopyObject",
        "CompleteMultipartUpload", "CreateMultipartUpload", "ListMultipartUploads", "UploadPart",
        "UploadPartCopy", "ListParts", "PutBucketEncryption", "PutBucketCors",
        "PutBucketLifecycleConfiguration",
    ]
    static let classBActions: Set<String> = [
        "HeadBucket", "HeadObject", "GetObject", "UsageSummary", "GetBucketEncryption",
        "GetBucketLocation", "GetBucketCors", "GetBucketLifecycleConfiguration",
    ]

    private static let operationsQuery = """
    query R2Operations($account: String!, $start: Time!, $end: Time!) {
      viewer {
        accounts(filter: { accountTag: $account }) {
          r2OperationsAdaptiveGroups(
            limit: 10000,
            filter: { datetime_geq: $start, datetime_leq: $end }
          ) {
            sum { requests }
            dimensions { actionType }
          }
        }
      }
    }
    """

    /// Class A / Class B requests since the start of the current UTC month, or nil when
    /// analytics isn't available (no token, missing permission, schema change).
    static func monthlyOperations(credentials: R2Credentials,
                                  session: URLSession = .shared) async -> (classA: Int64, classB: Int64)? {
        guard let token = credentials.apiToken?.r2Trimmed, !token.isEmpty,
              let url = URL(string: "https://api.cloudflare.com/client/v4/graphql") else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let now = Date()
        let start = calendar.dateInterval(of: .month, for: now)?.start ?? now.addingTimeInterval(-30 * 86_400)

        let variables: [String: Any] = [
            "account": credentials.accountId.r2Trimmed,
            "start": R2DateFormatter.isoFormatter.string(from: start),
            "end": R2DateFormatter.isoFormatter.string(from: now),
        ]
        let payload: [String: Any] = ["query": operationsQuery, "variables": variables]

        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 20
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)

            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            if let errors = root["errors"] as? [[String: Any]], !errors.isEmpty { return nil }

            let dataNode = root["data"] as? [String: Any]
            let viewer = dataNode?["viewer"] as? [String: Any]
            let accounts = viewer?["accounts"] as? [[String: Any]]
            guard let groups = accounts?.first?["r2OperationsAdaptiveGroups"] as? [[String: Any]] else { return nil }

            var a: Int64 = 0
            var b: Int64 = 0
            for group in groups {
                let dims = group["dimensions"] as? [String: Any]
                let sum = group["sum"] as? [String: Any]
                guard let action = dims?["actionType"] as? String,
                      let requests = (sum?["requests"] as? NSNumber)?.int64Value else { continue }
                if classAActions.contains(action) { a += requests }
                else if classBActions.contains(action) { b += requests }
            }
            return (a, b)
        } catch {
            return nil
        }
    }
}