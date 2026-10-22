//
//  R2BucketStats.swift
//  Grim
//
//  Created by rs on 22/10/2026.
//


//
//  R2BucketStats.swift
//  R2Engine
//
//  Per-bucket size + object count for the overview cards.
//
//  Sizes come from the R2 S3 API (ListObjectsV2), which is live and accurate. Cloudflare's
//  general GraphQL analytics storage numbers lag and can be wrong, so they are NOT used here.
//  A listing capped at `maxListPages` × 1000 keys is flagged `isPartial` (UI shows "5,000+")
//  so it never pretends to be exact. Failures are silent: the card just shows "—".
//

import Foundation

struct R2BucketStats: Equatable, Sendable {
    enum Source: Sendable { case analytics, listing }

    var objectCount: Int64
    var totalBytes: Int64
    var isPartial: Bool
    var source: Source
}

enum R2BucketStatsLoader {

    static let maxListPages = 5      // 5 × 1000 keys per bucket

    static func load(bucket: String,
                     credentials: R2Credentials,
                     session: URLSession = .shared) async -> R2BucketStats? {
        try? await counted(bucket: bucket, credentials: credentials, session: session)
    }

    // MARK: S3 listing

    private static func counted(bucket: String,
                                credentials: R2Credentials,
                                session: URLSession) async throws -> R2BucketStats {
        let engine = R2Engine(credentials: credentials, session: session)
        var count: Int64 = 0
        var bytes: Int64 = 0
        var token: String?
        var pages = 0
        var partial = false

        repeat {
            try Task.checkCancellation()
            let page = try await engine.listObjects(bucket: bucket, prefix: nil, delimiter: nil,
                                                    maxKeys: 1000, continuationToken: token)
            for object in page.objects where !object.isFolder {
                count += 1
                bytes += object.size
            }
            pages += 1
            token = page.isTruncated ? page.nextContinuationToken : nil
            if token != nil && pages >= maxListPages {
                partial = true
                token = nil
            }
        } while token != nil

        return R2BucketStats(objectCount: count, totalBytes: bytes, isPartial: partial, source: .listing)
    }
}
