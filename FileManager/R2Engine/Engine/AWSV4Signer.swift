//
//  AWSV4Signer.swift
//  R2Engine
//
//  AWS Signature V4 for Cloudflare R2's S3-compatible API.
//  CommonCrypto only (no CryptoKit), so it runs on any iOS the app targets.
//

import Foundation
import CommonCrypto

public struct AWSV4Signer {

    public static let region = "auto"
    public static let service = "s3"
    public static let unsignedPayload = "UNSIGNED-PAYLOAD"
    public static let maxPresignTTL: TimeInterval = 604_800   // 7 days (R2 limit)

    public let credentials: R2Credentials

    public init(credentials: R2Credentials) {
        self.credentials = credentials
    }

    // MARK: - Public entry point

    /// Signs `request` in place.
    /// - `payload`: the exact body bytes (hashed into the signature).
    /// - `unsignedPayload`: sign with `UNSIGNED-PAYLOAD` — use for streamed file
    ///   uploads over HTTPS so a large file never has to be hashed in memory.
    /// - `presignTTL`: when set, the signature goes into the query string and
    ///   `request.url` is replaced with the presigned URL (no headers touched).
    public func sign(request: inout URLRequest,
                     payload: Data? = nil,
                     unsignedPayload: Bool = false,
                     now: Date = Date(),
                     presignTTL: TimeInterval? = nil) throws {
        guard let url = request.url, let host = Self.hostHeader(for: url) else {
            throw R2Error.invalidURL("Missing host")
        }
        guard !credentials.accessKeyId.isEmpty, !credentials.secretAccessKey.isEmpty else {
            throw R2Error.missingCredentials
        }
        let method = (request.httpMethod ?? "GET").uppercased()
        let amzDate = Self.amzDateFormat.string(from: now)
        let dateStamp = Self.dateStampFormat.string(from: now)
        let scope = "\(dateStamp)/\(Self.region)/\(Self.service)/aws4_request"

        if let ttl = presignTTL {
            guard ttl >= 1, ttl <= Self.maxPresignTTL else {
                throw R2Error.signing("Presign TTL must be between 1 and \(Int(Self.maxPresignTTL)) seconds")
            }
            request.url = try presign(url: url, method: method, host: host,
                                      amzDate: amzDate, scope: scope, ttl: ttl)
            return
        }

        // Payload hash. We never drain httpBodyStream (draining consumes it and the
        // upload would then send an empty body) — callers must pass the bytes or
        // choose unsigned payload.
        let payloadHash: String
        if unsignedPayload {
            payloadHash = Self.unsignedPayload
        } else if let payload {
            payloadHash = Self.sha256Hex(payload)
        } else if request.httpBodyStream != nil {
            throw R2Error.signing("Streamed body needs an explicit payload or unsignedPayload: true")
        } else {
            payloadHash = Self.sha256Hex(request.httpBody ?? Data())
        }

        // Signed headers: only ones WE control. URLSession adds/rewrites others
        // (Content-Length, User-Agent, Accept-Encoding, …); signing those would
        // produce intermittent SignatureDoesNotMatch.
        var signed: [String: String] = [:]
        for (k, v) in request.allHTTPHeaderFields ?? [:] {
            let lower = k.lowercased()
            if lower == "content-type" || lower == "content-md5" || lower.hasPrefix("x-amz-") {
                signed[lower] = Self.normalizeHeaderValue(v)
            }
        }
        signed["host"] = host
        signed["x-amz-date"] = amzDate
        signed["x-amz-content-sha256"] = payloadHash
        request.setValue(amzDate, forHTTPHeaderField: "x-amz-date")
        request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")

        let sorted = signed.sorted { $0.key < $1.key }
        let signedHeaders = sorted.map { $0.key }.joined(separator: ";")
        let canonicalHeaders = sorted.map { "\($0.key):\($0.value)\n" }.joined()

        let canonicalRequest = [
            method,
            Self.canonicalPath(of: url),
            Self.canonicalQuery(of: url),
            canonicalHeaders,
            signedHeaders,
            payloadHash,
        ].joined(separator: "\n")

        let signature = sign(canonicalRequest: canonicalRequest, amzDate: amzDate,
                             dateStamp: dateStamp, scope: scope)
        request.setValue(
            "AWS4-HMAC-SHA256 Credential=\(credentials.accessKeyId)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)",
            forHTTPHeaderField: "Authorization")
    }

    // MARK: - Presign

