//
//  R2Models.swift
//  R2Engine
//
//  Cloudflare R2 data models.
//

import Foundation

// MARK: - Bucket

public struct R2Bucket: Codable, Identifiable, Hashable, Sendable {
    public let name: String
    public let creationDate: Date?
    public let location: String?

    public var id: String { name }

    public init(name: String, creationDate: Date? = nil, location: String? = nil) {
        self.name = name
        self.creationDate = creationDate
        self.location = location
    }

    enum CodingKeys: String, CodingKey {
        case name
        case creationDate = "creation_date"
        case location
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decode(String.self, forKey: .name)
        if let raw = try? c.decode(String.self, forKey: .creationDate) {
            self.creationDate = R2DateFormatter.parseISO8601(raw)
        } else {
            self.creationDate = nil
        }
        self.location = try? c.decode(String.self, forKey: .location)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        if let creationDate {
            try c.encode(R2DateFormatter.apiFormatter.string(from: creationDate), forKey: .creationDate)
        }
        try c.encodeIfPresent(location, forKey: .location)
    }
}

// MARK: - Object

public struct R2Object: Identifiable, Hashable, Sendable {
    public let key: String
    public let size: Int64
    public let lastModified: Date
    public let etag: String?
    public let storageClass: String?

    public var id: String { key }

    public init(key: String, size: Int64, lastModified: Date, etag: String? = nil, storageClass: String? = nil) {
        self.key = key
        self.size = size
        self.lastModified = lastModified
        self.etag = etag
        self.storageClass = storageClass
    }

    /// File extension if any (lowercased, no leading dot).
    public var fileExtension: String? {
        let comps = (key as NSString).lastPathComponent.split(separator: ".")
        guard comps.count > 1 else { return nil }
        return String(comps.last!).lowercased()
    }

    public var filename: String {
        (key as NSString).lastPathComponent
    }

    /// True if this entry should be treated as a "folder" (key ends with `/`).
    public var isFolder: Bool {
        key.hasSuffix("/")
    }

    /// Pretty size string, e.g. "1.2 MB".
    public var sizeFormatted: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

// MARK: - List Result

public struct R2ListResult: Sendable {
    public let objects: [R2Object]
    public let commonPrefixes: [String]   // "folders"
    public let isTruncated: Bool
    public let continuationToken: String?
    public let nextContinuationToken: String?

    public init(objects: [R2Object],
                commonPrefixes: [String],
                isTruncated: Bool,
                continuationToken: String?,
                nextContinuationToken: String?) {
        self.objects = objects
        self.commonPrefixes = commonPrefixes
        self.isTruncated = isTruncated
        self.continuationToken = continuationToken
        self.nextContinuationToken = nextContinuationToken
    }
}

// MARK: - Upload Progress

public struct R2UploadProgress: Sendable {
    public let bytesSent: Int64
    public let totalBytes: Int64
    public let fractionCompleted: Double
    public let completed: Bool

    public init(bytesSent: Int64, totalBytes: Int64, completed: Bool = false) {
        self.bytesSent = bytesSent
        self.totalBytes = totalBytes
        self.fractionCompleted = totalBytes > 0 ? Double(bytesSent) / Double(totalBytes) : 0
        self.completed = completed
    }
}

// MARK: - Credentials

public typealias R2ProgressHandler = @Sendable (R2UploadProgress) -> Void

public struct R2Credentials: Codable, Equatable, Sendable {
    /// Cloudflare Account ID.
    public let accountId: String
    /// R2 S3-compatible Access Key ID.
    public let accessKeyId: String
    /// R2 S3-compatible Secret Access Key.
    public let secretAccessKey: String
    /// Cloudflare API token (Bearer) used for bucket management via the Native API.
    public let apiToken: String?
    /// Optional data jurisdiction ("eu", "fedramp"). Jurisdictional buckets live on
    /// a different S3 hostname.
    public let jurisdiction: String?

    public init(accountId: String,
                accessKeyId: String,
                secretAccessKey: String,
                apiToken: String? = nil,
                jurisdiction: String? = nil) {
        self.accountId = accountId
        self.accessKeyId = accessKeyId
        self.secretAccessKey = secretAccessKey
        self.apiToken = apiToken
        self.jurisdiction = jurisdiction
    }

    /// True if the credential set supports bucket management (Native API).
    public var supportsBucketManagement: Bool {
        (apiToken?.isEmpty ?? true) == false
    }

    /// All three S3 fields are present (never persist a record that fails this).
    public var isComplete: Bool {
        !accountId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !accessKeyId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// S3 endpoint host, e.g. `<account>.r2.cloudflarestorage.com` (or `<account>.eu.…`).
    public var endpointHost: String {
        let acct = accountId.trimmingCharacters(in: .whitespacesAndNewlines)
        if let j = jurisdiction?.trimmingCharacters(in: .whitespaces).lowercased(),
           !j.isEmpty, j != "default" {
            return "\(acct).\(j).r2.cloudflarestorage.com"
        }
        return "\(acct).r2.cloudflarestorage.com"
    }
}

// MARK: - OAuth Tokens

public struct R2OAuthTokens: Codable, Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date?
    public let tokenType: String

    public init(accessToken: String,
                refreshToken: String?,
                expiresAt: Date?,
                tokenType: String = "Bearer") {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.tokenType = tokenType
    }

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresAt = "expires_at"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.accessToken = try c.decode(String.self, forKey: .accessToken)
        self.refreshToken = try? c.decodeIfPresent(String.self, forKey: .refreshToken)
        // `try? x ?? y` yields String? and does not compile for a non-optional let.
        self.tokenType = ((try? c.decodeIfPresent(String.self, forKey: .tokenType)) ?? nil) ?? "Bearer"
        if let secs = try? c.decode(Double.self, forKey: .expiresIn) {
            self.expiresAt = Date().addingTimeInterval(TimeInterval(secs))
        } else if let raw = try? c.decode(String.self, forKey: .expiresAt) {
            self.expiresAt = R2DateFormatter.parseISO8601(raw)
        } else {
            self.expiresAt = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(accessToken, forKey: .accessToken)
        try c.encodeIfPresent(refreshToken, forKey: .refreshToken)
        try c.encode(tokenType, forKey: .tokenType)
        if let expiresAt {
            try c.encode(R2DateFormatter.isoFormatter.string(from: expiresAt), forKey: .expiresAt)
        }
    }

    public var isExpiringSoon: Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSinceNow < 60
    }
}

// MARK: - Date Formatter

enum R2DateFormatter {
    static let apiFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Parses S3 `LastModified` like: 2024-08-12T15:21:33.000Z
    static let s3Formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return f
    }()

    /// Falls back to no-fractional-seconds for S3 dates that omit them.
    static let s3FormatterNoFractional: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return f
    }()

    static let displayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    /// Tries multiple parsers, returns the first non-nil result.
    static func parseISO8601(_ raw: String) -> Date? {
        return apiFormatter.date(from: raw)
            ?? isoFormatter.date(from: raw)
    }

    /// Tries multiple S3 parsers.
    static func parseS3Date(_ raw: String) -> Date? {
        return s3Formatter.date(from: raw)
            ?? s3FormatterNoFractional.date(from: raw)
    }
}