    private func presign(url: URL, method: String, host: String,
                         amzDate: String, scope: String, ttl: TimeInterval) throws -> URL {
        // Only `host` is signed. (The old code also signed `x-amz-date`, but a plain
        // browser/curl hitting the presigned URL never sends that header → mismatch.)
        let signedHeaders = "host"
        var pairs = Self.queryPairs(of: url).filter { !$0.0.hasPrefix("X-Amz-") }  // drop stale signing params
        pairs.append(("X-Amz-Algorithm", "AWS4-HMAC-SHA256"))
        pairs.append(("X-Amz-Credential", "\(credentials.accessKeyId)/\(scope)"))
        pairs.append(("X-Amz-Date", amzDate))
        pairs.append(("X-Amz-Expires", String(Int(ttl))))
        pairs.append(("X-Amz-SignedHeaders", signedHeaders))
        let canonicalQuery = Self.encodeQuery(pairs)

        let canonicalRequest = [
            method,
            Self.canonicalPath(of: url),
            canonicalQuery,
            "host:\(host)\n",
            signedHeaders,
            Self.unsignedPayload,
        ].joined(separator: "\n")

        let dateStamp = String(amzDate.prefix(8))
        let signature = sign(canonicalRequest: canonicalRequest, amzDate: amzDate,
                             dateStamp: dateStamp, scope: scope)

        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw R2Error.invalidURL("Presigned URL components")
        }
        comps.percentEncodedQuery = canonicalQuery + "&X-Amz-Signature=" + signature
        guard let out = comps.url else { throw R2Error.invalidURL("Final presigned URL") }
        return out
    }

    private func sign(canonicalRequest: String, amzDate: String, dateStamp: String, scope: String) -> String {
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            scope,
            Self.sha256Hex(Data(canonicalRequest.utf8)),
        ].joined(separator: "\n")
        let key = Self.deriveSigningKey(secret: credentials.secretAccessKey, dateStamp: dateStamp)
        return Self.hmacSHA256(key: key, data: Data(stringToSign.utf8)).r2HexString
    }

    // MARK: - Canonicalisation

    /// Canonical URI for S3: every segment encoded exactly once, empty segments
    /// preserved. (The old version dropped trailing and doubled slashes, so keys
    /// like "folder/" or "a//b" were signed as a different path than was sent.)
    static func canonicalPath(of url: URL) -> String {
        let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        guard !raw.isEmpty else { return "/" }
        let body = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
        let segments = body.split(separator: "/", omittingEmptySubsequences: false).map { seg -> String in
            let decoded = String(seg).removingPercentEncoding ?? String(seg)
            return decoded.r2PercentEncoded()
        }
        return "/" + segments.joined(separator: "/")
    }

    /// Decoded (name, value) pairs of the URL's query, read from the *raw* query so
    /// "+" / "%2B" / "%26" in prefixes survive untouched.
    static func queryPairs(of url: URL) -> [(String, String)] {
        guard let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery,
              !raw.isEmpty else { return [] }
        return raw.split(separator: "&", omittingEmptySubsequences: true).map { part in
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(kv[0]).removingPercentEncoding ?? String(kv[0])
            let value = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
            return (name, value)
        }
    }

    /// RFC 3986 encode, sort by encoded name then encoded value (per the SigV4 spec —
    /// sorting the joined "k=v" strings is subtly wrong when one key prefixes another).
    static func encodeQuery(_ pairs: [(String, String)]) -> String {
        // Split into explicitly typed steps: one long chained expression with tuple closures
        // and a ternary makes the Swift type-checker time out.
        var encoded: [(name: String, value: String)] = []
        encoded.reserveCapacity(pairs.count)
        for pair in pairs {
            encoded.append((name: pair.0.r2PercentEncoded(), value: pair.1.r2PercentEncoded()))
        }

        encoded.sort { (a: (name: String, value: String), b: (name: String, value: String)) -> Bool in
            if a.name != b.name { return a.name < b.name }
            return a.value < b.value
        }

        var parts: [String] = []
        parts.reserveCapacity(encoded.count)
        for item in encoded {
            parts.append(item.name + "=" + item.value)
        }
        return parts.joined(separator: "&")
    }

    static func canonicalQuery(of url: URL) -> String { encodeQuery(queryPairs(of: url)) }

    static func hostHeader(for url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        if let port = url.port,
           !((url.scheme == "https" && port == 443) || (url.scheme == "http" && port == 80)) {
            return "\(host):\(port)"
        }
        return host
    }

    private static func normalizeHeaderValue(_ v: String) -> String {
        v.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }

    // MARK: - Crypto primitives

    static let amzDateFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f
    }()

    static let dateStampFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    public static func sha256(_ data: Data) -> Data {
        var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &hash) }
        return Data(hash)
    }

    public static func sha256Hex(_ data: Data) -> String { sha256(data).r2HexString }
    public static func sha256Hex(_ string: String) -> String { sha256Hex(Data(string.utf8)) }

    /// Base64 MD5 for the `Content-MD5` header (required by S3 DeleteObjects).
    public static func md5Base64(_ data: Data) -> String {
        var hash = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_MD5($0.baseAddress, CC_LONG(data.count), &hash) }
        return Data(hash).base64EncodedString()
    }

    static func hmacSHA256(key: Data, data: Data) -> Data {
        var result = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        key.withUnsafeBytes { keyBytes in
            data.withUnsafeBytes { dataBytes in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA256),
                       keyBytes.baseAddress, key.count,
                       dataBytes.baseAddress, data.count,
                       &result)
            }
        }
        return Data(result)
    }

    static func deriveSigningKey(secret: String, dateStamp: String) -> Data {
        let kSecret = Data(("AWS4" + secret).utf8)
        let kDate = hmacSHA256(key: kSecret, data: Data(dateStamp.utf8))
        let kRegion = hmacSHA256(key: kDate, data: Data(region.utf8))
        let kService = hmacSHA256(key: kRegion, data: Data(service.utf8))
        return hmacSHA256(key: kService, data: Data("aws4_request".utf8))
    }
}

// MARK: - Encoding / hex helpers (r2-prefixed to avoid clashes with the host app)

extension String {
    /// Strict RFC 3986 percent-encoding: only A-Z a-z 0-9 - . _ ~ are left alone.
    /// Works on UTF-8 bytes, so "+", "&", "=", "#", "?", spaces and non-ASCII
    /// characters in object keys / prefixes are always encoded.
    func r2PercentEncoded(keepingSlash: Bool = false) -> String {
        var out = ""
        out.reserveCapacity(utf8.count)
        for b in utf8 {
            switch b {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
                out.unicodeScalars.append(Unicode.Scalar(b))
            case 0x2F where keepingSlash:
                out.append("/")
            default:
                out += String(format: "%%%02X", b)
            }
        }
        return out
    }
}

extension Data {
    var r2HexString: String { map { String(format: "%02x", $0) }.joined() }
}
